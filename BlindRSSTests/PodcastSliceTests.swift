// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftData
import XCTest

/// #8 podcast archive recovery and #16 embedded chapters. Pure parsers
/// run on synthetic bytes; library tests use an in-memory store and
/// never touch the network.
final class PodcastSliceTests: XCTestCase {

    // MARK: Byte builders

    private func be32Bytes(_ value: Int) -> [UInt8] {
        [UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
         UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }

    private func be64Bytes(_ value: UInt64) -> [UInt8] {
        (0..<8).map { UInt8((value >> UInt64(56 - $0 * 8)) & 0xFF) }
    }

    private func synchsafeBytes(_ value: Int) -> [UInt8] {
        [UInt8((value >> 21) & 0x7F), UInt8((value >> 14) & 0x7F),
         UInt8((value >> 7) & 0x7F), UInt8(value & 0x7F)]
    }

    private func sizeBytes(_ count: Int, version: Int) -> [UInt8] {
        version == 4 ? synchsafeBytes(count) : be32Bytes(count)
    }

    private func id3Frame(_ id: String, payload: [UInt8], version: Int) -> [UInt8] {
        [UInt8](id.utf8) + sizeBytes(payload.count, version: version) + [0, 0] + payload
    }

    private func chapFrame(startMs: Int, title: String, href: String? = nil,
                           version: Int = 4, utf16Title: Bool = false) -> [UInt8] {
        var body = [UInt8]("ch\(startMs)".utf8) + [0]
            + be32Bytes(startMs) + be32Bytes(startMs + 60_000)
        let titlePayload: [UInt8] = utf16Title
            ? [1, 0xFE, 0xFF] + title.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
            : [3] + [UInt8](title.utf8)
        body += id3Frame("TIT2", payload: titlePayload, version: version)
        if let href {
            body += id3Frame("WXXX", payload: [3, 0] + [UInt8](href.utf8), version: version)
        }
        return id3Frame("CHAP", payload: body, version: version)
    }

    private func id3Data(frames: [[UInt8]], version: Int = 4) -> Data {
        let body = frames.flatMap { $0 }
        var bytes: [UInt8] = [0x49, 0x44, 0x33, UInt8(version), 0, 0] + synchsafeBytes(body.count) + body
        bytes += [0xFF, 0xFB] // pretend audio follows
        return Data(bytes)
    }

    private func box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        be32Bytes(8 + payload.count) + [UInt8](type.utf8) + payload
    }

    /// Minimal MP4: ftyp + moov(mvhd timescale 1000, udta.chpl).
    /// `mutagenLayout` writes the 1-byte count mutagen reads instead of
    /// the 64-bit count MP4Box-style writers use.
    private func mp4Data(chapters: [(seconds: Double, title: String)],
                         mutagenLayout: Bool = false) -> Data {
        var mvhd: [UInt8] = [0, 0, 0, 0] + be32Bytes(0) + be32Bytes(0) + be32Bytes(1000) + be32Bytes(0)
        mvhd += [UInt8](repeating: 0, count: 80)
        var chpl: [UInt8] = [1, 0, 0, 0] + be32Bytes(0)
        if mutagenLayout {
            chpl += [UInt8(chapters.count)]
        } else {
            chpl += be64Bytes(UInt64(chapters.count))
        }
        for chapter in chapters {
            let raw = UInt64(chapter.seconds * 10_000 * 1000)
            chpl += be64Bytes(raw) + [UInt8(chapter.title.utf8.count)] + [UInt8](chapter.title.utf8)
        }
        let bytes = box("ftyp", [UInt8]("M4A ".utf8) + [0, 0, 0, 0])
            + box("moov", box("mvhd", mvhd) + box("udta", box("chpl", chpl)))
        return Data(bytes)
    }

    // MARK: ID3 CHAP

    func testID3v24ChaptersWithTitlesAndLink() {
        let data = id3Data(frames: [
            chapFrame(startMs: 0, title: "Intro", href: "https://example.com/intro"),
            chapFrame(startMs: 90_500, title: "Main Topic"),
        ])
        let chapters = EmbeddedChapters.parseID3Chapters(data: data)
        XCTAssertEqual(chapters.count, 2)
        XCTAssertEqual(chapters[0].start, 0, accuracy: 0.001)
        XCTAssertEqual(chapters[0].title, "Intro")
        XCTAssertEqual(chapters[0].href, "https://example.com/intro")
        XCTAssertEqual(chapters[1].start, 90.5, accuracy: 0.001)
        XCTAssertEqual(chapters[1].title, "Main Topic")
        XCTAssertNil(chapters[1].href)
    }

