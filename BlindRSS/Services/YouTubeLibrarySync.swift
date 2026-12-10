// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation
import SwiftData

/// Opt-in YouTube subscription sync and the persisted
/// recommendations feed (#4), ported from the desktop's
/// core/youtube_account.py and providers/youtube_account.py:
///
/// - Signed-in subscriptions sync into one chosen category (a
///   nested "A / B" path works) as ordinary channel RSS feeds, the
///   same `feeds/videos.xml?channel_id=` identity the library
///   already uses. A channel the user deleted in BlindRSS is
///   remembered as known and never added back; unsubscribing on
///   YouTube removes nothing here.
/// - Recommendations persist as one special feed holding normal
///   Article rows, so read, favorite, and delete state (including
///   tombstones) behave exactly as elsewhere. A failed browse
///   changes nothing: error is never read as "account empty".
/// - Sign-out removes the recommendations feed and the sync
///   settings; channel feeds synced earlier stay as ordinary
///   feeds, because deleting saved feeds on sign-out would
///   destroy library data the user may want to keep.
enum YouTubeSyncSettings {
    static let enabledKey = "youtubeSync.enabled"
    static let categoryKey = "youtubeSync.category"
    static let lastSyncAtKey = "youtubeSync.lastSyncAt"
    static let lastAttemptAtKey = "youtubeSync.lastAttemptAt"
    static let lastStatusKey = "youtubeSync.lastStatus"
    static let knownChannelsKey = "youtubeSync.knownChannels"
    static let rememberedReadKey = "youtubeSync.rememberedReadRecommendations"

    /// Read recommendation video ids remembered after their rows
    /// were pruned at the retention cap (audit 3300 finding 3),
    /// oldest first; the store never grows past the cap.
    static let maxRememberedReadIDs = 500

    /// Desktop SYNC_INTERVAL_SECONDS (15 minutes), checked from the
    /// existing periodic refresh paths; never sooner than this.
    static let intervalSeconds: TimeInterval = 15 * 60
    static let defaultCategory = "YouTube"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// The category new channel feeds land in, stored as its
    /// canonical full path so a nested choice ("Video / YouTube")
    /// files exactly there.
    static var category: String {
        get {
            let stored = UserDefaults.standard.string(forKey: categoryKey) ?? ""
            return stored.isEmpty ? defaultCategory : CategoryPath.normalized(stored)
        }
        set { UserDefaults.standard.set(CategoryPath.normalized(newValue), forKey: categoryKey) }
    }

