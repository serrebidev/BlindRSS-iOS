// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation
import SwiftData
import XCTest

/// The RSS log: privacy first (nothing credential-shaped may reach
/// the file or an export), then bounds and coalescing, then the
/// real import and refresh paths against fake responses only.
final class RSSLogTests: XCTestCase {
    private var directory: URL!
    private let now = Date(timeIntervalSince1970: 1_796_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rss-log-tests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        FakeProviderProtocol.reset()
    }

    private func makeStore() -> RSSLogStore {
        RSSLogStore(fileURL: directory.appendingPathComponent("rss-log.json"))
    }

    // MARK: Privacy

    func testSanitizedURLStripsCredentialsAndKeepsHarmlessParameters() {
        XCTAssertEqual(
            RSSLogPrivacy.sanitizedURL(
                "https://brandon:hunter2@feeds.example.com/rss?channel_id=UC123&token=supersecret&author=5#part"),
            "https://feeds.example.com/rss?channel_id=UC123&author=5")
        // Signed and keyed spellings, every separator style.
        for raw in [
            "https://x.example/f?X-Amz-Signature=abc&X-Amz-Expires=9&id=1",
            "https://x.example/f?api_key=abc&id=1",
            "https://x.example/f?apiKey=abc&id=1",
            "https://x.example/f?access-token=abc&id=1",
            "https://x.example/f?key=abc&sig=def&code=ghi&id=1",
            "https://x.example/f?session_id=abc&password=def&id=1",
            "https://x.example/f?GoogleAccessId=abc&Signature=def&id=1",
        ] {
            let clean = RSSLogPrivacy.sanitizedURL(raw)
            XCTAssertEqual(clean, "https://x.example/f?id=1", raw)
        }
        XCTAssertEqual(RSSLogPrivacy.sanitizedURL("https://x.example/f?token=abc"),
                       "https://x.example/f")
        XCTAssertEqual(RSSLogPrivacy.sanitizedURL("  "), "")
    }

    func testBrokenAddressesAndErrorTextAreRedactedNotKeptRaw() {
        // Too broken to parse is exactly what an import failure shows.
        let broken = RSSLogPrivacy.sanitizedURL("ht tp://user:hunter2@x.example/f?token=supersecret")
        XCTAssertFalse(broken.contains("hunter2"), broken)
        XCTAssertFalse(broken.contains("supersecret"), broken)

        let message = RSSLogPrivacy.sanitizedText(
            "Refused https://user:hunter2@x.example/f?token=supersecret&id=1 "
                + "Authorization: Bearer abc.def.ghi Cookie: session=xyz")
        for secret in ["hunter2", "supersecret", "abc.def.ghi", "session=xyz"] {
            XCTAssertFalse(message.contains(secret), message)
        }
        XCTAssertTrue(message.contains("id=1"), message)
        XCTAssertLessThanOrEqual(RSSLogPrivacy.sanitizedText(String(repeating: "a", count: 5000)).count, 501)
    }

    // MARK: Bounds, coalescing, persistence

    func testStorePersistsBoundsAndPrunes() throws {
        let store = makeStore()
        store.record(category: .refresh, failed: true, feedTitle: "Old",
                     url: "https://x.example/old", message: "Gone.",
                     date: now.addingTimeInterval(-31 * 24 * 3600))
        store.record(category: .refresh, failed: true, feedTitle: "New",
                     url: "https://x.example/new", message: "HTTP 500.", date: now)
        // The 31-day-old line went when the new one landed, and a
        // fresh store over the same file sees the same log.
        XCTAssertEqual(makeStore().entries(now: now).map(\.feedTitle), ["New"])

        for index in 0..<505 {
            store.record(category: .feedImport, failed: index.isMultiple(of: 2),
                         feedTitle: "Feed \(index)", url: "https://x.example/\(index)",
                         message: "OPML import.", date: now.addingTimeInterval(TimeInterval(index)))
        }
        let entries = store.entries(now: now.addingTimeInterval(505))
        XCTAssertEqual(entries.count, RSSLogStore.maximumEntries)
        XCTAssertEqual(entries.first?.feedTitle, "Feed 504")
        XCTAssertFalse(entries.contains { $0.feedTitle == "New" })

        store.clear()
        XCTAssertTrue(store.entries(now: now).isEmpty)
        XCTAssertTrue(makeStore().entries(now: now).isEmpty)
    }