    func testID3v23ChaptersWithUTF16Title() {
        let data = id3Data(frames: [
            chapFrame(startMs: 12_000, title: "Café Segment", version: 3, utf16Title: true),
        ], version: 3)
        let chapters = EmbeddedChapters.parseID3Chapters(data: data)
        XCTAssertEqual(chapters.map(\.title), ["Café Segment"])
        XCTAssertEqual(chapters.first?.start ?? -1, 12, accuracy: 0.001)
    }

    func testID3TruncatedOrChapterFreeIsSafe() {
        // Tag claims a frame far past the available bytes.
        var frames = chapFrame(startMs: 0, title: "Intro")
        frames.replaceSubrange(4..<8, with: be32Bytes(999_999))
        XCTAssertEqual(EmbeddedChapters.parseID3Chapters(data: id3Data(frames: [frames])), [])
        // Not an ID3 tag at all.
        XCTAssertEqual(EmbeddedChapters.parseID3Chapters(data: Data([0, 1, 2, 3, 4, 5, 6, 7, 8, 9])), [])
        // ID3 tag with only a title frame: no CHAP, no chapters.
        let noChapters = id3Data(frames: [id3Frame("TIT2", payload: [3] + [UInt8]("Song".utf8), version: 4)])
        XCTAssertEqual(EmbeddedChapters.parseID3Chapters(data: noChapters), [])
        XCTAssertEqual(EmbeddedChapters.parseID3Chapters(data: Data()), [])
    }

    func testID3TagSizeReadFromHeader() {
        let data = id3Data(frames: [chapFrame(startMs: 0, title: "Intro")])
        XCTAssertEqual(EmbeddedChapters.id3TagTotalSize(data: Data(data.prefix(10))), data.count - 2)
    }

    // MARK: MP4 chpl

    func testM4AChplChapters() {
        let data = mp4Data(chapters: [(0, "Opening"), (61.5, "Interview"), (3600, "Wrap Up")])
        let chapters = EmbeddedChapters.parseMP4Chapters(data: data)
        XCTAssertEqual(chapters.map(\.title), ["Opening", "Interview", "Wrap Up"])
        XCTAssertEqual(chapters[1].start, 61.5, accuracy: 0.001)
        XCTAssertEqual(chapters[2].start, 3600, accuracy: 0.001)
    }

    func testM4AMutagenSingleByteCountLayout() {
        let data = mp4Data(chapters: [(5, "Five"), (65, "Sixty Five")], mutagenLayout: true)
        let chapters = EmbeddedChapters.parseMP4Chapters(data: data)
        XCTAssertEqual(chapters.map(\.title), ["Five", "Sixty Five"])
        XCTAssertEqual(chapters[1].start, 65, accuracy: 0.001)
    }

    func testMP4MalformedAndChapterFreeIsSafe() {
        let random = Data((0..<200).map { UInt8(($0 * 37) & 0xFF) })
        XCTAssertEqual(EmbeddedChapters.parseMP4Chapters(data: random), [])
        // moov with mvhd but no chpl and no chapter track.
        var mvhd: [UInt8] = [0, 0, 0, 0] + be32Bytes(0) + be32Bytes(0) + be32Bytes(1000) + be32Bytes(0)
        mvhd += [UInt8](repeating: 0, count: 80)
        let chapterFree = Data(box("moov", box("mvhd", mvhd)))
        XCTAssertEqual(EmbeddedChapters.parseMP4Chapters(data: chapterFree), [])
        // Bogus chpl chapter count must not read out of bounds.
        var chpl: [UInt8] = [1, 0, 0, 0] + be32Bytes(0) + be64Bytes(999_999)
        chpl += be64Bytes(0) + [4] + [UInt8]("Nope".utf8)
        let bogus = Data(box("moov", box("mvhd", mvhd) + box("udta", box("chpl", chpl))))
        XCTAssertEqual(EmbeddedChapters.parseMP4Chapters(data: bogus), [])
    }

    func testNormalizeSortsAndFoldsSameStart() {
        let chapters = EmbeddedChapters.normalize([
            ParsedChapter(start: 30, title: "Later"),
            ParsedChapter(start: 10, title: ""),
            ParsedChapter(start: 10, title: "First", href: "https://example.com"),
            ParsedChapter(start: -5, title: "Invalid"),
        ])
        XCTAssertEqual(chapters.count, 2)
        XCTAssertEqual(chapters[0].title, "First")
        XCTAssertEqual(chapters[0].href, "https://example.com")
    }