    static var lastSyncAt: Date? {
        let seconds = UserDefaults.standard.double(forKey: lastSyncAtKey)
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    static var lastStatus: String {
        get { UserDefaults.standard.string(forKey: lastStatusKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: lastStatusKey) }
    }

    /// Every channel id ever seen from the account, so a feed the
    /// user deleted locally is not re-added by the next sync
    /// (desktop youtube_account_known_channels).
    static var knownChannelIDs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: knownChannelsKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: knownChannelsKey) }
    }

    /// When the last sync attempt failed (audit 3300 finding 2).
    static var lastAttemptAt: Date? {
        let seconds = UserDefaults.standard.double(forKey: lastAttemptAtKey)
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    static func recordSuccess(_ message: String, at date: Date = Date()) {
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: lastSyncAtKey)
        UserDefaults.standard.removeObject(forKey: lastAttemptAtKey)
        lastStatus = message
    }

    /// A failed attempt backs off to the same interval as a
    /// success (finding 2): without this stamp a revoked token or
    /// a changed response shape re-ran the full channel walk on
    /// every periodic refresh.
    static func recordFailure(_ message: String, at date: Date = Date()) {
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: lastAttemptAtKey)
        lastStatus = message
    }

    static func recordStatus(_ message: String) {
        lastStatus = message
    }

    /// Remembered read recommendation ids, oldest first, capped
    /// at `maxRememberedReadIDs` newest entries.
    static var rememberedReadRecommendationIDs: [String] {
        get { UserDefaults.standard.stringArray(forKey: rememberedReadKey) ?? [] }
        set {
            var ids: [String] = []
            for id in newValue where !id.isEmpty && !ids.contains(id) { ids.append(id) }
            if ids.count > maxRememberedReadIDs { ids = Array(ids.suffix(maxRememberedReadIDs)) }
            UserDefaults.standard.set(ids, forKey: rememberedReadKey)
        }
    }

    static func rememberReadRecommendationIDs(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        var remembered = rememberedReadRecommendationIDs.filter { !ids.contains($0) }
        remembered.append(contentsOf: ids)
        rememberedReadRecommendationIDs = remembered
    }

    /// Whether a periodic sync is due: enabled, and either never
    /// attempted or the interval has elapsed since the last
    /// attempt — success or failure, whichever is newer (finding 2).
    static func isDue(now: Date = Date()) -> Bool {
        guard isEnabled else { return false }
        let bases = [lastSyncAt, lastAttemptAt].compactMap { $0 }
        guard let last = bases.max() else { return true }
        return now.timeIntervalSince(last) >= intervalSeconds
    }

    /// Sign-out cleanup for the settings side (#4): the opt-in,
    /// its category, the known-channel memory, and the last-sync
    /// record are account-specific and go. No token or secret is
    /// stored here; the refresh token lives in the Keychain.
    static func clearAccountData() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: enabledKey)
        defaults.removeObject(forKey: categoryKey)
        defaults.removeObject(forKey: lastSyncAtKey)
        defaults.removeObject(forKey: lastAttemptAtKey)
        defaults.removeObject(forKey: lastStatusKey)
        defaults.removeObject(forKey: knownChannelsKey)
        defaults.removeObject(forKey: rememberedReadKey)
    }
}

@MainActor
enum YouTubeLibrarySync {
    /// Desktop RECOMMENDATIONS_FEED_ID. The three feed identity
    /// constants are nonisolated (like the pure helpers below) so
    /// synchronous tests and feed routing can read them without
    /// hopping to the main actor; they never change.
    nonisolated static let recommendationsFeedID = "youtube-account:recommendations"
    nonisolated static let recommendationsFeedURL = "https://www.youtube.com/"
    nonisolated static let recommendationsTitle = "YouTube Recommendations"

    /// Channels added per sync at most, so enabling sync on an
    /// account with hundreds of subscriptions cannot burst.
    static let maxNewChannelsPerSync = 100

    /// Read recommendation rows kept after they leave the current
    /// page (audit 3300 finding 3): newest first up to this cap;
    /// pruned read ids beyond it are remembered (bounded) in
    /// settings, so a returning video is still read.
    nonisolated static let maxRetainedReadRecommendations = 500

    private static var syncRunning = false

    /// Bumped on sign-out cleanup (finding 5): a sync in flight
    /// captures the generation at start and re-checks it after
    /// every await, so it can never recreate the recommendations
    /// feed or settings after cleanup deleted them.
    private static var syncGeneration = 0

