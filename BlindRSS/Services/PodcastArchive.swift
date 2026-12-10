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
    /// CDX rows requested per lineage URL. The run still loads only
    /// `maxSnapshotsPerRun` snapshots, but the index must return enough
    /// rows to see the feed's whole history: requesting only
    /// budget+1 rows capped `snapshotsFound` at the budget and meant
    /// repeat runs rescanned the same first snapshots while lineage
    /// URLs never got a slot (#8 audit, finding 3).
    static let maxCDXRowsPerURL = 1000
    /// Scanned snapshot keys retained per feed in the side-store, so
    /// repeat runs advance through history instead of rescanning.
    static let maxScannedSnapshotsStored = 5000
    /// Explicit chapter documents fetched per ordinary merge. Recovered
    /// merges fetch none (deferred to playback, finding 4).
    static let maxChapterFetchesPerMerge = 4
    /// Episodes merged per recovery run.
    static let maxRecoveredEntriesPerRun = 1000
    /// Automatic runs skip a feed scanned more recently than this.
    static let automaticCooldown: TimeInterval = 7 * 86_400
    /// Automatic recovery scans at most this many feeds per refresh.
    static let maxAutomaticFeedsPerRun = 2

    // MARK: Cookie-free archive transport

    /// Redirect guard for the archive session: a redirect is followed
    /// only while it stays inside the archive.org host family. Anything
    /// else is cancelled (fail closed), so a redirect can never carry
    /// the requested feed URL — or anything else — to a third-party
    /// host (finding 1).
    final class ArchiveRedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            if let host = request.url?.host, PodcastArchive.isArchiveHost(host) {
                completionHandler(request)
            } else {
                completionHandler(nil)
            }
        }
    }

    private static let archiveRedirectDelegate = ArchiveRedirectDelegate()

    /// True for web.archive.org, archive.org, and other archive.org
    /// subdomains (lowercased, trailing dots ignored).
    static func isArchiveHost(_ host: String) -> Bool {
        let normalized = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return normalized == "archive.org" || normalized.hasSuffix(".archive.org")
    }

    /// Dedicated session for web.archive.org: ephemeral configuration with
    /// no cookie storage, so hosted-account cookies and tokens can never
    /// leak to the archive (Android 0.17.1 lesson), plus the redirect
    /// guard above.
    static let archiveSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config, delegate: archiveRedirectDelegate, delegateQueue: nil)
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
    /// are listed once. The row limit is the CDX cap, not the run
    /// budget: the caller selects a spread of `maxSnapshots` from the
    /// full list, so `snapshotsFound` can report the real history size
    /// and repeat runs can advance past already-scanned snapshots
    /// (finding 3). The `maxSnapshots` parameter is kept for call-site
    /// compatibility and only raises the request limit above the cap.
    static func cdxRequest(feedURL: String, maxSnapshots: Int) -> URLRequest? {
        guard isUsableFeedURL(feedURL) else { return nil }
        let limit = max(maxCDXRowsPerURL, maxSnapshots + 1)
        var components = URLComponents(string: "https://web.archive.org/cdx/search/cdx")
        components?.queryItems = [
            URLQueryItem(name: "url", value: feedURL),
            URLQueryItem(name: "output", value: "json"),
            URLQueryItem(name: "fl", value: "timestamp,original,digest,statuscode,mimetype"),
            URLQueryItem(name: "filter", value: "statuscode:200"),
            URLQueryItem(name: "collapse", value: "digest"),
            URLQueryItem(name: "limit", value: String(limit)),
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

    /// True for an http(s) URL that may be disclosed to a third-party
    /// archive (web.archive.org), fail closed (finding 1).
    ///
    /// The CDX and snapshot requests carry the full feed URL to
    /// web.archive.org, so cookie-free transport alone is not enough:
    /// a tokenised or credentialed private feed would disclose its
    /// credentials in the archive's logs. Both automatic and manual
    /// recovery refuse such URLs — a manual run for the user's own
    /// private feed would leak the same way, so there is no override.
    ///
    /// Desktop pattern followed where present: core/podcast_archive.py
    /// delegates to utils._validated_public_http_url, which rejects
    /// non-http(s), userinfo, localhost, non-global IP literals, and
    /// hosts resolving to non-global addresses. iOS cannot pre-resolve
    /// DNS without a network round trip on this synchronous predicate,
    /// so DNS-based checks are dropped; instead this goes further and
    /// also rejects sensitive query keys, signed-URL parameter pairs,
    /// long opaque query values and path segments, and fragments with
    /// data. Normal public feeds (ordinary paths and short, plain
    /// query values such as `?v=2`) are allowed.
    static func isUsableFeedURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\\"),
              !trimmed.contains(where: { $0.isWhitespace }),
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.user == nil, components.password == nil,
              let rawHost = components.host, !rawHost.isEmpty else { return false }
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !host.isEmpty, !isPrivateOrLocalHost(host) else { return false }
        // Query names and values: sensitive keys, signed pairs, opaque values.
        let items = components.queryItems ?? []
        let names = Set(items.map { $0.name.lowercased() })
        if names.contains(where: { isSensitiveQueryName($0) }) { return false }
        // Signed-URL pattern: an expiry alongside any signature material.
        let hasExpiry = names.contains(where: { ["expires", "expiry", "exp", "expire", "validuntil", "valid_until"].contains($0) })
        let hasSignatureMaterial = names.contains(where: {
            $0 == "sig" || $0 == "signature" || $0 == "policy" || $0 == "credential"
                || $0.hasPrefix("x-amz-") || $0.contains("signature")
        })
        if hasExpiry, hasSignatureMaterial { return false }
        for item in items {
            if let value = item.value, value.count >= 20, looksLikeOpaqueToken(value) { return false }
        }
        // Path segments that look like opaque tokens (long, mixed,
        // high-diversity, hex blobs, UUIDs). Ordinary segments such as
        // "feed.xml", show slugs, and numeric ids stay allowed.
        for segment in components.path.split(separator: "/") {
            let decoded = String(segment).removingPercentEncoding ?? String(segment)
            let stem = decoded.split(separator: ".").first.map(String.init) ?? decoded
            if stem.count >= 20, looksLikeOpaqueToken(stem) { return false }
            if isUUIDShaped(stem) { return false }
            if stem.count >= 32, stem.allSatisfy({ $0.isHexDigit }) { return false }
        }
        // Fragments are never needed by a feed URL sent to an archive;
        // one carrying data (tokens and key=value pairs live there) fails closed.
        if let fragment = components.fragment, !fragment.isEmpty {
            let lowered = fragment.lowercased()
            let hasSeparator = lowered.contains(where: { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "_" })
            if lowered.contains("=") && hasSeparator || looksLikeOpaqueToken(fragment) {
                return false
            }
            if ["token", "secret", "auth", "password", "session"].contains(where: { lowered.contains($0) }) { return false }
        }
        return true
    }

    /// True for a URL fetched directly from its own host (embedded
    /// chapter Range reads): http(s), a host, and no userinfo. Query
    /// tokens are allowed here — a signed enclosure URL is meant for
    /// that host, and blocking it would break chapter reads for most
    /// commercial podcasts. This predicate must never be used for a
    /// URL disclosed to a third party; that is `isUsableFeedURL`.
    static func isDirectlyFetchableURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\\"),
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.user == nil, components.password == nil,
              let host = components.host, !host.isEmpty else { return false }
        return true
    }

    /// Hosts that must never be sent to a public archive: localhost
    /// and trailing-dot variants, .local / .localhost / .internal
    /// names, single-label LAN names, and non-global IP literals
    /// (loopback, RFC1918, link-local, multicast/reserved, unique-local).
    /// `host` must already be lowercased with trailing dots stripped.
    static func isPrivateOrLocalHost(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local")
            || host.hasSuffix(".internal") || host.hasSuffix(".home") || host.hasSuffix(".lan") {
            return true
        }
        if !host.contains(".") { return true } // single-label LAN name or bare integer
        if host.contains(":") { // IPv6 literal (URL.host drops the brackets)
            let lowered = host.lowercased()
            if lowered == "::1" || lowered == "::" { return true }
            if lowered.hasPrefix("fe8") || lowered.hasPrefix("fe9") || lowered.hasPrefix("fea")
                || lowered.hasPrefix("feb") || lowered.hasPrefix("fc")
                || lowered.hasPrefix("fd") || lowered.hasPrefix("ff") { return true }
            return false
        }
        let labels = host.split(separator: ".")
        // All-numeric dotted hosts must be a canonical IPv4 quad; anything
        // else (decimal/hex/obfuscated forms) fails closed.
        if labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) {
            guard labels.count == 4 else { return true }
            var octets: [Int] = []
            for label in labels {
                guard let value = Int(label), (0...255).contains(value), String(value) == String(label) || label.count == 1 || !String(label).hasPrefix("0") else { return true }
                octets.append(value)
            }
            let a = octets[0], b = octets[1]
            if a == 0 || a == 10 || a == 127 || a >= 224 { return true }
            if a == 172, (16...31).contains(b) { return true }
            if a == 192, b == 168 { return true }
            if a == 169, b == 254 { return true }
            if a == 100, (64...127).contains(b) { return true } // CGNAT shared space
            return false
        }
        return false
    }

    private static let sensitiveQueryNamesExact: Set<String> = [
        "token", "key", "api_key", "apikey", "auth", "password", "passwd", "secret",
        "sig", "signature", "access_token", "feed_token", "private", "user", "username",
        "email", "session", "jwt", "credential", "credentials", "pin", "code",
        "accesskey", "access_key", "secretkey", "secret_key", "client_secret",
        "authorization", "bearer", "sessionid", "session_id", "sid", "uuid",
        "hash", "digest", "hmac", "nonce", "salt", "otp", "totp",
    ]

    /// Broad, case-insensitive sensitive query-name match (callers
    /// lowercase): exact names, signed-service prefixes, and
    /// token/secret/password-flavoured compound names.
    static func isSensitiveQueryName(_ lowercasedName: String) -> Bool {
        if sensitiveQueryNamesExact.contains(lowercasedName) { return true }
        if lowercasedName.hasPrefix("x-amz-") || lowercasedName.hasPrefix("x-google-") { return true }
        if lowercasedName.contains("token") || lowercasedName.contains("secret")
            || lowercasedName.contains("password") || lowercasedName.contains("passwd")
            || lowercasedName.contains("credential") || lowercasedName.contains("apikey")
            || lowercasedName.contains("api_key") || lowercasedName.contains("api-key") {
            return true
        }
        if lowercasedName.hasSuffix("_key") || lowercasedName.hasSuffix("_sig")
            || lowercasedName.hasSuffix("_signature") || lowercasedName.hasSuffix("_auth")
            || lowercasedName.hasSuffix("_session") { return true }
        if lowercasedName.hasPrefix("auth_") || lowercasedName.hasPrefix("auth-") { return true }
        return false
    }

    /// Crude opacity test for a query value or path segment: long
    /// enough, enough distinct characters, and drawn from at least
    /// three character classes. Plain words, slugs, numbers, and
    /// filenames do not qualify.
    static func looksLikeOpaqueToken(_ value: String) -> Bool {
        let count = value.count
        guard count >= 20 else { return false }
        var hasLower = false, hasUpper = false, hasDigit = false, hasOther = false
        var hasStrongPunctuation = false
        for character in value {
            if character.isLowercase { hasLower = true }
            else if character.isUppercase { hasUpper = true }
            else if character.isNumber { hasDigit = true }
            else {
                hasOther = true
                // Slugs use hyphens and underscores between words; token
                // alphabets also use +, /, =, %, and similar marks.
                if character != "-" && character != "_" && character != "." { hasStrongPunctuation = true }
            }
        }
        let classes = [hasLower, hasUpper, hasDigit, hasOther].filter { $0 }.count
        let distinct = Set(value).count
        if count >= 48 { return distinct >= 12 && classes >= 2 && (hasUpper || hasStrongPunctuation || hasDigit) }
        // Mixed case or strong punctuation separates tokens from
        // all-lowercase dated slugs such as "episode-2023-01-01-title".
        return distinct >= 10 && classes >= 3 && (hasUpper || hasStrongPunctuation)
    }

    private static func isUUIDShaped(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.count) == [8, 4, 4, 4, 12] else { return false }
        return parts.allSatisfy { part in part.allSatisfy(\.isHexDigit) }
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
            // Archive requests must end in the archive.org family (finding 1):
            // the session delegate already cancels off-family redirects,
            // and this final-URL check fails closed if one slips past.
            // Direct media reads (embedded chapters) do not start at
            // web.archive.org and are unaffected.
            if request.url?.host == "web.archive.org",
               let finalHost = response.url?.host, !isArchiveHost(finalHost) { return nil }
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

    static func fetchCDX(feedURL: String, maxSnapshots: Int, alreadyScanned: Set<String> = []) async -> (snapshots: [WaybackSnapshot], truncated: Bool, totalFound: Int)? {
        guard let request = cdxRequest(feedURL: feedURL, maxSnapshots: maxSnapshots) else { return nil }
        guard let data = await dataPrefix(request: request, maxBytes: 4 * 1024 * 1024, session: archiveSession) else { return nil }
        return parseCDX(data: data, maxSnapshots: maxSnapshots, alreadyScanned: alreadyScanned)
    }

    /// Stable identity of one snapshot for the scanned-memory store.
    static func snapshotKey(timestamp: String, originalURL: String) -> String {
        "\(timestamp)|\(originalURL)"
    }

    static func snapshotKey(_ snapshot: WaybackSnapshot) -> String {
        snapshotKey(timestamp: snapshot.timestamp, originalURL: snapshot.originalURL)
    }

    /// Per-URL share of the remaining run budget (finding 3): the
    /// first lineage URL gets only its share, never the whole budget,
    /// so later lineage URLs still get slots in the same run. At
    /// least one slot per URL while budget remains, capped by the
    /// remaining budget itself (the caller applies `min`).
    static func budgetShare(remainingBudget: Int, remainingURLs: Int) -> Int {
        guard remainingBudget > 0, remainingURLs > 0 else { return 0 }
        return max(1, remainingBudget / remainingURLs)
    }

    /// How many explicit chapter documents a merge may fetch now
    /// (finding 4): none for recovered merges (deferred to playback),
    /// at most `maxChapterFetchesPerMerge` otherwise, run sequentially
    /// by the caller so concurrency stays at one.
    static func chapterFetchesToRun(recovered: Bool, requested: Int) -> Int {
        guard !recovered, requested > 0 else { return 0 }
        return min(requested, maxChapterFetchesPerMerge)
    }

    /// Canonical media keys used by more than one distinct article id
    /// in one batch. A shared enclosure does not identify an episode,
    /// so tombstone-by-media suppression skips these (finding 5),
    /// mirroring the ambiguous-link rule for page URLs.
    static func ambiguousMediaKeys(_ pairs: [(id: String, mediaURL: String?)]) -> Set<String> {
        var idsByMedia: [String: Set<String>] = [:]
        for pair in pairs {
            guard let media = pair.mediaURL?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !media.isEmpty else { continue }
            idsByMedia[canonicalURL(media, media: true), default: []].insert(pair.id)
        }
        return Set(idsByMedia.filter { $0.value.count > 1 }.keys)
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
    /// reports the cap bit and `totalFound` counts every valid row
    /// seen in the payload (finding 3: no longer capped at the run
    /// budget, because the CDX request asks for up to
    /// `maxCDXRowsPerURL` rows). Snapshots whose key is in
    /// `alreadyScanned` are excluded from selection so repeat runs
    /// advance through history instead of rescanning the same first
    /// snapshots; they still count in `totalFound`.
    static func parseCDX(data: Data, maxSnapshots: Int, alreadyScanned: Set<String> = []) -> (snapshots: [WaybackSnapshot], truncated: Bool, totalFound: Int) {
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
        let unscanned = alreadyScanned.isEmpty ? rows : rows.filter { !alreadyScanned.contains(snapshotKey($0)) }
        return (selectSnapshots(unscanned, budget: cap), unscanned.count > cap, rows.count)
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
    /// Snapshot keys (`timestamp|originalURL`) already loaded by an
    /// earlier run (finding 3). Optional so statuses saved before this
    /// field existed still decode (missing key reads as never scanned).
    var scannedSnapshotKeys: [String]?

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

    /// Snapshot keys already loaded for this feed (finding 3).
    static func scannedSnapshotKeys(feedID: String, defaults: UserDefaults = .standard) -> Set<String> {
        Set(load(feedID: feedID, defaults: defaults).scannedSnapshotKeys ?? [])
    }

    /// Remembers freshly loaded snapshots so the next run advances
    /// through history instead of rescanning the same first snapshots.
    /// Capped at `maxScannedSnapshotsStored`; oldest keys drop first.
    static func recordScannedSnapshots(_ keys: [String], feedID: String, defaults: UserDefaults = .standard) {
        guard !keys.isEmpty else { return }
        var status = load(feedID: feedID, defaults: defaults)
        var merged = status.scannedSnapshotKeys ?? []
        for key in keys where !merged.contains(key) { merged.append(key) }
        if merged.count > PodcastArchive.maxScannedSnapshotsStored {
            merged = Array(merged.suffix(PodcastArchive.maxScannedSnapshotsStored))
        }
        status.scannedSnapshotKeys = merged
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