    func testRefreshFailuresCoalesceButImportsNeverDo() {
        let store = makeStore()
        for minute in 0..<12 {
            store.record(category: .refresh, failed: true, feedTitle: "Dead",
                         url: "https://x.example/f?token=supersecret",
                         message: "The feed server returned HTTP 404.",
                         date: now.addingTimeInterval(TimeInterval(minute * 300)))
        }
        // A different reason is a different line, and so is the same
        // failure more than a day later.
        store.record(category: .refresh, failed: true, feedTitle: "Dead",
                     url: "https://x.example/f", message: "Timed out.",
                     date: now.addingTimeInterval(3600))
        store.record(category: .refresh, failed: true, feedTitle: "Dead",
                     url: "https://x.example/f",
                     message: "The feed server returned HTTP 404.",
                     date: now.addingTimeInterval(3 * 24 * 3600))
        let refresh = store.entries(now: now.addingTimeInterval(3 * 24 * 3600))
        XCTAssertEqual(refresh.count, 3)
        XCTAssertEqual(refresh.first { $0.repeats > 1 }?.repeats, 12)
        XCTAssertFalse(refresh.contains { $0.url.contains("supersecret") })

        for _ in 0..<3 {
            store.record(category: .feedImport, failed: true, feedTitle: "Dead",
                         url: "https://x.example/f", message: "OPML import failed.",
                         date: now.addingTimeInterval(3 * 24 * 3600))
        }
        let all = store.entries(now: now.addingTimeInterval(3 * 24 * 3600))
        XCTAssertEqual(all.filter { $0.category == .feedImport }.count, 3)
    }

    func testCorruptLogFileReadsAsEmptyAndRecovers() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("rss-log.json"))
        let store = makeStore()
        XCTAssertTrue(store.entries(now: now).isEmpty)
        store.record(category: .refresh, failed: true, message: "Back.", date: now)
        XCTAssertEqual(makeStore().entries(now: now).count, 1)
    }

    func testExportAndSpokenSummaryCarryEverythingButSecrets() {
        let store = makeStore()
        let entry = store.record(category: .feedImport, failed: true, feedTitle: "Private Show",
                                 url: "https://user:hunter2@x.example/f?token=supersecret&id=7",
                                 message: "OPML import failed. The feed server returned HTTP 403.",
                                 date: now)
        let text = store.exportText(now: now)
        XCTAssertTrue(text.hasPrefix("BlindRSS RSS Log"))
        XCTAssertTrue(text.contains("Import | Failed | Private Show | https://x.example/f?id=7"))
        XCTAssertTrue(text.contains("HTTP 403"))
        for secret in ["hunter2", "supersecret"] {
            XCTAssertFalse(text.contains(secret))
            XCTAssertFalse(entry.spokenSummary.contains(secret))
        }
        XCTAssertTrue(entry.spokenSummary.contains("Import failed."))
        XCTAssertTrue(entry.spokenSummary.contains("Feed: Private Show."))
        XCTAssertTrue(entry.spokenSummary.contains("Address: https://x.example/f?id=7"))
        XCTAssertTrue(makeStore().exportText([], now: now).contains("No entries."))
    }

    func testImportAnnouncementCountsAndPointsAtTheLog() {
        XCTAssertEqual(
            FeedImportOutcome(imported: 40, alreadySubscribed: 2, failed: 3)
                .announcement(source: "OPML"),
            "OPML import complete. 40 imported, 2 already subscribed, 3 failed. "
                + "See Settings, Diagnostics, RSS Log for which feeds failed and why.")
        XCTAssertEqual(FeedImportOutcome(imported: 4).announcement(source: "OPML"),
                       "OPML import complete. 4 imported, none failed.")
    }

    // MARK: The real paths, fake responses only

    @MainActor
    private func makeLibrary(log: RSSLogStore) throws -> (LibraryStore, ModelContainer) {
        let container = try ModelContainer(
            for: Feed.self, Article.self, Chapter.self, DeletedArticle.self, FilterRule.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeProviderProtocol.self]
        FakeProviderProtocol.reset()
        return (LibraryStore(session: URLSession(configuration: configuration),
                             hostedConfig: { nil }, rssLog: log), container)
    }

    @MainActor
    func testOPMLImportLogsEveryFeedAndCountsHonestly() async throws {
        let log = makeStore()
        let (store, container) = try makeLibrary(log: log)
        let context = container.mainContext
        let rss = Data("""
        <?xml version="1.0"?><rss version="2.0"><channel><title>Good Show</title>
        <item><title>One</title><link>https://good.example/1</link><guid>1</guid></item>
        </channel></rss>
        """.utf8)
        FakeProviderProtocol.responder = { request in
            (request.url?.host ?? "").hasPrefix("good") ? (200, rss) : (404, Data())
        }
        context.insert(Feed(id: "https://known.example/feed", url: "https://known.example/feed",
                            title: "Known Show"))
        try context.save()

        let outcome = await store.importFeeds([
            .init(title: "Good", xmlURL: "https://good.example/feed?token=supersecret&id=7",
                  category: "Tech / News"),
            .init(title: "Dead Show", xmlURL: "https://dead.example/feed", category: "Tech"),
            .init(title: "Broken", xmlURL: "not a feed address", category: "Tech"),
            .init(title: "Known", xmlURL: "https://known.example/feed", category: "Uncategorized"),
        ], source: "OPML", in: context)

        XCTAssertEqual(outcome, FeedImportOutcome(imported: 1, alreadySubscribed: 1, failed: 2))
        let entries = log.entries()
        XCTAssertEqual(entries.count, 4)
        XCTAssertTrue(entries.allSatisfy { $0.category == .feedImport })
        let good = try XCTUnwrap(entries.first { $0.feedTitle == "Good Show" })
        XCTAssertFalse(good.failed)
        XCTAssertEqual(good.url, "https://good.example/feed?id=7")
        XCTAssertTrue(good.message.contains("Tech"), good.message)
        let dead = try XCTUnwrap(entries.first { $0.feedTitle == "Dead Show" })
        XCTAssertTrue(dead.failed)
        XCTAssertTrue(dead.message.contains("HTTP 404"), dead.message)
        let broken = try XCTUnwrap(entries.first { $0.feedTitle == "Broken" })
        XCTAssertTrue(broken.failed)
        XCTAssertTrue(broken.message.contains("not a valid feed URL"), broken.message)
        let known = try XCTUnwrap(entries.first { $0.feedTitle == "Known Show" })
        XCTAssertTrue(known.message.contains("already subscribed"), known.message)
        XCTAssertFalse(log.exportText().contains("supersecret"))
        // The dead and broken feeds really are absent, not half-added.
        XCTAssertEqual(try context.fetch(FetchDescriptor<Feed>()).count, 2)
    }

    @MainActor
    func testRefreshFailureIsLoggedOncePerDayWithACount() async throws {
        let log = makeStore()
        let (store, container) = try makeLibrary(log: log)
        let context = container.mainContext
        FakeProviderProtocol.status = 500
        let feed = Feed(id: "https://dead.example/feed?token=supersecret",
                        url: "https://dead.example/feed?token=supersecret", title: "Dead Show")
        context.insert(feed)
        try context.save()

        await store.refresh(feed: feed, in: context)
        await store.refresh(feed: feed, in: context)

        XCTAssertEqual(feed.consecutiveFailures, 2)
        let entries = log.entries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.category, .refresh)
        XCTAssertEqual(entries.first?.repeats, 2)
        XCTAssertEqual(entries.first?.url, "https://dead.example/feed")
        XCTAssertTrue(entries.first?.message.contains("HTTP 500") ?? false)
    }

    @MainActor
    func testUnparseableFeedAddressIsLoggedNotDropped() async throws {
        let log = makeStore()
        let (store, container) = try makeLibrary(log: log)
        let context = container.mainContext
        let feed = Feed(id: "broken", url: "ht tp://x.example/feed", title: "Broken Show")
        context.insert(feed)
        try context.save()

        await store.refreshAll(feeds: [feed], in: context, quiet: true)
        // Let refresh's background archive task run while this
        // test's in-memory container is still alive.
        try? await Task.sleep(for: .milliseconds(100))

        let entries = log.entries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.feedTitle, "Broken Show")
        XCTAssertTrue(entries.first?.message.contains("not a valid URL") ?? false)
    }

    func testFullTextAnswersAreNotLoggedAsFailures() async {
        let log = makeStore()
        let previous = FullTextService.rssLog
        FullTextService.rssLog = log
        defer { FullTextService.rssLog = previous }
        // No web page at all: an answer, not a recovery failure, and
        // no network is touched proving it.
        do {
            _ = try await FullTextService.fetchFullText(articleID: "a", url: "", feedText: "x")
            XCTFail("expected noLink")
        } catch {
            XCTAssertEqual(error as? FullTextService.Failure, .noLink)
        }
        XCTAssertTrue(log.entries().isEmpty)
    }
}

