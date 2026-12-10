// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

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

/// Posts the individual notifications for one refresh. LibraryStore
/// calls this once per refresh with every candidate merge collected;
/// callers fall back to the pre-#20 count notification when it returns
/// false (individual notifications off, or nothing eligible).
@MainActor
enum ArticleNotifier {
    static func individualEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: ArticleNotificationPolicy.individualKey)
    }

    @discardableResult
    static func postIndividualsIfEnabled(
        candidates: [ArticleNotificationCandidate],
        defaults: UserDefaults = .standard
    ) async -> Bool {
        guard individualEnabled(defaults: defaults) else { return false }
        let eligible = ArticleNotificationPolicy.filterEligible(candidates)
        guard !eligible.isEmpty else { return false }
        let cap = defaults.integer(forKey: ArticleNotificationPolicy.capKey)
        // Default the summary switch on when it was never set, matching
        // the desktop default.
        let showSummary = defaults.object(forKey: ArticleNotificationPolicy.summaryKey) as? Bool ?? true
        let decision = ArticleNotificationPolicy.decide(
            eligible: eligible, cap: cap, showSummary: showSummary)
        let center = UNUserNotificationCenter.current()
        for candidate in decision.toNotify {
            let request = UNNotificationRequest(
                identifier: "article-\(candidate.articleID)",
                content: ArticleNotificationPolicy.content(for: candidate),
                trigger: nil)
            try? await center.add(request)
        }
        if decision.showSummary {
            let request = UNNotificationRequest(
                identifier: "article-summary-\(UUID().uuidString)",
                content: ArticleNotificationPolicy.summaryContent(overflowCount: decision.overflowCount),
                trigger: nil)
            try? await center.add(request)
        }
        return true
    }
}