    // MARK: CDX index and cookie-free requests

    func testParseCDXValidatesDedupesAndSpreadsSelection() {
        let rows: [[String]] = (2018...2023).map { year in
            ["\(year)0101000000", "https://example.com/feed.xml", "200"]
        }
        let payload: [Any] = [["timestamp", "original", "statuscode"]] + rows.map { $0 as [Any] }
            + [["badts", "https://example.com/feed.xml", "200"],
               ["20240101000000", "https://example.com/feed.xml", "200"]]
        let data = try! JSONSerialization.data(withJSONObject: payload)
        let parsed = PodcastArchive.parseCDX(data: data, maxSnapshots: 4)
        XCTAssertTrue(parsed.truncated)
        XCTAssertEqual(parsed.totalFound, 7)
        XCTAssertEqual(parsed.snapshots.map(\.timestamp),
                       ["20180101000000", "20190101000000", "20230101000000", "20240101000000"])
    }

    func testSelectSnapshotsUnderBudgetKeepsAll() {
        let snapshots = (1...3).map {
            PodcastArchive.WaybackSnapshot(timestamp: "202\($0)0101000000", originalURL: "https://e.com/f")
        }
        XCTAssertEqual(PodcastArchive.selectSnapshots(snapshots.reversed(), budget: 6).count, 3)
    }

