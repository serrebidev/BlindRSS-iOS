// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation

/// The RSS log (Settings, Diagnostics, RSS Log): a persistent, bounded
/// record of what importing, refreshing, and full-text recovery
/// actually did, so a feed that silently never arrived or keeps
/// failing can be found and reported instead of guessed at. OPML
/// import used to swallow every per-feed failure and announce only
/// "import complete"; this is where those failures now live.
///
/// Privacy is structural, not a caller habit: every address and
/// message passes RSSLogPrivacy on the way in, so embedded
/// passwords, tokens, signed query parameters, cookies, and
/// authorization values never reach the file, the screen, or an
/// export. Nothing here is sent anywhere; sharing is the user's tap.
enum RSSLogCategory: String, Codable, CaseIterable, Sendable {
    case feedImport = "import"
    case refresh
    case fullText

    var title: String {
        switch self {
        case .feedImport: return "Import"
        case .refresh: return "Refresh"
        case .fullText: return "Full text"
        }
    }
}

struct RSSLogEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var date: Date
    var category: RSSLogCategory
    var failed: Bool
    /// Feed or account name when the caller knows one; empty for
    /// full-text recovery, which only has the article address.
    var feedTitle: String
    /// Already sanitized by RSSLogPrivacy; never the raw address.
    var url: String
    var message: String
    /// How many times this same refresh or full-text failure happened
    /// inside the coalescing window. Import entries are always 1:
    /// an import is an audit, each feed gets its own line.
    var repeats: Int

    /// One VoiceOver label carrying everything the row shows: time,
    /// category, outcome, feed, message, and the address last, where
    /// its length blocks nothing else.
    var spokenSummary: String {
        var parts = ["\(date.formatted(date: .abbreviated, time: .shortened)).",
                     "\(category.title) \(failed ? "failed" : "succeeded")."]
        if !feedTitle.isEmpty { parts.append("Feed: \(feedTitle).") }
        parts.append(message)
        if repeats > 1 { parts.append("Repeated \(repeats) times.") }
        if !url.isEmpty { parts.append("Address: \(url)") }
        return parts.joined(separator: " ")
    }

    func exportLine(formatter: DateFormatter) -> String {
        var fields = [formatter.string(from: date), category.title,
                      failed ? "Failed" : "Succeeded"]
        if !feedTitle.isEmpty { fields.append(feedTitle) }
        if !url.isEmpty { fields.append(url) }
        fields.append(message)
        if repeats > 1 { fields.append("Repeated \(repeats) times") }
        return fields.joined(separator: " | ")
    }
}

/// What a log line may keep of an address or an error message.
/// RecoveryPolicy strips a URL to scheme, host, and path before a
/// stranger sees it; the log stays on this device and exists to
/// identify a feed, so ordinary query parameters (a YouTube
/// channel_id, a WordPress author feed) stay, while userinfo, the
/// fragment, and every credential-shaped parameter go.
enum RSSLogPrivacy {
    /// Key fragments, matched after lowercasing and dropping dashes
    /// and underscores, so api_key, api-key, and apiKey all land.
    private static let sensitiveFragments = [
        "token", "secret", "password", "passwd", "signature", "session",
        "cookie", "credential", "apikey", "privatekey", "xamz", "xgoog",
    ]
    private static let sensitiveKeys: Set<String> = [
        "key", "sig", "code", "pwd", "pass", "auth", "authorization",
        "user", "username", "email", "hash", "expires", "policy",
        "keypairid", "googleaccessid", "awsaccesskeyid", "accesskeyid",
    ]

    static func isSensitiveKey(_ key: String) -> Bool {
        let normalized = key.lowercased().filter { $0 != "-" && $0 != "_" }
        return sensitiveKeys.contains(normalized)
            || sensitiveFragments.contains { normalized.contains($0) }
    }