    /// True only for the exact YouTube hosts (audit 3300 finding
    /// 4): look-alikes such as `youtube.com.evil.example` or
    /// `notyoutube.com` never pass, unlike a substring test.
    nonisolated static func isExactYouTubeHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "youtube.com" || host == "www.youtube.com"
    }

    struct Outcome: Equatable {
        var addedChannels: Int
        var recommendationsAdded: Int
        var message: String
        var succeeded: Bool
    }

    // MARK: Channel identity (existing feed URL format, reused)

    /// The identity a synced channel feed carries everywhere in
    /// the library (SocialResolver, OPMLService): the native RSS
    /// URL keyed by the stable channel id.
    nonisolated static func channelFeedURL(channelID: String) -> String {
        "https://www.youtube.com/feeds/videos.xml?channel_id=\(channelID)"
    }

    /// The channel id of a native `feeds/videos.xml?channel_id=`
    /// URL, or nil for any other feed (desktop
    /// youtube_channel_id_from_feed_url).
    nonisolated static func channelID(fromFeedURL raw: String) -> String? {
        guard let url = URL(string: raw),
              isExactYouTubeHost(url.host),
              url.path.lowercased() == "/feeds/videos.xml",
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "channel_id" })?.value,
              YouTubeTVAuth.isValidChannelID(id)
        else { return nil }
        return id
    }

    /// Channels a sync should add: subscribed, never seen before
    /// (known), and not already a feed — first occurrence wins so
    /// a duplicated channel in one response still adds once
    /// (desktop plan_sync).
    nonisolated static func planNewChannels(subscribed: [YouTubeTVAuth.ChannelRef],
                                known: Set<String>, existing: Set<String>) -> [YouTubeTVAuth.ChannelRef] {
        let skip = known.union(existing)
        var planned: [YouTubeTVAuth.ChannelRef] = []
        var seen = Set<String>()
        for channel in subscribed
        where !skip.contains(channel.channelID) && seen.insert(channel.channelID).inserted {
            planned.append(channel)
        }
        return planned
    }

    static func existingChannelIDs(in context: ModelContext) -> Set<String> {
        let feeds = (try? context.fetch(FetchDescriptor<Feed>())) ?? []
        return Set(feeds.compactMap { channelID(fromFeedURL: $0.url) })
    }

    // MARK: Recommendations feed

    static func isRecommendationsFeed(_ feed: Feed) -> Bool {
        feed.id == recommendationsFeedID
    }

    /// The persisted recommendations feed, created on first use in
    /// the sync category. Its URL is never fetched as RSS:
    /// LibraryStore routes its refresh here instead.
    static func ensureRecommendationsFeed(in context: ModelContext) -> Feed {
        let feedID = recommendationsFeedID
        if let existing = (try? context.fetch(FetchDescriptor<Feed>(
            predicate: #Predicate { $0.id == feedID })))?.first {
            return existing
        }
        let feed = Feed(id: recommendationsFeedID, url: recommendationsFeedURL,
                        title: recommendationsTitle, category: YouTubeSyncSettings.category)
        context.insert(feed)
        try? context.save()
        return feed
    }

    /// Upserts one successful recommendations page into the feed.
    /// Existing rows keep their read and favorite state and the
    /// date they were first recommended (desktop
    /// save_recommendations) — only title and author refresh.
    /// Rows no longer recommended are pruned unless favorited, so
    /// the feed stays a current snapshot without losing favorites;
    /// a user-deleted row is tombstoned and never re-added.
    /// Read state persists across snapshots (audit 3300 finding
    /// 3): read rows that leave the page are retained up to
    /// `maxRetainedRead`, and read ids pruned beyond that cap are
    /// remembered (bounded in settings) so a video recommended
    /// again later returns read instead of unread.
    /// Callers save; a failed browse never reaches here.
    @discardableResult
    static func mergeRecommendations(videos: [YouTubeService.VideoResult], into feed: Feed,
                                     in context: ModelContext, now: Date = Date(),
                                     maxRetainedRead: Int = maxRetainedReadRecommendations) -> (added: Int, pruned: Int) {
        let tombstones = DeletionTombstones.index(feedID: feed.id, in: context)
        var byVideoID: [String: Article] = [:]
        for article in feed.articles {
            if let videoID = videoID(fromArticleID: article.id, feedID: feed.id) {
                byVideoID[videoID] = article
            }
        }
        let rememberedRead = Set(YouTubeSyncSettings.rememberedReadRecommendationIDs)
        var added = 0
        var currentIDs = Set<String>()
        for (position, video) in videos.enumerated() {
            currentIDs.insert(video.videoID)
            let articleID = "\(feed.id):yt:video:\(video.videoID)"
            if tombstones.suppressesID(articleID: articleID, alternateID: "yt:video:\(video.videoID)") { continue }
            if let existing = byVideoID[video.videoID] {
                if existing.title != video.title { existing.title = video.title }
                if !video.channel.isEmpty, existing.author != video.channel { existing.author = video.channel }
                continue
            }
            let article = Article(
                id: articleID, title: video.title, url: video.watchURL, content: "",
                summary: nil, date: now.addingTimeInterval(-Double(position)),
                dateRaw: video.publishedText, author: video.channel,
                isRead: rememberedRead.contains(video.videoID),
                mediaURL: video.watchURL, mediaType: "video/youtube", feed: feed)
            feed.articles.append(article)
            context.insert(article)
            byVideoID[video.videoID] = article
            added += 1
        }
        var pruned = 0
        var prunedReadIDs: [String] = []
        // Read rows that left the page are retained newest-first
        // up to the cap; only the excess is pruned (and remembered
        // below). Unread rows prune as before; favorites never do.
        let staleRead = feed.articles
            .filter { article in
                guard let videoID = videoID(fromArticleID: article.id, feedID: feed.id) else { return false }
                return !currentIDs.contains(videoID) && !article.isFavorite && article.isRead
            }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        let retainedReadIDs = Set(staleRead.prefix(max(0, maxRetainedRead)).compactMap {
            videoID(fromArticleID: $0.id, feedID: feed.id)
        })
        for article in Array(feed.articles) {
            guard let videoID = videoID(fromArticleID: article.id, feedID: feed.id),
                  !currentIDs.contains(videoID), !article.isFavorite else { continue }
            if article.isRead, retainedReadIDs.contains(videoID) { continue }
            feed.articles.removeAll { $0.id == article.id }
            context.delete(article)
            pruned += 1
            if article.isRead { prunedReadIDs.append(videoID) }
        }
        if !prunedReadIDs.isEmpty {
            YouTubeSyncSettings.rememberReadRecommendationIDs(prunedReadIDs)
        }
        return (added, pruned)
    }

    /// The video id a recommendations (or channel-feed) article
    /// carries: its `yt:video:` guid suffix, or the watch link.
    nonisolated static func videoID(fromArticleID articleID: String, feedID: String) -> String? {
        let prefix = "\(feedID):yt:video:"
        if articleID.hasPrefix(prefix) {
            let id = String(articleID.dropFirst(prefix.count))
            return id.isEmpty ? nil : id
        }
        if articleID.hasPrefix("yt:video:") {
            let id = String(articleID.dropFirst("yt:video:".count))
            return id.isEmpty ? nil : id
        }
        return nil
    }

    /// Refreshes the recommendations feed from the account.
    /// Failure — including a successful but empty page — changes
    /// nothing and is reported, never acted on as deletion.
    @discardableResult
    static func refreshRecommendations(feed: Feed, in context: ModelContext, quiet: Bool = false,
                                       account: YouTubeAccount = .shared) async -> Result<Int, YouTubeAccountError> {
        let result = await account.recommendationsResult()
        // Signed out while the browse was in flight (audit 3300
        // finding 5): write nothing, record nothing — sign-out
        // cleanup already removed the account data.
        guard account.isSignedIn else { return .failure(.notSignedIn) }
        switch result {
        case .failure(let error):
            YouTubeSyncSettings.recordStatus("Recommendations: \(error.message)")
            if !quiet { Announcer.announce(error.message) }
            return .failure(error)
        case .success(let videos) where videos.isEmpty:
            YouTubeSyncSettings.recordStatus("Recommendations: \(YouTubeAccountError.noRecommendations.message)")
            if !quiet { Announcer.announce(YouTubeAccountError.noRecommendations.message) }
            return .failure(.noRecommendations)
        case .success(let videos):
            feed.category = YouTubeSyncSettings.category
            let merged = mergeRecommendations(videos: videos, into: feed, in: context)
            feed.lastError = nil
            feed.lastSuccessAt = Date()
            try? context.save()
            if !quiet {
                Announcer.announce("YouTube Recommendations updated. \(merged.added) new videos.")
            }
            return .success(merged.added)
        }
    }

    // MARK: Subscription sync

    /// The spoken/stored summary for one sync run (audit 3300
    /// finding 5): hitting the per-sync cap is reported honestly
    /// as incomplete with a remainder to pick up next time, never
    /// as a full success that hides the rest.
    nonisolated static func syncOutcomeMessage(added: Int, failed: Int, remaining: Int,
                                               recommendationsAdded: Int, recommendationsMessage: String,
                                               category: String) -> (message: String, succeeded: Bool) {
        let succeeded = failed == 0 && remaining == 0 && recommendationsMessage.isEmpty
        let lead = succeeded ? "YouTube sync complete." : "YouTube sync incomplete."
        var message = "\(lead) \(added) new channel feeds added to \(CategoryPath.spoken(category)). "
            + "\(recommendationsAdded) new recommendations.\(recommendationsMessage)"
        if failed > 0 {
            message += " \(failed) channels could not be added and will be retried."
        }
        if remaining > 0 {
            message += " \(remaining) more channels remain and will be added on the next YouTube sync."
        }
        return (message, succeeded)
    }

    /// One full sync: subscriptions into the chosen category, then
    /// recommendations. A failed channel browse aborts before
    /// anything changes — the library is exactly as it was. New
    /// channel feeds are ordinary feeds from then on: they refresh
    /// by RSS, survive sign-out, and a channel deleted here is
    /// remembered as known so sync never adds it back.
    @discardableResult
    static func syncNow(in context: ModelContext, quiet: Bool = false,
                        account: YouTubeAccount = .shared) async -> Outcome {
        guard !syncRunning else {
            return Outcome(addedChannels: 0, recommendationsAdded: 0,
                           message: "YouTube sync is already in progress.", succeeded: false)
        }
        guard account.isSignedIn else {
            let message = YouTubeAccountError.notSignedIn.message
            YouTubeSyncSettings.recordStatus(message)
            if !quiet { Announcer.announce(message) }
            return Outcome(addedChannels: 0, recommendationsAdded: 0, message: message, succeeded: false)
        }
        syncRunning = true
        defer { syncRunning = false }
        let generation = syncGeneration
        // Re-checked after every await (finding 5): signed out,
        // or cleanup ran, while this sync was in flight.
        func aborted() -> Bool {
            generation != syncGeneration || !account.isSignedIn
        }
        let stoppedMessage = "YouTube sync stopped because you signed out. Nothing more was changed."

        let subscribed: [YouTubeTVAuth.ChannelRef]
        switch await account.subscribedChannels() {
        case .failure(let error):
            if aborted() {
                return Outcome(addedChannels: 0, recommendationsAdded: 0, message: stoppedMessage, succeeded: false)
            }
            YouTubeSyncSettings.recordFailure(error.message)
            if !quiet { Announcer.announce(error.message) }
            return Outcome(addedChannels: 0, recommendationsAdded: 0, message: error.message, succeeded: false)
        case .success(let channels):
            subscribed = channels
        }
        if aborted() {
            return Outcome(addedChannels: 0, recommendationsAdded: 0, message: stoppedMessage, succeeded: false)
        }

        let store = LibraryStore()
        let category = YouTubeSyncSettings.category
        let plan = planNewChannels(subscribed: subscribed,
                                   known: YouTubeSyncSettings.knownChannelIDs,
                                   existing: existingChannelIDs(in: context))
        // Channels past the per-sync cap stay unknown to the next
        // run (finding 5): the outcome names the remainder.
        let attempted = Array(plan.prefix(maxNewChannelsPerSync))
        let remaining = plan.count - attempted.count
        var added = 0
        var failed = 0
        for channel in attempted {
            if aborted() {
                return Outcome(addedChannels: added, recommendationsAdded: 0,
                               message: stoppedMessage, succeeded: false)
            }
            do {
                // Quiet local-only add (finding 1): never routed
                // to a signed-in hosted provider, and never one
                // VoiceOver announcement per channel. This sync
                // speaks at most its one summary below (and the
                // periodic path stays quiet, as elsewhere).
                _ = try await store.addFeed(urlString: channelFeedURL(channelID: channel.channelID),
                                            category: category, quiet: true, localOnly: true, in: context)
                added += 1
            } catch {
                // One bad channel never blocks the rest, and it is
                // not marked known, so the next sync retries it.
                failed += 1
            }
        }
        if aborted() {
            return Outcome(addedChannels: added, recommendationsAdded: 0,
                           message: stoppedMessage, succeeded: false)
        }
        // Known grows by every subscribed channel that is a feed
        // now (added here or already present); a failed add stays
        // unknown and retries next sync.
        let existingAfter = existingChannelIDs(in: context)
        YouTubeSyncSettings.knownChannelIDs = YouTubeSyncSettings.knownChannelIDs
            .union(subscribed.map(\.channelID).filter { existingAfter.contains($0) })

        if aborted() {
            return Outcome(addedChannels: added, recommendationsAdded: 0,
                           message: stoppedMessage, succeeded: false)
        }
        let feed = ensureRecommendationsFeed(in: context)
        var recommendationsAdded = 0
        var recommendationsMessage = ""
        switch await refreshRecommendations(feed: feed, in: context, quiet: true, account: account) {
        case .success(let count):
            recommendationsAdded = count
        case .failure(let error):
            recommendationsMessage = " Recommendations: \(error.message)"
        }
        if aborted() {
            return Outcome(addedChannels: added, recommendationsAdded: recommendationsAdded,
                           message: stoppedMessage, succeeded: false)
        }

        let outcome = Self.syncOutcomeMessage(added: added, failed: failed, remaining: remaining,
                                              recommendationsAdded: recommendationsAdded,
                                              recommendationsMessage: recommendationsMessage,
                                              category: category)
        let succeeded = outcome.succeeded
        let message = outcome.message
        if succeeded {
            YouTubeSyncSettings.recordSuccess(message)
        } else {
            // Incomplete (cap remainder, failed adds, or a
            // recommendations failure): back off, and the
            // remainder is picked up by the next due run.
            YouTubeSyncSettings.recordFailure(message)
        }
        if !quiet { Announcer.announce(message) }
        return Outcome(addedChannels: added, recommendationsAdded: recommendationsAdded,
                       message: message, succeeded: succeeded)
    }

    /// The periodic half of the opt-in: called from the existing
    /// refresh paths (foreground loop and background refresh) and
    /// does nothing unless sync is enabled, signed in, and due.
    static func syncIfDue(in context: ModelContext, account: YouTubeAccount = .shared) async {
        guard YouTubeSyncSettings.isDue(), account.isSignedIn else { return }
        _ = await syncNow(in: context, quiet: true, account: account)
    }

    // MARK: Sign-out cleanup

    /// Removes account-specific persisted data (#4 acceptance):
    /// the recommendations feed with its articles and tombstones,
    /// and every sync setting. Channel feeds synced earlier are
    /// ordinary feeds now and are preserved on purpose — say so
    /// in the UI and here, because a sign-out that deleted saved
    /// feeds would lose library data.
    static func removeAccountData(in context: ModelContext) {
        // Invalidate any sync in flight first (finding 5), so its
        // post-await re-checks abort before recreating anything.
        syncGeneration += 1
        let feedID = recommendationsFeedID
        if let feed = (try? context.fetch(FetchDescriptor<Feed>(
            predicate: #Predicate { $0.id == feedID })))?.first {
            let tombstones = (try? context.fetch(FetchDescriptor<DeletedArticle>(
                predicate: #Predicate { $0.feedID == feedID }))) ?? []
            for tombstone in tombstones { context.delete(tombstone) }
            context.delete(feed)
            try? context.save()
        }
        YouTubeSyncSettings.clearAccountData()
    }
}