    func testArchiveRequestsNeverCarryCredentials() {
        let cdx = PodcastArchive.cdxRequest(feedURL: "https://example.com/feed.xml", maxSnapshots: 6)
        XCTAssertEqual(cdx?.url?.host, "web.archive.org")
        XCTAssertEqual(cdx?.httpShouldHandleCookies, false)
        XCTAssertNil(cdx?.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(cdx?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(cdx?.url?.absoluteString.contains("collapse=digest") == true)
        let snapshot = PodcastArchive.snapshotRequest(
            timestamp: "20200101000000", originalURL: "https://example.com/feed.xml")
        XCTAssertEqual(snapshot?.url?.absoluteString,
                       "https://web.archive.org/web/20200101000000id_/https://example.com/feed.xml")
        XCTAssertEqual(snapshot?.httpShouldHandleCookies, false)
        XCTAssertNil(snapshot?.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(PodcastArchive.cdxRequest(feedURL: "not a url", maxSnapshots: 6))
        XCTAssertNil(PodcastArchive.snapshotRequest(timestamp: "20x0", originalURL: "https://e.com/f"))
    }

    func testCanonicalURLStripsTrackingAndVolatileParams() {
        XCTAssertEqual(
            PodcastArchive.canonicalURL("https://Example.com/feed/?utm_source=x&b=2&a=1#frag"),
            "https://example.com/feed?a=1&b=2")
        XCTAssertEqual(
            PodcastArchive.canonicalURL("https://example.com/ep.mp3?expires=9&sig=abc&download=1", media: true),
            "https://example.com/ep.mp3?download=1")
        XCTAssertEqual(
            PodcastArchive.canonicalURL("https://web.archive.org/web/20200101000000id_/https://example.com/feed.xml"),
            "https://example.com/feed.xml")
    }

    // MARK: Finding 1 — fail-closed archive disclosure gate

    func testUsableFeedURLAllowsNormalPublicFeeds() {
        XCTAssertTrue(PodcastArchive.isUsableFeedURL("https://example.com/feed.xml"))
        XCTAssertTrue(PodcastArchive.isUsableFeedURL("https://feeds.example.com/podcast/feed.xml"))
        XCTAssertTrue(PodcastArchive.isUsableFeedURL("https://example.com/feed?format=rss&v=2"))
        // Dated slug paths are normal publisher URLs, not tokens.
        XCTAssertTrue(PodcastArchive.isUsableFeedURL(
            "https://feeds.example.com/podcast/episode-2023-01-01-title/feed.xml?v=2"))
    }

    func testUsableFeedURLRejectsUserinfoAndSensitiveQueries() {
        XCTAssertFalse(PodcastArchive.isUsableFeedURL("https://user:pass@example.com/feed.xml"))
        XCTAssertFalse(PodcastArchive.isUsableFeedURL("https://user@example.com/feed.xml"))
        for query in ["token=abc", "API_KEY=abc", "ApiKey=abc", "access_token=abc",
                      "feed_token=abc", "auth=abc", "password=abc", "passwd=abc",
                      "secret=abc", "sig=abc", "signature=abc", "session=abc",
                      "jwt=abc", "email=a@example.com", "user=bob", "username=bob",
                      "private=1", "key=abc", "X-Amz-Signature=abc",
                      "expires=9999999999&sig=abc", "expires=9999999999&policy=abc"] {
            XCTAssertFalse(PodcastArchive.isUsableFeedURL("https://example.com/feed.xml?\(query)"),
                           "should refuse sensitive query: \(query)")
        }
    }

    func testUsableFeedURLRejectsOpaqueTokensPrivateHostsAndNonHTTP() {
        // Long opaque value under an innocuous name, and opaque path segment.
        XCTAssertFalse(PodcastArchive.isUsableFeedURL(
            "https://example.com/feed.xml?v=Ab3xK9mQ2pL7wR4tY8sZ1n"))
        XCTAssertFalse(PodcastArchive.isUsableFeedURL(
            "https://example.com/feed/Ab3xK9mQ2pL7wR4tY8sZ1n/feed.xml"))
        XCTAssertFalse(PodcastArchive.isUsableFeedURL(
            "https://example.com/feed/123e4567-e89b-12d3-a456-426614174000"))
        for url in ["http://localhost/feed.xml", "http://localhost./feed.xml",
                    "http://127.0.0.1/feed.xml", "http://192.168.1.10/feed.xml",
                    "http://192.168.1.1./feed.xml", "http://10.0.0.5/feed.xml",
                    "http://172.16.0.9/feed.xml", "http://[::1]/feed.xml",
                    "http://printer.local/feed.xml", "http://nas/feed.xml",
                    "ftp://example.com/feed.xml", "not a url", ""] {
            XCTAssertFalse(PodcastArchive.isUsableFeedURL(url), "should refuse: \(url)")
        }
    }

    func testArchiveRequestsRefuseGatedFeedURLs() {
        XCTAssertNil(PodcastArchive.cdxRequest(
            feedURL: "https://example.com/feed.xml?token=abc", maxSnapshots: 6))
        XCTAssertNil(PodcastArchive.cdxRequest(
            feedURL: "https://user@example.com/feed.xml", maxSnapshots: 6))
        XCTAssertNil(PodcastArchive.cdxRequest(
            feedURL: "http://localhost/feed.xml", maxSnapshots: 6))
        XCTAssertNil(PodcastArchive.snapshotRequest(
            timestamp: "20200101000000", originalURL: "https://example.com/feed.xml?sig=abc"))
        XCTAssertTrue(PodcastArchive.isArchiveHost("web.archive.org"))
        XCTAssertTrue(PodcastArchive.isArchiveHost("archive.org"))
        XCTAssertFalse(PodcastArchive.isArchiveHost("evilarchive.org"))
        XCTAssertFalse(PodcastArchive.isArchiveHost("web.archive.org.evil.example"))
    }

    func testDirectlyFetchableAllowsSignedMediaButNotUserinfo() {
        // Signed enclosures are fetched from their own host at playback.
        XCTAssertTrue(PodcastArchive.isDirectlyFetchableURL(
            "https://cdn.example.com/ep.mp3?sig=abc&expires=9"))
        XCTAssertFalse(PodcastArchive.isDirectlyFetchableURL("https://user@example.com/ep.mp3"))
        XCTAssertFalse(PodcastArchive.isDirectlyFetchableURL("ftp://example.com/ep.mp3"))
    }

    func testWaybackLookupFailsClosedForTokenisedURLs() {
        XCTAssertNil(FetchFallbacks.waybackLookupURL("https://example.com/a?token=abc"))
        XCTAssertEqual(FetchFallbacks.waybackLookupURL("https://example.com/a")?.host, "archive.org")
        let evil = Data("{\"archived_snapshots\":{\"closest\":{\"available\":true,\"url\":\"https://evil.example/web/20250101000000/https://example.com/a\"}}}".utf8)
        XCTAssertEqual(FetchFallbacks.waybackSnapshots(evil), [])
    }

    // MARK: Findings 3 and 4 — CDX history, scanned memory, budgets, chapters

    func testCDXRequestAsksForFullHistoryRows() {
        let cdx = PodcastArchive.cdxRequest(feedURL: "https://example.com/feed.xml", maxSnapshots: 6)
        XCTAssertTrue(cdx?.url?.absoluteString.contains("limit=\(PodcastArchive.maxCDXRowsPerURL)") == true)
        XCTAssertTrue(cdx?.url?.absoluteString.contains("collapse=digest") == true)
    }

    func testParseCDXScannedMemoryAdvancesSelection() {
        let rows: [[String]] = (2018...2024).map { year in
            ["\(year)0101000000", "https://example.com/feed.xml", "200"]
        }
        let payload: [Any] = [["timestamp", "original", "statuscode"]] + rows.map { $0 as [Any] }
        let data = try! JSONSerialization.data(withJSONObject: payload)
        let first = PodcastArchive.parseCDX(data: data, maxSnapshots: 4)
        XCTAssertEqual(first.totalFound, 7)
        XCTAssertEqual(first.snapshots.map(\.timestamp),
                       ["20180101000000", "20190101000000", "20230101000000", "20240101000000"])
        let scanned = Set(first.snapshots.map { PodcastArchive.snapshotKey($0) })
        let second = PodcastArchive.parseCDX(data: data, maxSnapshots: 4, alreadyScanned: scanned)
        // Real count is unchanged; selection now covers the unscanned middle.
        XCTAssertEqual(second.totalFound, 7)
        XCTAssertEqual(second.snapshots.map(\.timestamp),
                       ["20200101000000", "20210101000000", "20220101000000"])
    }

    func testBudgetShareReservesSlotsForLineageURLs() {
        XCTAssertEqual(PodcastArchive.budgetShare(remainingBudget: 6, remainingURLs: 2), 3)
        XCTAssertEqual(PodcastArchive.budgetShare(remainingBudget: 6, remainingURLs: 3), 2)
        XCTAssertEqual(PodcastArchive.budgetShare(remainingBudget: 6, remainingURLs: 12), 1)
        XCTAssertEqual(PodcastArchive.budgetShare(remainingBudget: 0, remainingURLs: 2), 0)
        XCTAssertEqual(PodcastArchive.budgetShare(remainingBudget: 6, remainingURLs: 0), 0)
        XCTAssertLessThan(PodcastArchive.budgetShare(remainingBudget: 6, remainingURLs: 2), 6)
    }

    func testChapterFetchesToRunBoundsAndDefersRecovered() {
        XCTAssertEqual(PodcastArchive.chapterFetchesToRun(recovered: true, requested: 1000), 0)
        XCTAssertEqual(PodcastArchive.chapterFetchesToRun(recovered: false, requested: 1000),
                       PodcastArchive.maxChapterFetchesPerMerge)
        XCTAssertEqual(PodcastArchive.chapterFetchesToRun(recovered: false, requested: 2), 2)
        XCTAssertEqual(PodcastArchive.chapterFetchesToRun(recovered: false, requested: 0), 0)
    }

    func testScannedSnapshotStoreRoundTripsAndSurvivesRecordRun() {
        let defaults = UserDefaults(suiteName: "PodcastSliceTests-\(UUID().uuidString)")!
        let feedID = "https://example.com/feed.xml"
        XCTAssertTrue(PodcastArchiveStatusStore.scannedSnapshotKeys(feedID: feedID, defaults: defaults).isEmpty)
        let keys = ["20200101000000|https://example.com/feed.xml",
                    "20210101000000|https://example.com/feed.xml"]
        PodcastArchiveStatusStore.recordScannedSnapshots(keys, feedID: feedID, defaults: defaults)
        PodcastArchiveStatusStore.recordScannedSnapshots([keys[0]], feedID: feedID, defaults: defaults)
        XCTAssertEqual(PodcastArchiveStatusStore.scannedSnapshotKeys(feedID: feedID, defaults: defaults),
                       Set(keys))
        PodcastArchiveStatusStore.recordRun(feedID: feedID, recovered: 1, snapshotsScanned: 2,
                                            snapshotsFound: 7, error: nil, defaults: defaults)
        XCTAssertEqual(PodcastArchiveStatusStore.scannedSnapshotKeys(feedID: feedID, defaults: defaults),
                       Set(keys))
        PodcastArchiveStatusStore.clear(feedID: feedID, defaults: defaults)
        XCTAssertTrue(PodcastArchiveStatusStore.scannedSnapshotKeys(feedID: feedID, defaults: defaults).isEmpty)
    }

    func testAmbiguousMediaKeysNeedsDistinctArticles() {
        let shared = PodcastArchive.ambiguousMediaKeys([
            (id: "f:ep1", mediaURL: "https://cdn.example.com/one.mp3?sig=a"),
            (id: "f:ep2", mediaURL: "https://cdn.example.com/one.mp3?sig=b"),
        ])
        XCTAssertEqual(shared, [PodcastArchive.canonicalURL("https://cdn.example.com/one.mp3", media: true)])
        let single = PodcastArchive.ambiguousMediaKeys([
            (id: "f:ep1", mediaURL: "https://cdn.example.com/one.mp3"),
            (id: "f:ep1", mediaURL: "https://cdn.example.com/one.mp3"),
        ])
        XCTAssertTrue(single.isEmpty)
    }
}

/// #8 archive identity, lineage, status side-store, and the recovered
/// merge path in LibraryStore.
final class PodcastArchiveSliceTests: XCTestCase {

    private func entry(_ guid: String, title: String, link: String,
                       media: String? = nil, dateRaw: String = "") -> ParsedEntry {
        ParsedEntry(guid: guid, title: title, link: link,
                    contentHTML: "<p>notes</p>", summaryHTML: nil, author: "Host",
                    dateRaw: dateRaw, date: nil,
                    mediaURL: media, mediaType: media == nil ? nil : "audio/mpeg",
                    chapterURL: nil)
    }

    // MARK: Deduplication across overlapping snapshots

    func testDeduplicateOverlappingSnapshots() {
        let byGUID = entry("ep1", title: "Episode One", link: "https://e.com/1")
        let sameGUIDOtherSnapshot = entry("ep1", title: "Episode One (renamed?)", link: "https://e.com/1")
        let byEnclosure1 = entry("g-old", title: "Second", link: "https://e.com/2",
                                 media: "https://cdn.example.com/ep2.mp3?sig=aaa")
        let byEnclosure2 = entry("g-new", title: "Second", link: "https://e.com/2-new",
                                 media: "https://cdn.example.com/ep2.mp3?sig=bbb")
        let byTitleDate1 = entry("t1", title: "Third Episode!", link: "https://e.com/3",
                                 media: "https://cdn.example.com/ep3a.mp3",
                                 dateRaw: "2020-03-04T05:00:00Z")
        let byTitleDate2 = entry("t2", title: "third episode", link: "https://e.com/3b",
                                 media: "https://cdn.example.com/ep3b.mp3",
                                 dateRaw: "2020-03-04T23:00:00Z")
        let distinct = entry("ep4", title: "Fourth", link: "https://e.com/4")
        let deduped = PodcastArchive.deduplicate(
            entries: [byGUID, sameGUIDOtherSnapshot, byEnclosure1, byEnclosure2,
                      byTitleDate1, byTitleDate2, distinct])
        XCTAssertEqual(deduped.count, 4)
        XCTAssertEqual(deduped.map(\.guid), ["ep1", "g-old", "t1", "ep4"])
    }

    func testDeduplicateFillsGapsFromLaterSnapshot() {
        var sparse = entry("ep1", title: "Episode One", link: "https://e.com/1")
        sparse.contentHTML = ""
        sparse.mediaURL = nil
        let rich = entry("ep1", title: "Episode One", link: "https://e.com/1",
                         media: "https://cdn.example.com/ep1.mp3")
        let deduped = PodcastArchive.deduplicate(entries: [sparse, rich])
        XCTAssertEqual(deduped.count, 1)
        XCTAssertEqual(deduped[0].mediaURL, "https://cdn.example.com/ep1.mp3")
        XCTAssertFalse(deduped[0].contentHTML.isEmpty)
    }

    // MARK: Lineage and status store

    func testLineageURLsFromFeedDocument() {
        let xml = """
        <?xml version="1.0"?>
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"
             xmlns:atom="http://www.w3.org/2005/Atom">
        <channel><title>P</title>
        <itunes:new-feed-url>https://new.example.com/feed.xml</itunes:new-feed-url>
        <atom:link href="/moved/feed.xml" rel="self" type="application/rss+xml"/>
        </channel></rss>
        """
        let urls = PodcastArchive.lineageURLs(inFeedData: Data(xml.utf8),
                                              baseURL: "https://old.example.com/feed.xml")
        XCTAssertEqual(urls, ["https://new.example.com/feed.xml",
                              "https://old.example.com/moved/feed.xml"])
    }

    func testStatusStoreLineageCooldownAndTotals() {
        let defaults = UserDefaults(suiteName: "PodcastSliceTests-\(UUID().uuidString)")!
        let feedID = "https://example.com/feed.xml"
        XCTAssertTrue(PodcastArchiveStatusStore.isDue(feedID: feedID, defaults: defaults))
        PodcastArchiveStatusStore.recordKnownURLs(
            ["https://new.example.com/feed.xml", feedID], feedID: feedID, defaults: defaults)
        PodcastArchiveStatusStore.recordKnownURLs([feedID], feedID: feedID, defaults: defaults)
        XCTAssertEqual(PodcastArchiveStatusStore.load(feedID: feedID, defaults: defaults).knownURLs,
                       [feedID, "https://new.example.com/feed.xml"])
        PodcastArchiveStatusStore.recordRun(feedID: feedID, recovered: 3, snapshotsScanned: 4,
                                            snapshotsFound: 9, error: nil, defaults: defaults)
        PodcastArchiveStatusStore.recordRun(feedID: feedID, recovered: 2, snapshotsScanned: 4,
                                            snapshotsFound: 9, error: "boom", defaults: defaults)
        let status = PodcastArchiveStatusStore.load(feedID: feedID, defaults: defaults)
        XCTAssertEqual(status.totalRecoveredCount, 5)
        XCTAssertEqual(status.lastRecoveredCount, 2)
        XCTAssertEqual(status.lastError, "boom")
        XCTAssertFalse(PodcastArchiveStatusStore.isDue(feedID: feedID, defaults: defaults))
        XCTAssertTrue(PodcastArchiveStatusStore.isDue(
            feedID: feedID, now: Date().addingTimeInterval(8 * 86_400), defaults: defaults))
        XCTAssertTrue(status.spokenSummary.contains("boom"))
        PodcastArchiveStatusStore.clear(feedID: feedID, defaults: defaults)
        XCTAssertEqual(PodcastArchiveStatusStore.load(feedID: feedID, defaults: defaults),
                       PodcastArchiveStatus())
    }

    // MARK: LibraryStore recovered merge

    @MainActor
    private func makeContainer() throws -> ModelContainer {
        try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                           DeletedArticle.self, FilterRule.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @MainActor
    private func makeFeed(_ id: String, in context: ModelContext) -> Feed {
        let feed = Feed(id: id, url: id, title: "Feed \(id)")
        context.insert(feed)
        return feed
    }

    @MainActor
    func testRecoveredMergeIsReadQuietAndDedupesChangedGUID() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = LibraryStore()
        let feed = makeFeed("https://a.example/feed", in: context)
        let current = entry("old-guid", title: "Episode One", link: "https://a.example/1",
                            media: "https://cdn.example.com/one.mp3", dateRaw: "2020-01-02T00:00:00Z")
        XCTAssertEqual(store.merge(entries: [current], into: feed, in: context).added, 1)
        // Same episode in a snapshot under a new GUID, plus one older episode.
        let changedGUID = entry("new-guid", title: "Episode One", link: "https://a.example/1b",
                                media: "https://cdn.example.com/one.mp3?sig=x", dateRaw: "2020-01-02T00:00:00Z")
        let older = entry("ep0", title: "Episode Zero", link: "https://a.example/0",
                          media: "https://cdn.example.com/zero.mp3", dateRaw: "2019-05-01T00:00:00Z")
        let result = store.merge(entries: [changedGUID, older], into: feed, in: context, recovered: true)
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.notifiable, 0)
        let recoveredArticle = try XCTUnwrap(feed.articles.first { $0.id.hasSuffix(":ep0") })
        XCTAssertTrue(recoveredArticle.isRead)
    }

    @MainActor
    func testRecoveredMergeRespectsPermanentTombstone() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = LibraryStore()
        let feed = makeFeed("https://a.example/feed", in: context)
        let doomed = entry("ep1", title: "Episode One", link: "https://a.example/1",
                           media: "https://cdn.example.com/one.mp3")
        store.merge(entries: [doomed], into: feed, in: context)
        try context.save()
        UserDefaults.standard.set("permanent", forKey: "deleteBehavior")
        defer { UserDefaults.standard.removeObject(forKey: "deleteBehavior") }
        let article = try XCTUnwrap(feed.articles.first)
        store.deleteArticle(article, in: context)
        let result = store.merge(entries: [doomed], into: feed, in: context, recovered: true)
        XCTAssertEqual(result.added, 0)
        XCTAssertTrue(feed.articles.isEmpty)
    }

    @MainActor
    func testRecoveredMergeSkipsExistingArticleUnchanged() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = LibraryStore()
        let feed = makeFeed("https://a.example/feed", in: context)
        var current = entry("ep1", title: "Current Title", link: "https://a.example/1",
                            media: "https://cdn.example.com/current.mp3")
        current.contentHTML = "<p>current body</p>"
        current.author = "Current Host"
        XCTAssertEqual(store.merge(entries: [current], into: feed, in: context).added, 1)
        // A normal refresh does update the live article...
        var liveUpdate = current
        liveUpdate.title = "Live Update"
        _ = store.merge(entries: [liveUpdate], into: feed, in: context)
        let article = try XCTUnwrap(feed.articles.first)
        XCTAssertEqual(article.title, "Live Update")
        // ...but a stale snapshot in a recovered merge must not.
        var stale = entry("ep1", title: "Archived Title", link: "https://a.example/1-old",
                          media: "https://cdn.example.com/archived.mp3")
        stale.contentHTML = "<p>archived body</p>"
        stale.author = "Archived Host"
        let result = store.merge(entries: [stale], into: feed, in: context, recovered: true)
        XCTAssertEqual(result.added, 0)
        XCTAssertEqual(feed.articles.count, 1)
        XCTAssertEqual(article.title, "Live Update")
        XCTAssertEqual(article.content, "<p>current body</p>")
        XCTAssertEqual(article.author, "Current Host")
        XCTAssertEqual(article.mediaURL, "https://cdn.example.com/current.mp3")
    }

