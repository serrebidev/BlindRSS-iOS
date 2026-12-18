// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import UserNotifications

/// One newly inserted article as the notification layer sees it (#20).
/// LibraryStore.merge builds these for every article it inserts; the
/// policy below then decides which may raise an individual notification,
/// so muting, Filter Rule suppression, tombstones, and read state are
/// all applied in one tested place.
struct ArticleNotificationCandidate: Equatable, Sendable {
    var articleID: String
    var title: String
    var feedTitle: String
    /// Unread after the Filter Rule pipeline ran (a mark-read rule makes
    /// the article read on arrival, and it must not notify).
    var isUnread: Bool
    /// The feed's "Notifications for This Feed" switch (muted feeds are
    /// excluded before this point ever matters).
    var feedNotificationsEnabled: Bool
    /// A Filter Rule deleted the article or said to skip its notification.
    var suppressedByRule: Bool
    /// A permanent-delete tombstone suppressed the article. Merge never
    /// inserts such an article, so this is false for real candidates;
    /// the policy still honours it so suppression cannot be bypassed.
    var suppressedByTombstone: Bool
}

enum ArticleNotificationPolicy {
    /// UserDefaults keys shared by Settings, LibraryStore, and the
    /// notifier. `notificationsEnabled` is the pre-#20 master switch for
    /// the count notification, kept for compatibility.
    static let individualKey = "individualArticleNotifications"
    static let capKey = "articleNotificationCap"
    static let summaryKey = "articleNotificationSummary"
    /// Notify-once (desktop Python PR #160 parity): the opt-in
    /// `notify_new_articles_once` setting (default off) and the
    /// persisted history of notified fingerprints, newest last.
    static let onceKey = "notifyNewArticlesOnce"
    static let onceHistoryKey = "notifyNewArticlesOnceHistory"
    static let onceHistoryLimit = 2000

    static func eligible(_ candidate: ArticleNotificationCandidate) -> Bool {
        !candidate.articleID.isEmpty
            && candidate.isUnread
            && candidate.feedNotificationsEnabled
            && !candidate.suppressedByRule
            && !candidate.suppressedByTombstone
    }

    static func filterEligible(_ candidates: [ArticleNotificationCandidate]) -> [ArticleNotificationCandidate] {
        candidates.filter(eligible)
    }

    /// The count-notification basis, matching merge's notifiable
    /// count: feed not muted, no rule said skip, not tombstoned.
    /// Read state is not excluded, as in merge.
    static func countsTowardNotification(_ candidate: ArticleNotificationCandidate) -> Bool {
        !candidate.articleID.isEmpty
            && candidate.feedNotificationsEnabled
            && !candidate.suppressedByRule
            && !candidate.suppressedByTombstone
    }

    /// The notify-once fingerprint for one article: the first 16 hex
    /// characters of sha256("title:" + normalized title), where the
    /// title is whitespace-collapsed and lowercased exactly as the
    /// duplicate-title collapse normalizes it. An untitled article
    /// falls back to sha256("id:" + trimmed id). An article with
    /// neither a usable title nor an id has no fingerprint and is
    /// never silenced.
    static func fingerprint(title: String, id: String) -> String? {
        let normalized = ArticleTitleCollapse.titleKey(title)
        if !normalized.isEmpty { return digest("title:" + normalized) }
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedID.isEmpty { return digest("id:" + trimmedID) }
        return nil
    }

    static func fingerprint(for candidate: ArticleNotificationCandidate) -> String? {
        fingerprint(title: candidate.title, id: candidate.articleID)
    }

