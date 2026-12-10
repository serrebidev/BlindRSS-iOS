// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation

/// Automatic podcast back-catalog recovery (#8), ported from the desktop
/// core/podcast_archive.py scanner and hardened with the Android 0.17.1
/// lessons: archive fetches never carry account cookies or credentials,
/// a changed feed URL still counts as the same feed (lineage), recovered
/// episodes are inserted read and quiet, overlapping snapshots deduplicate
/// by GUID, enclosure, page, and title+date, every scan is bounded, and a
/// failure leaves the library exactly as it was.
///
/// All state lives in a UserDefaults side-store keyed by feed id; no
/// SwiftData schema change is needed. The pure functions (CDX parsing,
/// snapshot selection, identity keys, deduplication, lineage) are unit
/// tested in PodcastSliceTests without any network.
enum PodcastArchive {
    /// Desktop MAX_FEED_LINEAGE.
    static let maxFeedLineageURLs = 12
    /// Desktop MAX_FEED_BYTES.
    static let maxFeedBytes = 10 * 1024 * 1024
    /// Snapshots loaded per recovery run, across every lineage URL.
    static let maxSnapshotsPerRun = 6
    /// Episodes merged per recovery run.
    static let maxRecoveredEntriesPerRun = 1000
    /// Automatic runs skip a feed scanned more recently than this.
    static let automaticCooldown: TimeInterval = 7 * 86_400
    /// Automatic recovery scans at most this many feeds per refresh.
    static let maxAutomaticFeedsPerRun = 2

    // MARK: Cookie-free archive transport