    /// Scheme, host, port, path, and the harmless query parameters.
    /// An address too broken to parse (exactly the kind an import
    /// failure needs to show) falls back to text redaction rather
    /// than being dropped or kept raw.
    static func sanitizedURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard var parts = URLComponents(string: trimmed),
              let scheme = parts.scheme, !scheme.isEmpty,
              let host = parts.host, !host.isEmpty else {
            return sanitizedText(trimmed)
        }
        parts.user = nil
        parts.password = nil
        parts.fragment = nil
        if let items = parts.queryItems {
            let kept = items.filter { !isSensitiveKey($0.name) }
            parts.queryItems = kept.isEmpty ? nil : kept
        }
        return parts.url?.absoluteString ?? sanitizedText(trimmed)
    }

    /// Error text can embed the very address the URL rules just
    /// cleaned, or a header a server echoed back. Redact userinfo,
    /// credential-shaped parameters, bearer and basic credentials,
    /// and cookie values wherever they appear, and bound the length
    /// so one pathological server message cannot bloat the log.
    static func sanitizedText(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let redactions: [(String, String)] = [
            (#"://[^/@\s]+@"#, "://"),
            (#"([?&](?:[^=&#\s]*(?:token|secret|password|passwd|signature|session|cookie|credential|api[-_]?key|private[-_]?key|x-amz|x-goog)[^=&#\s]*|key|sig|code|pwd|pass|auth|authorization|user|username|email|hash|expires|policy|googleaccessid|awsaccesskeyid|accesskeyid)=)[^&#\s]*"#,
             "$1[removed]"),
            (#"\b(bearer|basic)\s+[A-Za-z0-9._~+/=-]+"#, "$1 [removed]"),
            (#"\b(cookie|set-cookie|authorization)\s*[:=]\s*\S+"#, "$1: [removed]"),
        ]
        for (pattern, replacement) in redactions {
            text = text.replacingOccurrences(of: pattern, with: replacement,
                                             options: [.regularExpression, .caseInsensitive])
        }
        if text.count > 500 { text = String(text.prefix(500)) + "…" }
        return text
    }
}

/// The log file: newest first, at most 500 entries and 30 days,
/// whichever cuts first. A failing feed on a five-minute refresh
/// would otherwise push an import audit out within a day, so the
/// same refresh or full-text failure inside 24 hours updates its
/// line's time and repeat count instead of adding hundreds of twins.
/// Import lines never coalesce. Lock-guarded because refresh merges
/// on the main actor while full-text recovery runs off it.
final class RSSLogStore: @unchecked Sendable {
    static let shared = RSSLogStore()
    static let maximumEntries = 500
    static let maximumAge: TimeInterval = 30 * 24 * 3600
    static let coalesceWindow: TimeInterval = 24 * 3600

    private let fileURL: URL
    private let lock = NSLock()
    private var cached: [RSSLogEntry]?

    init(fileURL: URL = RSSLogStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("BlindRSS/rss-log.json")
    }

    func entries(now: Date = Date()) -> [RSSLogEntry] {
        lock.lock()
        defer { lock.unlock() }
        let loaded = loadLocked()
        let pruned = Self.pruned(loaded, now: now)
        if pruned != loaded {
            cached = pruned
            saveLocked(pruned)
        }
        return pruned
    }

    @discardableResult
    func record(category: RSSLogCategory, failed: Bool, feedTitle: String = "",
                url: String = "", message: String, date: Date = Date()) -> RSSLogEntry {
        let title = RSSLogPrivacy.sanitizedText(feedTitle)
        let address = RSSLogPrivacy.sanitizedURL(url)
        let text = RSSLogPrivacy.sanitizedText(message)
        lock.lock()
        defer { lock.unlock() }
        var entries = loadLocked()
        var entry = RSSLogEntry(id: UUID(), date: date, category: category, failed: failed,
                                feedTitle: title, url: address, message: text, repeats: 1)
        if failed, category != .feedImport,
           let index = entries.firstIndex(where: {
               $0.category == category && $0.failed && $0.feedTitle == title
                   && $0.url == address && $0.message == text
                   && abs(date.timeIntervalSince($0.date)) <= Self.coalesceWindow
           }) {
            entry = entries.remove(at: index)
            entry.date = date
            entry.repeats += 1
        }
        entries.insert(entry, at: 0)
        entries = Self.pruned(entries, now: date)
        cached = entries
        saveLocked(entries)
        return entry
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        cached = []
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// The shareable text: a plain header saying what was removed,
    /// then one line per entry, newest first, local time.
    func exportText(_ entries: [RSSLogEntry]? = nil, now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let lines = (entries ?? self.entries(now: now)).map { $0.exportLine(formatter: formatter) }
        let header = """
        BlindRSS RSS Log
        Exported \(formatter.string(from: now)) local time. Newest first.
        Passwords, tokens, signed parameters, and cookies are removed before anything is logged.
        """
        return header + "\n\n" + (lines.isEmpty ? "No entries." : lines.joined(separator: "\n")) + "\n"
    }

    private static func pruned(_ entries: [RSSLogEntry], now: Date) -> [RSSLogEntry] {
        let cutoff = now.addingTimeInterval(-maximumAge)
        // Stable sort: entries recorded in the same instant keep the
        // order they were recorded in, newest insert first.
        return Array(entries.filter { $0.date >= cutoff }
            .sorted { $0.date > $1.date }
            .prefix(maximumEntries))
    }

    private func loadLocked() -> [RSSLogEntry] {
        if let cached { return cached }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let loaded = (try? Data(contentsOf: fileURL))
            .flatMap { try? decoder.decode([RSSLogEntry].self, from: $0) } ?? []
        cached = loaded
        return loaded
    }

    private func saveLocked(_ entries: [RSSLogEntry]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard let data = try? encoder.encode(entries) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: fileURL,
                        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// What one bulk import did, for the completion announcement. The
/// per-feed lines are in the log; this is only the count a blind
/// user hears without going to look.
struct FeedImportOutcome: Equatable, Sendable {
    var imported = 0
    var alreadySubscribed = 0
    var failed = 0

    func announcement(source: String) -> String {
        var parts = ["\(source) import complete. \(imported) imported"]
        if alreadySubscribed > 0 { parts.append("\(alreadySubscribed) already subscribed") }
        parts.append(failed == 0 ? "none failed" : "\(failed) failed")
        var text = parts.joined(separator: ", ") + "."
        if failed > 0 {
            text += " See Settings, Diagnostics, RSS Log for which feeds failed and why."
        }
        return text
    }
}