    private static func digest(_ value: String) -> String {
        String(SHA256.hash(data: Data(value.utf8))
            .map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    struct DedupDecision: Equatable, Sendable {
        var kept: [ArticleNotificationCandidate]
        var silencedCount: Int
    }

    /// One refresh batch, deduplicated for notification. With
    /// notify-once on, a candidate is silenced when its fingerprint
    /// is in the persisted history or an earlier candidate in this
    /// batch carried it, so the same story from several feeds, or
    /// re-reported as new, notifies once. With it off, the
    /// pre-feature behaviour: deduplication is by article id within
    /// this batch only, nothing is persisted, and titles are
    /// ignored. Kept candidates stay in batch order.
    static func deduplicated(_ candidates: [ArticleNotificationCandidate],
                             notifyOnce: Bool,
                             history: [String]) -> DedupDecision {
        var kept: [ArticleNotificationCandidate] = []
        var silenced = 0
        if notifyOnce {
            var seen = Set(sanitizedHistory(history))
            for candidate in candidates {
                guard let fingerprint = fingerprint(for: candidate) else {
                    kept.append(candidate)
                    continue
                }
                if seen.contains(fingerprint) {
                    silenced += 1
                } else {
                    seen.insert(fingerprint)
                    kept.append(candidate)
                }
            }
        } else {
            var seenIDs = Set<String>()
            for candidate in candidates {
                let id = candidate.articleID
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if id.isEmpty {
                    kept.append(candidate)
                } else if seenIDs.contains(id) {
                    silenced += 1
                } else {
                    seenIDs.insert(id)
                    kept.append(candidate)
                }
            }
        }
        return DedupDecision(kept: kept, silencedCount: silenced)
    }

    /// A history with anything that is not a fingerprint dropped and
    /// duplicates removed, keeping each fingerprint at its newest
    /// position. Corrupt stored history is tolerated, never fatal.
    static func sanitizedHistory(_ history: [String]) -> [String] {
        var seen = Set<String>()
        var newestFirst: [String] = []
        for entry in history.reversed() {
            let normalized = entry.lowercased()
            guard isFingerprint(normalized), !seen.contains(normalized) else { continue }
            seen.insert(normalized)
            newestFirst.append(normalized)
        }
        return newestFirst.reversed()
    }

    private static func isFingerprint(_ value: String) -> Bool {
        value.count == 16 && value.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    static func loadHistory(defaults: UserDefaults = .standard) -> [String] {
        let raw = defaults.array(forKey: onceHistoryKey) ?? []
        return sanitizedHistory(raw.compactMap { $0 as? String })
    }

    /// The history after one notified batch: new fingerprints
    /// appended sorted, deduplicated against what is already there,
    /// capped at the limit with the oldest pruned first.
    static func updatedHistory(_ history: [String], adding fingerprints: [String]) -> [String] {
        let existing = sanitizedHistory(history)
        let new = Set(sanitizedHistory(fingerprints))
            .subtracting(existing).sorted()
        let combined = existing + new
        return combined.count > onceHistoryLimit
            ? Array(combined.suffix(onceHistoryLimit)) : combined
    }

    static func recordHistory(fingerprints: [String], defaults: UserDefaults = .standard) {
        guard !fingerprints.isEmpty else { return }
        defaults.set(updatedHistory(loadHistory(defaults: defaults), adding: fingerprints),
                     forKey: onceHistoryKey)
    }

    /// The burst-cap decision for one refresh (desktop
    /// windows_notifications_max_per_refresh, where 0 means unlimited,
    /// and windows_notifications_show_summary_when_capped).
    struct CapDecision: Equatable, Sendable {
        var toNotify: [ArticleNotificationCandidate]
        var overflowCount: Int
        var showSummary: Bool
    }

    static func decide(eligible: [ArticleNotificationCandidate], cap: Int,
                       showSummary: Bool) -> CapDecision {
        let limit = max(0, cap)
        guard limit > 0, eligible.count > limit else {
            return CapDecision(toNotify: eligible, overflowCount: 0, showSummary: false)
        }
        let overflow = eligible.count - limit
        return CapDecision(toNotify: Array(eligible.prefix(limit)),
                           overflowCount: overflow,
                           showSummary: showSummary && overflow > 0)
    }

    static func summaryBody(overflowCount: Int) -> String {
        let noun = overflowCount == 1 ? "article notification was" : "article notifications were"
        return "\(overflowCount) more new \(noun) suppressed by your notification cap."
    }

    /// The notification for one article: its title, with the feed name as
    /// the body, and the article id in userInfo so a tap can open it.
    static func content(for candidate: ArticleNotificationCandidate) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = candidate.title.isEmpty ? "New article" : candidate.title
        content.body = candidate.feedTitle.isEmpty ? "New article" : candidate.feedTitle
        content.sound = .default
        content.threadIdentifier = candidate.feedTitle
        content.categoryIdentifier = "blindrss.article"
        content.userInfo = [
            "articleID": candidate.articleID,
            "blindrss.kind": "article",
        ]
        return content
    }

    static func summaryContent(overflowCount: Int) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "BlindRSS"
        content.body = summaryBody(overflowCount: overflowCount)
        content.sound = .default
        content.categoryIdentifier = "blindrss.summary"
        content.userInfo = ["blindrss.kind": "summary"]
        return content
    }
}

/// The pending-article stash for a tapped notification (#20). The
/// notification delegate stores the article id (also handed straight to
/// AppNavigator when the app is already running); ContentView consumes
/// the stash on appear, so a cold launch from a notification still
/// navigates once the library is ready. Pure over UserDefaults, so the
/// routing logic is tested with a throwaway defaults suite.
enum PendingArticleRouter {
    static let pendingKey = "pendingNotificationArticleID"

    static func stash(articleID: String, defaults: UserDefaults = .standard) {
        let trimmed = articleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        defaults.set(trimmed, forKey: pendingKey)
    }