    /// Dedicated session for web.archive.org: ephemeral configuration with
    /// no cookie storage, so hosted-account cookies and tokens can never
    /// leak to the archive (Android 0.17.1 lesson).
    static let archiveSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config)
    }()

    /// A request that provably carries no cookies and no credentials.
    /// `httpShouldHandleCookies = false` is set explicitly so even a
    /// session with storage could not attach any.
    static func archiveRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 30
        request.setValue("BlindRSS-iOS/1.0", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// CDX index request for one feed URL (desktop _cdx_request_url):
    /// successful captures only, digest-collapsed so identical snapshots
    /// are listed once.
    static func cdxRequest(feedURL: String, maxSnapshots: Int) -> URLRequest? {
        guard isUsableFeedURL(feedURL) else { return nil }
        var components = URLComponents(string: "https://web.archive.org/cdx/search/cdx")
        components?.queryItems = [
            URLQueryItem(name: "url", value: feedURL),
            URLQueryItem(name: "output", value: "json"),
            URLQueryItem(name: "fl", value: "timestamp,original,digest,statuscode,mimetype"),
            URLQueryItem(name: "filter", value: "statuscode:200"),
            URLQueryItem(name: "collapse", value: "digest"),
            URLQueryItem(name: "limit", value: String(max(1, maxSnapshots) + 1)),
        ]
        guard let url = components?.url else { return nil }
        return archiveRequest(url: url)
    }

    /// Raw archived feed document (desktop _snapshot_url): the `id_`
    /// suffix serves the original bytes without Wayback rewriting.
    static func snapshotRequest(timestamp: String, originalURL: String) -> URLRequest? {
        guard isUsableFeedURL(originalURL),
              timestamp.allSatisfy(\.isNumber), (1...14).contains(timestamp.count),
              let url = URL(string: "https://web.archive.org/web/\(timestamp)id_/\(originalURL)")
        else { return nil }
        return archiveRequest(url: url)
    }

    /// True for an http(s) URL a public archive may be asked for.
    static func isUsableFeedURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty else { return false }
        return url.scheme == "http" || url.scheme == "https"
    }

    /// Bounded prefix read: streams at most `maxBytes` and stops, so a
    /// server that ignores Range (or an oversized snapshot) cannot make
    /// the app download a whole episode or an unbounded document.
    static func dataPrefix(request: URLRequest, maxBytes: Int, session: URLSession) async -> Data? {
        guard maxBytes > 0 else { return Data() }
        do {
            let (stream, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { return nil }
            var data = Data()
            data.reserveCapacity(min(maxBytes, 1 << 20))
            for try await byte in stream {
                data.append(byte)
                if data.count >= maxBytes { return data }
            }
            return data
        } catch {
            return nil
        }
    }

    static func fetchCDX(feedURL: String, maxSnapshots: Int) async -> (snapshots: [WaybackSnapshot], truncated: Bool, totalFound: Int)? {
        guard let request = cdxRequest(feedURL: feedURL, maxSnapshots: maxSnapshots) else { return nil }
        guard let data = await dataPrefix(request: request, maxBytes: 4 * 1024 * 1024, session: archiveSession) else { return nil }
        return parseCDX(data: data, maxSnapshots: maxSnapshots)
    }

    /// One archived feed document, or nil when it failed or exceeded the
    /// size cap (the caller simply skips that snapshot).
    static func fetchSnapshotData(timestamp: String, originalURL: String) async -> Data? {
        guard let request = snapshotRequest(timestamp: timestamp, originalURL: originalURL) else { return nil }
        guard let data = await dataPrefix(request: request, maxBytes: maxFeedBytes + 1, session: archiveSession),
              data.count <= maxFeedBytes else { return nil }
        return data
    }

    // MARK: CDX parsing and snapshot selection

    struct WaybackSnapshot: Equatable, Sendable {
        var timestamp: String
        var originalURL: String
    }

    /// Parses a CDX JSON payload (header row plus data rows). Rows are
    /// deduplicated, validated, and sorted ascending by timestamp. When
    /// the index holds more than the cap, the returned selection spreads
    /// across the whole history (oldest and newest, see
    /// selectSnapshots) instead of keeping only one end; `truncated`
    /// reports the cap bit and `totalFound` counts every valid row.
    static func parseCDX(data: Data, maxSnapshots: Int) -> (snapshots: [WaybackSnapshot], truncated: Bool, totalFound: Int) {
        guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let header = parsed.first as? [Any] else { return ([], false, 0) }
        var columns: [String: Int] = [:]
        for (index, value) in header.enumerated() {
            if let name = value as? String { columns[name] = index }
        }
        guard let tsIndex = columns["timestamp"], let origIndex = columns["original"] else { return ([], false, 0) }
        var seen = Set<String>()
        var rows: [WaybackSnapshot] = []
        for raw in parsed.dropFirst() {
            guard let row = raw as? [Any], row.count > max(tsIndex, origIndex),
                  let timestamp = row[tsIndex] as? String,
                  let original = row[origIndex] as? String,
                  (1...14).contains(timestamp.count), timestamp.allSatisfy(\.isNumber),
                  isUsableFeedURL(original) else { continue }
            let key = "\(timestamp)|\(original)"
            guard seen.insert(key).inserted else { continue }
            rows.append(WaybackSnapshot(timestamp: timestamp, originalURL: original))
        }
        rows.sort { ($0.timestamp, $0.originalURL) < ($1.timestamp, $1.originalURL) }
        let cap = max(1, maxSnapshots)
        return (selectSnapshots(rows, budget: cap), rows.count > cap, rows.count)
    }

    /// Which snapshots a bounded run loads: all of them when few exist,
    /// otherwise half the oldest (where dropped back catalogues survive)
    /// and half the newest (where recent episodes the current feed still
    /// lacks survive), in ascending order.
    static func selectSnapshots(_ snapshots: [WaybackSnapshot], budget: Int) -> [WaybackSnapshot] {
        let ordered = snapshots.sorted { ($0.timestamp, $0.originalURL) < ($1.timestamp, $1.originalURL) }
        let cap = max(0, budget)
        guard ordered.count > cap else { return ordered }
        let oldestCount = cap / 2
        let newestCount = cap - oldestCount
        return Array(ordered.prefix(oldestCount)) + Array(ordered.suffix(newestCount))
    }

    // MARK: Canonical identity URLs

    private static let trackingQueryNames: Set<String> = ["fbclid", "gclid", "mc_cid", "mc_eid", "ref", "source"]
    private static let volatileMediaQueryNames: Set<String> = [
        "expires", "key-pair-id", "policy", "signature", "sig", "token",
        "x-amz-algorithm", "x-amz-credential", "x-amz-date", "x-amz-expires",
        "x-amz-security-token", "x-amz-signature", "x-amz-signedheaders",
    ]

    /// Unwraps a Wayback URL to the archived original, when it is one.
    static func unwrapWaybackURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().contains("web.archive.org/web/") else { return trimmed }
        let pattern = #"^https?://web\.archive\.org/web/\d{1,14}(?:[a-z]{2}_)?/(https?://.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: trimmed) else { return trimmed }
        return String(trimmed[range])
    }

    /// Canonical identity form of a URL (desktop canonical_url). Identity
    /// only: never used as a request destination.
    static func canonicalURL(_ raw: String, media: Bool = false) -> String {
        let value = unwrapWaybackURL(raw)
        guard var components = URLComponents(string: value),
              let host = components.host?.lowercased(), !host.isEmpty,
              let scheme = components.scheme?.lowercased() else {
            return value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        components.scheme = scheme
        components.host = host
        components.fragment = nil
        if let port = components.port,
           (scheme == "http" && port == 80) || (scheme == "https" && port == 443) {
            components.port = nil
        }
        var path = components.path.isEmpty ? "/" : components.path
        while path.contains("//") { path = path.replacingOccurrences(of: "//", with: "/") }
        if !media, path.count > 1, path.hasSuffix("/") { path.removeLast() }
        components.path = path
        let kept = (components.queryItems ?? []).filter { item in
            let name = item.name.lowercased()
            if name.hasPrefix("utm_") || trackingQueryNames.contains(name) { return false }
            if media && volatileMediaQueryNames.contains(name) { return false }
            return true
        }
        components.queryItems = kept.isEmpty ? nil : kept.sorted {
            ($0.name, $0.value ?? "") < ($1.name, $1.value ?? "")
        }
        return components.url?.absoluteString ?? value
    }

    // MARK: Episode identity and deduplication

    /// Identity keys for one episode (desktop _episode_identity_keys):
    /// GUID, enclosure, page link, and normalized title+publish day.
    /// Any shared key means the same episode, even when a publisher
    /// changed GUIDs or signed enclosure URLs between snapshots.
    static func identityKeys(title: String, guid: String, link: String, mediaURL: String?,
                             date: Date?, dateRaw: String) -> Set<String> {
        var keys = Set<String>()
        let cleanGUID = guid.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanGUID.isEmpty {
            let value = cleanGUID.contains("://") ? canonicalURL(cleanGUID) : cleanGUID.lowercased()
            if !value.isEmpty { keys.insert("guid:\(value)") }
        }
        if let mediaURL, !mediaURL.isEmpty {
            keys.insert("media:\(canonicalURL(mediaURL, media: true))")
        }
        if !link.isEmpty {
            keys.insert("page:\(canonicalURL(link))")
        }
        let normalTitle = normalizedTitle(title)
        if !normalTitle.isEmpty {
            if let day = publishDay(date: date, dateRaw: dateRaw) {
                keys.insert("title-date:\(normalTitle)|\(day)")
            }
        }
        return keys
    }

    static func identityKeys(for entry: ParsedEntry) -> Set<String> {
        identityKeys(title: entry.title, guid: entry.guid, link: entry.link,
                     mediaURL: entry.mediaURL, date: entry.date, dateRaw: entry.dateRaw)
    }

    /// Lowercase alphanumeric words joined by single spaces, so title
    /// punctuation differences between snapshots do not fork identity.
    static func normalizedTitle(_ title: String) -> String {
        var result = ""
        var pendingSpace = false
        for character in title.lowercased() {
            if character.isLetter || character.isNumber {
                if pendingSpace, !result.isEmpty { result.append(" ") }
                pendingSpace = false
                result.append(character)
            } else {
                pendingSpace = true
            }
        }
        return result
    }

    private static let publishDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// yyyy-MM-dd of publication, from the raw date string when it has
    /// one, else from the parsed date in UTC. Empty when unknown.
    static func publishDay(date: Date?, dateRaw: String) -> String? {
        let raw = dateRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.count >= 10 {
            let prefix = String(raw.prefix(10))
            let digits = prefix.filter { $0.isNumber }
            if digits.count == 8, prefix.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
               !prefix.hasPrefix("0001-") {
                return prefix
            }
        }
        guard let date else { return nil }
        let day = publishDayFormatter.string(from: date)
        return day.hasPrefix("0001-") ? nil : day
    }

    /// Overlap merge across snapshots (desktop deduplicate_episodes):
    /// the first sighting wins, later sightings fill its empty fields,
    /// and one episode that bridges two kept rows folds them together.
    static func deduplicate(entries: [ParsedEntry]) -> [ParsedEntry] {
        var kept: [ParsedEntry] = []
        var keysByIndex: [Int: Set<String>] = [:]
        var indexByKey: [String: Int] = [:]
        var removed = Set<Int>()
        for entry in entries {
            let keys = identityKeys(for: entry)
            let matches = Array(Set(keys.compactMap { indexByKey[$0] })).sorted()
            guard let survivor = matches.first else {
                let index = kept.count
                kept.append(entry)
                keysByIndex[index] = keys
                for key in keys { indexByKey[key] = index }
                continue
            }
            fillGaps(of: &kept[survivor], from: entry)
            var allKeys = keys.union(keysByIndex[survivor] ?? [])
            for other in matches.dropFirst() {
                let duplicate = kept[other]
                fillGaps(of: &kept[survivor], from: duplicate)
                removed.insert(other)
                allKeys.formUnion(keysByIndex[other] ?? [])
            }
            keysByIndex[survivor] = allKeys
            for key in allKeys { indexByKey[key] = survivor }
        }
        return kept.enumerated().filter { !removed.contains($0.offset) }.map(\.element)
    }

    private static func fillGaps(of kept: inout ParsedEntry, from other: ParsedEntry) {
        if kept.title.isEmpty { kept.title = other.title }
        if kept.link.isEmpty { kept.link = other.link }
        if kept.contentHTML.isEmpty { kept.contentHTML = other.contentHTML }
        if (kept.summaryHTML ?? "").isEmpty { kept.summaryHTML = other.summaryHTML }
        if kept.author.isEmpty { kept.author = other.author }
        if kept.date == nil { kept.date = other.date }
        if kept.date?.timeIntervalSince1970 == 0, other.date != nil { kept.date = other.date }
        if kept.dateRaw.isEmpty { kept.dateRaw = other.dateRaw }
        if (kept.mediaURL ?? "").isEmpty { kept.mediaURL = other.mediaURL }
        if (kept.mediaType ?? "").isEmpty { kept.mediaType = other.mediaType }
        if (kept.chapterURL ?? "").isEmpty { kept.chapterURL = other.chapterURL }
        if kept.inlineChapters.isEmpty { kept.inlineChapters = other.inlineChapters }
        if kept.guid.isEmpty { kept.guid = other.guid }
    }

    // MARK: Feed lineage

    /// Feed URLs a document advertises as its successor: itunes
    /// new-feed-url elements and Atom rel="self" links (desktop
    /// _feed_lineage_urls). Relative values resolve against the base.
    static func lineageURLs(inFeedData data: Data, baseURL: String) -> [String] {
        guard data.count <= maxFeedBytes,
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
        else { return [] }
        let base = URL(string: baseURL)
        var found: [String] = []
        func add(_ raw: String) {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, found.count < maxFeedLineageURLs else { return }
            let resolved: String
            if let base, let url = URL(string: value, relativeTo: base) {
                resolved = url.absoluteURL.absoluteString
            } else {
                resolved = value
            }
            guard isUsableFeedURL(resolved), resolved != baseURL, !found.contains(resolved) else { return }
            found.append(resolved)
        }
        let range = NSRange(text.startIndex..., in: text)
        if let regex = try? NSRegularExpression(
            pattern: #"<(?:[A-Za-z0-9_]+:)?new-feed-url[^>]*>([^<]+)</(?:[A-Za-z0-9_]+:)?new-feed-url>"#,
            options: .caseInsensitive) {
            for match in regex.matches(in: text, range: range) where match.numberOfRanges > 1 {
                if let group = Range(match.range(at: 1), in: text) { add(String(text[group])) }
            }
        }
        if let regex = try? NSRegularExpression(pattern: #"<(?:[A-Za-z0-9_]+:)?link\b[^>]*>"#, options: .caseInsensitive) {
            for match in regex.matches(in: text, range: range) {
                guard let tagRange = Range(match.range, in: text) else { continue }
                let tag = String(text[tagRange])
                guard tag.range(of: #"rel\s*=\s*["']self["']"#, options: .regularExpression) != nil,
                      let href = attribute("href", in: tag) else { continue }
                add(href)
            }
        }
        return found
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: #"\b"# + name + #"\s*=\s*["']([^"']*)["']"#, options: .caseInsensitive),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
              match.numberOfRanges > 1,
              let group = Range(match.range(at: 1), in: tag) else { return nil }
        return String(tag[group])
    }
}

// MARK: - Per-feed recovery status side-store

/// Recovery state for one feed: the URLs the feed is known under (its
/// lineage), when automatic recovery last ran, what it recovered, and
/// the last error to show the owner. Stored as JSON in UserDefaults so
/// no SwiftData migration is needed; a corrupt or missing entry simply
/// reads as never run and the next scan rewrites it.
struct PodcastArchiveStatus: Codable, Equatable {
    /// Feed URLs this feed id is known under, current first. A changed
    /// feed URL still recovers into the same feed because every known
    /// URL is scanned and merged into it.
    var knownURLs: [String] = []
    var lastRun: Date?
    var lastRecoveredCount = 0
    var totalRecoveredCount = 0
    var lastSnapshotsScanned = 0
    var lastSnapshotsFound = 0
    var lastError: String?

    /// Spoken summary for the status UI and VoiceOver.
    var spokenSummary: String {
        var parts: [String] = []
        if let lastRun {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .full
            parts.append("Last run \(formatter.localizedString(for: lastRun, relativeTo: Date()))")
        } else {
            parts.append("Never run")
        }
        parts.append("\(totalRecoveredCount) episodes recovered in total")
        if lastSnapshotsFound > 0 {
            parts.append("\(lastSnapshotsScanned) of \(lastSnapshotsFound) snapshots scanned last time")
        }
        if let lastError, !lastError.isEmpty {
            parts.append("Last error: \(lastError)")
        }
        return parts.joined(separator: ". ") + "."
    }
}

enum PodcastArchiveStatusStore {
    static func key(feedID: String) -> String { "podcastArchive.status.\(feedID)" }

    static func load(feedID: String, defaults: UserDefaults = .standard) -> PodcastArchiveStatus {
        guard let data = defaults.data(forKey: key(feedID: feedID)),
              let status = try? JSONDecoder().decode(PodcastArchiveStatus.self, from: data) else {
            return PodcastArchiveStatus()
        }
        return status
    }

    static func save(_ status: PodcastArchiveStatus, feedID: String, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(status) else { return }
        defaults.set(data, forKey: key(feedID: feedID))
    }

    static func clear(feedID: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(feedID: feedID))
    }

    /// Records feed URLs under this feed id, given URLs first, capped
    /// at the lineage limit. The current feed URL always leads.
    static func recordKnownURLs(_ urls: [String], feedID: String, defaults: UserDefaults = .standard) {
        var status = load(feedID: feedID, defaults: defaults)
        var merged: [String] = []
        for url in urls + status.knownURLs where PodcastArchive.isUsableFeedURL(url) {
            if !merged.contains(url), merged.count < PodcastArchive.maxFeedLineageURLs {
                merged.append(url)
            }
        }
        status.knownURLs = merged
        save(status, feedID: feedID, defaults: defaults)
    }

    static func recordRun(feedID: String, recovered: Int, snapshotsScanned: Int,
                          snapshotsFound: Int, error: String?,
                          defaults: UserDefaults = .standard) {
        var status = load(feedID: feedID, defaults: defaults)
        status.lastRun = Date()
        status.lastRecoveredCount = recovered
        status.totalRecoveredCount += recovered
        status.lastSnapshotsScanned = snapshotsScanned
        status.lastSnapshotsFound = snapshotsFound
        status.lastError = error
        save(status, feedID: feedID, defaults: defaults)
    }

    /// Whether the automatic schedule owes this feed a scan: never
    /// scanned, or scanned longer ago than the cooldown. A failed run
    /// stamps lastRun too, so a dead archive URL is retried on the
    /// schedule instead of on every refresh.
    static func isDue(feedID: String, now: Date = Date(),
                      cooldown: TimeInterval = PodcastArchive.automaticCooldown,
                      defaults: UserDefaults = .standard) -> Bool {
        guard let lastRun = load(feedID: feedID, defaults: defaults).lastRun else { return true }
        return now.timeIntervalSince(lastRun) >= cooldown
    }
}