    @MainActor
    func testRecoveredMergeSuppressesTombstoneByEnclosure() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = LibraryStore()
        let feed = makeFeed("https://a.example/feed", in: context)
        let doomed = entry("ep1", title: "Episode One", link: "https://a.example/1",
                           media: "https://cdn.example.com/one.mp3")
        store.merge(entries: [doomed], into: feed, in: context)
        try context.save()
        // Soft delete: the tombstone snapshot stores the enclosure.
        UserDefaults.standard.set("deleted", forKey: "deleteBehavior")
        defer { UserDefaults.standard.removeObject(forKey: "deleteBehavior") }
        let article = try XCTUnwrap(feed.articles.first)
        store.deleteArticle(article, in: context)
        XCTAssertTrue(feed.articles.isEmpty)
        // Same enclosure (re-signed), but GUID and link both changed.
        let resurrected = entry("ep1-new-guid", title: "Episode One", link: "https://a.example/1-moved",
                                media: "https://cdn.example.com/one.mp3?sig=zzz")
        let result = store.merge(entries: [resurrected], into: feed, in: context, recovered: true)
        XCTAssertEqual(result.added, 0)
        XCTAssertTrue(feed.articles.isEmpty)
        // A different enclosure is a different episode and recovers.
        let other = entry("ep2", title: "Episode Two", link: "https://a.example/2",
                          media: "https://cdn.example.com/two.mp3")
        XCTAssertEqual(store.merge(entries: [other], into: feed, in: context, recovered: true).added, 1)
    }

    @MainActor
    func testRecoveredMergeDefersChapterFetchToPlayback() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = LibraryStore()
        let feed = makeFeed("https://a.example/feed", in: context)
        var recovered = entry("ep9", title: "Episode Nine", link: "https://a.example/9",
                              media: "https://cdn.example.com/nine.mp3")
        recovered.chapterURL = "https://example.com/chapters.json"
        XCTAssertEqual(store.merge(entries: [recovered], into: feed, in: context, recovered: true).added, 1)
        let article = try XCTUnwrap(feed.articles.first)
        // Stored for playback-time loading; nothing fetched at merge time.
        XCTAssertEqual(article.chapterURL, "https://example.com/chapters.json")
        XCTAssertTrue(article.chapters.isEmpty)
    }

    @MainActor
    func testExplicitChaptersWinOverEmbedded() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = LibraryStore()
        let feed = makeFeed("https://a.example/feed", in: context)
        let withExplicit = entry("ep1", title: "Episode One", link: "https://a.example/1",
                                 media: "https://cdn.example.com/one.mp3")
        store.merge(entries: [withExplicit], into: feed, in: context)
        let article = try XCTUnwrap(feed.articles.first)
        article.chapterURL = "https://example.com/chapters.json"
        // Explicit URL present: embedded loading must not run (and must
        // not touch the network).
        let loaded = await store.ensureEmbeddedChapters(article: article, in: context)
        XCTAssertEqual(loaded, 0)
        XCTAssertTrue(article.chapters.isEmpty)
        // Existing chapters also block embedded loading.
        article.chapterURL = nil
        let chapter = Chapter(id: "explicit-1", start: 0, title: "Explicit", article: article)
        article.chapters.append(chapter)
        context.insert(chapter)
        let loadedAgain = await store.ensureEmbeddedChapters(article: article, in: context)
        XCTAssertEqual(loadedAgain, 0)
        XCTAssertEqual(article.chapters.map(\.title), ["Explicit"])
    }
}