    static func peek(defaults: UserDefaults = .standard) -> String? {
        let value = defaults.string(forKey: pendingKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty == false) ? value : nil
    }

    /// Returns the stashed id and clears it, so it opens exactly once.
    @discardableResult
    static func consume(defaults: UserDefaults = .standard) -> String? {
        let value = peek(defaults: defaults)
        if value != nil { defaults.removeObject(forKey: pendingKey) }
        return value
    }

    /// The id to navigate to: the pending one, only while that article
    /// still exists in the library.
    static func resolve(pendingID: String?, availableIDs: Set<String>) -> String? {
        guard let pendingID, availableIDs.contains(pendingID) else { return nil }
        return pendingID
    }
}

/// Posts the notifications for one refresh. LibraryStore calls this
/// once per refresh with every candidate merge collected and the
/// count the pre-#20 count notification would have shown
/// (`fallbackCount`, 0 for a single-feed refresh, which never posts
/// a count). Individual articles post when opted in; otherwise, or
/// when no individual article survives, the count posts when its
/// switch is on. Notify-once applies to both surfaces: silenced
/// titles raise no individual notification and do not add to the
/// count, and fingerprints are recorded only for articles a posted
/// notification actually covered.
@MainActor
enum ArticleNotifier {
    nonisolated static func individualEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: ArticleNotificationPolicy.individualKey)
    }

    nonisolated static func notifyOnceEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: ArticleNotificationPolicy.onceKey)
    }

    static func postNotifications(
        candidates: [ArticleNotificationCandidate],
        fallbackCount: Int,
        defaults: UserDefaults = .standard
    ) async {
        let notifyOnce = notifyOnceEnabled(defaults: defaults)
        let history = notifyOnce
            ? ArticleNotificationPolicy.loadHistory(defaults: defaults) : []
        let center = UNUserNotificationCenter.current()
        if individualEnabled(defaults: defaults) {
            let eligible = ArticleNotificationPolicy.filterEligible(candidates)
            let dedup = ArticleNotificationPolicy.deduplicated(
                eligible, notifyOnce: notifyOnce, history: history)
            if !dedup.kept.isEmpty {
                let cap = defaults.integer(forKey: ArticleNotificationPolicy.capKey)
                // Default the summary switch on when it was never set,
                // matching the desktop default.
                let showSummary = defaults.object(
                    forKey: ArticleNotificationPolicy.summaryKey) as? Bool ?? true
                let decision = ArticleNotificationPolicy.decide(
                    eligible: dedup.kept, cap: cap, showSummary: showSummary)
                var notifiedFingerprints: [String] = []
                for candidate in decision.toNotify {
                    let request = UNNotificationRequest(
                        identifier: "article-\(candidate.articleID)",
                        content: ArticleNotificationPolicy.content(for: candidate),
                        trigger: nil)
                    do {
                        try await center.add(request)
                        if notifyOnce,
                           let fingerprint = ArticleNotificationPolicy.fingerprint(for: candidate) {
                            notifiedFingerprints.append(fingerprint)
                        }
                    } catch {
                        // Not delivered, so not recorded as notified.
                    }
                }
                if decision.showSummary {
                    let request = UNNotificationRequest(
                        identifier: "article-summary-\(UUID().uuidString)",
                        content: ArticleNotificationPolicy.summaryContent(
                            overflowCount: decision.overflowCount),
                        trigger: nil)
                    try? await center.add(request)
                }
                if notifyOnce {
                    ArticleNotificationPolicy.recordHistory(
                        fingerprints: notifiedFingerprints, defaults: defaults)
                }
                return
            }
        }
        guard fallbackCount > 0,
              defaults.bool(forKey: "notificationsEnabled") else { return }
        var count = fallbackCount
        var countedFingerprints: [String] = []
        if notifyOnce {
            let basis = candidates.filter(ArticleNotificationPolicy.countsTowardNotification)
            let dedup = ArticleNotificationPolicy.deduplicated(
                basis, notifyOnce: true, history: history)
            count -= dedup.silencedCount
            countedFingerprints = dedup.kept.compactMap {
                ArticleNotificationPolicy.fingerprint(for: $0)
            }
        }
        guard count > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "BlindRSS"
        content.body = "\(count) new articles."
        content.sound = .default
        do {
            try await center.add(UNNotificationRequest(
                identifier: UUID().uuidString, content: content, trigger: nil))
            if notifyOnce {
                ArticleNotificationPolicy.recordHistory(
                    fingerprints: countedFingerprints, defaults: defaults)
            }
        } catch {
            // Not delivered, so nothing is recorded as notified.
        }
    }
}