/// Every request fails the way a phone with no connection fails.
final class OfflineProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

extension RSSLogTests {
    @MainActor
    func testOfflineRefreshIsOneLogLineNotOnePerFeed() async throws {
        let log = makeStore()
        let container = try ModelContainer(
            for: Feed.self, Article.self, Chapter.self, DeletedArticle.self, FilterRule.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineProtocol.self]
        let store = LibraryStore(session: URLSession(configuration: configuration),
                                 hostedConfig: { nil }, rssLog: log)
        let context = container.mainContext
        let feeds = (0..<5).map { index in
            Feed(id: "https://x\(index).example/feed", url: "https://x\(index).example/feed",
                 title: "Show \(index)")
        }
        feeds.forEach(context.insert)
        try context.save()

        await store.refreshAll(feeds: feeds, in: context, quiet: true)
        // Let refresh's background archive task run while this
        // test's in-memory container is still alive.
        try? await Task.sleep(for: .milliseconds(100))

        // Each feed row still knows it failed; the log holds the one
        // fact behind all five, counted.
        XCTAssertTrue(feeds.allSatisfy { $0.consecutiveFailures == 1 })
        let entries = log.entries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.repeats, 5)
        XCTAssertTrue(entries.first?.message.contains("could not reach the internet") ?? false)
    }
}
