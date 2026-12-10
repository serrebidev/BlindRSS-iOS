// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation
import SwiftData
import UserNotifications

/// Feed fetching and library mutations. The iOS counterpart of the desktop
/// Local provider (providers/local.py): add/remove feeds, refresh with
/// per-feed error tracking, mark read state, OPML, and deleted-article restore.
/// Hosted providers (Miniflux, Inoreader, The Old Reader, BazQux) are Phase 2.
@MainActor
final class LibraryStore {
    private let session: URLSession
    private static var isRefreshingAll = false
    /// When the last Refresh All started, manual or automatic; the
    /// automatic refresh interval counts from here.
    static var lastRefreshAll: Date?

    /// Desktop refresh_interval choices that suit a phone, in seconds.
    /// 0 is Never (manual refresh only).
    static let refreshIntervals: [(seconds: Double, label: String)] = [
        (0, "Never"), (300, "Every 5 minutes"), (600, "Every 10 minutes"), (1800, "Every 30 minutes"),
        (3600, "Every hour"), (7200, "Every 2 hours"), (86400, "Every day"),
    ]
    /// Desktop default refresh_interval is 300 seconds.
    nonisolated static let defaultRefreshInterval: Double = 300

    /// The hosted account lookup is injectable beside the session so
    /// subscription tests run against fake providers, never a real
    /// account or the device Keychain (#8).
    private let hostedConfig: () -> HostedConfig?

    init(session: URLSession = .shared,
         hostedConfig: @escaping () -> HostedConfig? = { HostedConfig.load() }) {
        self.session = session
        self.hostedConfig = hostedConfig
    }

    // MARK: Feeds

    func addFeed(urlString: String, category: String = Category.uncategorized,
                 in context: ModelContext) async throws -> Feed {
        var target = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        // Desktop subscribing resolves social page URLs to their native
        // feeds (a Mastodon profile, a subreddit, a Lemmy community, a
        // Groups.io group, a GitHub repo) before fetching.
        if let converted = SocialResolver.feedURL(forPageURL: target) {
            target = converted
        } else if SocialResolver.isYouTubeChannelPage(target),
                  let feedURL = await SocialResolver.youTubeChannelFeedURL(pageURL: target) {
            target = feedURL
        } else if SocialResolver.isSoundCloudProfile(target),
                  let feedURL = await SocialResolver.soundCloudFeedURL(pageURL: target) {
            target = feedURL
        }
        guard let url = URL(string: target),
              url.scheme == "http" || url.scheme == "https" else {
            throw LibraryError.invalidURL
        }
        let key = url.absoluteString
        let lookup = FetchDescriptor<Feed>(predicate: #Predicate { $0.id == key || $0.url == key })
        // Empty still means "no category asked for"; anything else is
        // stored as its canonical full path, flat names unchanged.
        let trimmed = category.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = trimmed.isEmpty ? "" : CategoryPath.normalized(trimmed)
        if let existing = try context.fetch(lookup).first {
            return try await reuseSubscription(existing, category: selected, in: context)
        }
        // An active hosted account owns new subscriptions (#8): the
        // server subscribes first and the mirror comes from its answer,
        // so a feed never exists only on this device and the next sync
        // cannot duplicate it under a local id. A remote failure throws
        // with nothing added.
        if let config = hostedConfig() {
            let feed = try await HostedSync(session: session)
                .subscribe(urlString: key, category: selected, config: config, in: context)
            Announcer.announce("Subscribed to \(feed.title) on \(config.kind.title). \(feed.articles.count) articles.")
            return feed
        }
        let parsed = try await fetchFeed(at: url)
        if let existing = try context.fetch(lookup).first {
            return try await reuseSubscription(existing, category: selected, in: context)
        }
        let feed = Feed(id: url.absoluteString, url: url.absoluteString,
                        title: parsed.title, category: selected.isEmpty ? Category.uncategorized : selected,
                        language: parsed.language)
        feed.feedDescription = parsed.feedDescription
        context.insert(feed)
        merge(entries: parsed.entries, into: feed, in: context)
        try context.save()
        Announcer.announce("Subscribed to \(feed.title). \(parsed.entries.count) articles.")
        return feed
    }

    private func reuseSubscription(_ feed: Feed, category: String, in context: ModelContext) async throws -> Feed {
        if !category.isEmpty, category != Category.uncategorized, feed.category != category {
            try await updateFeed(feed, title: feed.title, category: category, in: context)
            Announcer.announce("Moved \(feed.title) to \(feed.category).")
        } else {
            Announcer.announce("Already subscribed to \(feed.title).")
        }
        return feed
    }

    /// Moves a local feed to a folder by full path, so either of two
    /// same-named branches ("Tech / News", "Video / News") can be the
    /// target. The path is normalized first; an empty or unusable one
    /// lands in Uncategorized rather than a nameless folder. Hosted
    /// feeds do not move here: their category lives on the server, so
    /// they move through updateFeed, which writes there first (#8).
    @discardableResult
    func moveFeed(_ feed: Feed, to category: String, in context: ModelContext) -> String {
        guard !feed.isHosted else { return feed.category }
        feed.category = CategoryPath.normalized(category)
        try? context.save()
        return feed.category
    }

    /// The signed-in account a hosted feed must belong to before any
    /// write. A feed mirrored from another account (or with no account
    /// signed in) is refused, never edited or deleted locally as if
    /// the server had agreed.
    private func account(for feed: Feed) throws -> HostedConfig {
        guard let config = hostedConfig(),
              feed.id.hasPrefix(HostedSync.accountPrefix(for: config)) else {
            throw HostedSubscriptionError.wrongAccount(feed.title)
        }
        return config
    }

    /// Feed Properties save. Hosted feeds go to the server first and
    /// store its answer; a failure throws with title and category
    /// exactly as they were. Saving also ends a pre-#8 local custom
    /// title: the server holds the title from here on.
    func updateFeed(_ feed: Feed, title: String, category: String, in context: ModelContext) async throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // The stored category is a canonical full path (#10): loosely
        // typed input lands in the same branch the folder picker
        // shows, locally and in what a hosted save sends the server.
        let category = CategoryPath.normalized(category)
        guard !title.isEmpty else { throw LibraryError.emptyTitle }
        if feed.isHosted {
            let config = try account(for: feed)
            // A custom local title differs from the server's even when
            // the field is unchanged, so it is pushed once here.
            let pushed = try await HostedSync(session: session).updateSubscription(
                    feed, title: title, category: category,
                    forceTitle: feed.titleIsCustom, config: config)
            feed.title = pushed.title
            feed.category = pushed.category
            feed.titleIsCustom = false
        } else {
            if feed.title != title { feed.title = title; feed.titleIsCustom = true }
            feed.category = category
        }
        try context.save()
    }

    /// Remote-first unsubscribe (#8): the local mirror, whose articles
    /// cascade with it, is deleted only after the server confirms.
    /// A failure is announced and the feed stays, articles and all.
    @discardableResult
    func removeFeed(_ feed: Feed, in context: ModelContext) async -> Bool {
        let title = feed.title
        if feed.isHosted {
            do {
                let config = try account(for: feed)
                try await HostedSync(session: session).unsubscribe(feed, config: config)
            } catch {
                Announcer.announce("Could not remove \(title). \(error.localizedDescription)")
                return false
            }
        }
        // Tombstones go with the feed (#9): unsubscribing ends the
        // deletion record, a later re-subscribe starts clean, and rows
        // are never orphaned under a feed id that may not be stable
        // across a re-add. Deleted here, with the feed, only after a
        // hosted unsubscribe has been confirmed above.
        let feedID = feed.id
        let tombstones = (try? context.fetch(FetchDescriptor<DeletedArticle>(
            predicate: #Predicate { $0.feedID == feedID }))) ?? []
        for tombstone in tombstones { context.delete(tombstone) }
        context.delete(feed)
        do {
            try context.save()
        } catch {
            context.rollback()
            Announcer.announce("Could not remove \(title) from this device. \(error.localizedDescription)")
            return false
        }
        Announcer.announce("Removed feed \(title).")
        return true
    }

    func refresh(feed: Feed, in context: ModelContext) async {
        if feed.isHosted {
            await syncHosted(in: context)
            return
        }
        guard let url = URL(string: feed.url) else { return }
        do {
            let parsed = try await fetchFeed(at: url)
            let merged = apply(parsed: parsed, to: feed, in: context)
            try? context.save()
            // Individual notifications (#20): only this normal refresh
            // path notifies, never add-feed, archive recovery, or other
            // backfill merges, which also pass through merge().
            await ArticleNotifier.postIndividualsIfEnabled(candidates: merged.candidates)
            await autoDownloadPodcasts(feed: feed)
        } catch {
            recordError(error, for: feed, in: context)
            try? context.save()
        }
    }

    /// Hosted feeds (Miniflux, Google Reader API) refresh through their
    /// account. Refresh All used to fetch each one's feed URL directly:
    /// 698 requests for the reference Miniflux account, and the results
    /// were stored again under local ids, duplicating every article.
    @discardableResult
    private func syncHosted(in context: ModelContext, quiet: Bool = false) async -> Int {
        guard let config = hostedConfig() else { return 0 }
        do {
            let sync = HostedSync(session: session)
            sync.quiet = quiet
            return try await sync.sync(config: config, in: context)
        } catch {
            if !quiet { Announcer.announce("Sync failed. \(error.localizedDescription)") }
            return 0
        }
    }

    /// Updates feed state and merges entries. Callers save.
    /// Returns (added, notifiable, candidates): notifiable excludes
    /// articles a rule told to skip the notification for and feeds with
    /// notifications off; candidates carries every inserted article to
    /// the individual-notification policy (#20), which applies the same
    /// exclusions plus read state.
    @discardableResult
    private func apply(parsed: ParsedFeed, to feed: Feed, in context: ModelContext, quiet: Bool = false) -> (added: Int, notifiable: Int, candidates: [ArticleNotificationCandidate]) {
        if !feed.titleIsCustom, feed.title != parsed.title { feed.title = parsed.title }
        if feed.feedDescription != parsed.feedDescription { feed.feedDescription = parsed.feedDescription }
        if feed.lastError != nil { feed.lastError = nil }
        feed.lastSuccessAt = Date()
        if feed.consecutiveFailures != 0 { feed.consecutiveFailures = 0 }
        let merged = merge(entries: parsed.entries, into: feed, in: context)
        if merged.added > 0, !quiet { Announcer.announce("\(feed.title): \(merged.added) new articles.") }
        return merged
    }

    private func recordError(_ error: Error, for feed: Feed, in context: ModelContext) {
        feed.lastError = error.localizedDescription
        feed.lastErrorAt = Date()
        feed.consecutiveFailures += 1
    }

    /// Refresh-all fetches and parses up to 8 feeds at a time (desktop
    /// max_concurrent_refreshes is 16; 8 keeps radio and CPU bursts low
    /// on a phone), then merges one at a time on the main actor, since
    /// ModelContext is not thread-safe. Previously this was one feed at
    /// a time, so 698 feeds meant 698 sequential round trips.
    /// Saves happen every 25 feeds, not after each one: every save
    /// re-runs each open @Query and re-renders the lists.
    /// `quiet` is for automatic refreshes: no per-feed or progress speech,
    /// only the new-article total, and only when there is something new.
    /// `onProgress` hears (feeds done, feed total) as feeds finish; a
    /// long-running Siri refresh reports it to keep its time extension.
    func refreshAll(feeds: [Feed], in context: ModelContext, quiet: Bool = false,
                    onProgress: ((Int, Int) -> Void)? = nil) async {
        // One at a time: an automatic refresh and Refresh All running
        // together would merge the same entries twice.
        guard !Self.isRefreshingAll else {
            if !quiet { Announcer.announce("Refresh already in progress.") }
            return
        }
        Self.isRefreshingAll = true
        Self.lastRefreshAll = Date()
        defer { Self.isRefreshingAll = false }
        var newTotal = 0
        var notifyTotal = 0
        var notifyCandidates: [ArticleNotificationCandidate] = []
        if feeds.contains(where: \.isHosted) {
            let hostedAdded = await syncHosted(in: context, quiet: quiet)
            newTotal += hostedAdded
            notifyTotal += hostedAdded
        }
        let localFeeds = feeds.filter { !$0.isHosted }
        let feedsByID = Dictionary(localFeeds.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let jobs: [(Feed, URL)] = localFeeds.compactMap { feed in
            URL(string: feed.url).map { (feed, $0) }
        }
        await withTaskGroup(of: (String, Result<ParsedFeed, Error>).self) { group in
            var index = 0
            let window = 8
            func enqueueNext() {
                guard index < jobs.count else { return }
                // Read the id here: SwiftData models must not be touched
                // from the child tasks, which run off the main actor.
                let feedID = jobs[index].0.id
                let url = jobs[index].1
                index += 1
                group.addTask { [session] in
                    do {
                        return (feedID, .success(try await Self.fetchParsed(session: session, url: url)))
                    } catch {
                        return (feedID, .failure(error))
                    }
                }
            }
            for _ in 0..<min(window, jobs.count) { enqueueNext() }
            var merged = 0
            for await (feedID, result) in group {
                if let feed = feedsByID[feedID] {
                    switch result {
                    case .success(let parsed):
                        let merged = apply(parsed: parsed, to: feed, in: context, quiet: quiet)
                        newTotal += merged.added
                        notifyTotal += merged.notifiable
                        notifyCandidates += merged.candidates
                    case .failure(let error):
                        recordError(error, for: feed, in: context)
                    }
                    merged += 1
                    onProgress?(merged, jobs.count)
                    if merged % 25 == 0 { try? context.save() }
                }
                enqueueNext()
            }
        }
        purgeExpiredArticles(in: context)
        try? context.save()
        for feed in localFeeds { await autoDownloadPodcasts(feed: feed) }
        if !quiet {
            Announcer.announce("Refresh complete. \(newTotal) new articles.")
        } else if newTotal > 0 {
            Announcer.announce("\(newTotal) new articles.")
        }
        // One notification call per refresh (#20): individual articles
        // when opted in, otherwise the count notification above. Hosted
        // sync articles have no candidates, so a hosted-only refresh
        // still falls through to the count.
        let postedIndividuals = await ArticleNotifier.postIndividualsIfEnabled(candidates: notifyCandidates)
        if !postedIndividuals, notifyTotal > 0, UserDefaults.standard.bool(forKey: "notificationsEnabled") {
            let content = UNMutableNotificationContent()
            content.title = "BlindRSS"
            content.body = "\(notifyTotal) new articles."
            content.sound = .default
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    /// Article retention (desktop Settings: Feeds and Articles). Stored
    /// articles older than the cutoff are removed; favorites are never
    /// removed, and hosted articles are the server's to keep. The merge
    /// refuses entries past the same cutoff, so a purge is not undone by
    /// the next refresh.
    static var retentionCutoff: Date? {
        let days = UserDefaults.standard.integer(forKey: "retentionDays")
        guard days > 0 else { return nil }
        return Date(timeIntervalSinceNow: -Double(days) * 86_400)
    }

    private func purgeExpiredArticles(in context: ModelContext) {
        guard let cutoff = Self.retentionCutoff else { return }
        let expired = (try? context.fetch(FetchDescriptor<Article>(
            predicate: #Predicate { $0.date != nil && $0.date! < cutoff && !$0.isFavorite }))) ?? []
        for article in expired where article.feed?.isHosted != true {
            context.delete(article)
        }
    }

    // MARK: Articles

    /// Read and favorite changes apply locally at once; a hosted
    /// article also queues the value it owes its provider (#7), in the
    /// same save, so quitting or losing the network right after the
    /// action cannot lose it. The push then runs in the background:
    /// a failure is spoken honestly and the change stays queued for
    /// the next refresh, which will not overwrite it meanwhile.
    private func queueHostedRead(_ article: Article) {
        if article.isHosted { article.pendingHostedRead = article.isRead }
    }

    private static var backgroundPushRunning = false
    private static var backgroundPushAgain = false
    private static var lastPushFailureSpoken: Date?

    private func pushHostedChanges(in context: ModelContext) {
        guard let config = HostedConfig.load() else { return }
        // Coalesce a burst of actions into one push, plus one more pass
        // for anything queued while it ran; a failed push is not
        // retried in a loop, the next action or refresh tries again.
        if Self.backgroundPushRunning {
            Self.backgroundPushAgain = true
            return
        }
        Self.backgroundPushRunning = true
        let sync = HostedSync(session: session)
        Task {
            defer { Self.backgroundPushRunning = false }
            while true {
                Self.backgroundPushAgain = false
                let waiting = await sync.pushPending(config: config, in: context)
                if waiting > 0 {
                    // Honest, but not once per article opened offline.
                    if (Self.lastPushFailureSpoken ?? .distantPast)
                        .timeIntervalSinceNow < -300 {
                        Self.lastPushFailureSpoken = Date()
                        Announcer.announce("Could not reach \(config.kind.title) yet. "
                                           + "The change is saved on this device and will sync on a later refresh.")
                    }
                    return
                }
                if !Self.backgroundPushAgain { return }
            }
        }
    }

    func setRead(_ article: Article, read: Bool, in context: ModelContext) {
        article.isRead = read
        if read { article.openedAt = Date() }
        queueHostedRead(article)
        try? context.save()
        Announcer.announce(read ? "Marked as read." : "Marked as unread.")
        if article.isHosted { pushHostedChanges(in: context) }
    }

    /// Opening (or finishing) an article marks it read quietly: the
    /// reader appearing is the feedback. Same hosted queue as the
    /// explicit action, so reading on the phone reaches the server.
    func markOpenedRead(_ article: Article, in context: ModelContext) {
        guard !article.isRead else { return }
        article.isRead = true
        article.openedAt = Date()
        queueHostedRead(article)
        try? context.save()
        if article.isHosted { pushHostedChanges(in: context) }
    }

    func toggleFavorite(_ article: Article, in context: ModelContext) {
        article.isFavorite.toggle()
        if article.isHosted { article.pendingHostedFavorite = article.isFavorite }
        try? context.save()
        Announcer.announce(article.isFavorite ? "Added to favorites." : "Removed from favorites.")
        if article.isHosted { pushHostedChanges(in: context) }
    }

    func markAllRead(in articles: [Article], context: ModelContext) {
        var queuedHosted = false
        for article in articles where !article.isRead {
            article.isRead = true
            queueHostedRead(article)
            queuedHosted = queuedHosted || article.isHosted
        }
        try? context.save()
        Announcer.announce("Marked \(articles.count) articles as read.")
        // One background push for the whole list; HostedSync batches
        // it 200 articles at a time.
        if queuedHosted { pushHostedChanges(in: context) }
    }

    /// Restores a deleted article from its snapshot and clears the tombstone.
    /// A permanently deleted row has no snapshot and is never restorable,
    /// however the caller reached it (#9).
    func restoreDeleted(_ deleted: DeletedArticle, in context: ModelContext) {
        guard !deleted.purged else {
            Announcer.announce("This article was permanently deleted and cannot be restored.")
            return
        }
        let feedID = deleted.feedID
        guard let feed = (try? context.fetch(FetchDescriptor<Feed>(predicate: #Predicate { $0.id == feedID })))?.first else { return }
        // Already back in the library (for example re-added by hand):
        // the restore is satisfied, so just clear the bin row instead of
        // inserting a second article under the same unique id.
        let articleID = deleted.articleID
        if (try? context.fetchCount(FetchDescriptor<Article>(
            predicate: #Predicate { $0.id == articleID }))) ?? 0 > 0 {
            context.delete(deleted)
            try? context.save()
            Announcer.announce("That article is already in the library.")
            return
        }
        let article = Article(id: deleted.articleID, title: deleted.title ?? "Untitled",
                              url: deleted.url ?? "", content: deleted.content ?? "",
                              summary: deleted.summary, dateRaw: deleted.dateRaw ?? "",
                              author: deleted.author ?? "", isRead: deleted.isRead ?? false,
                              isFavorite: deleted.isFavorite ?? false,
                              mediaURL: deleted.mediaURL, mediaType: deleted.mediaType, feed: feed)
        feed.articles.append(article)
        context.insert(article)
        context.delete(deleted)
        try? context.save()
        Announcer.announce("Restored \(article.title).")
    }

    /// Permanent deletion from the bin keeps a stripped suppression
    /// record (#9) instead of deleting the row, which let the next
    /// refresh resurrect any item still present upstream.
    func purgeDeleted(_ deleted: DeletedArticle, in context: ModelContext) {
        deleted.markPermanentlyDeleted()
        save(context, success: "Permanently deleted.",
             failure: "The permanent deletion could not be saved.")
    }

    /// The one DeletedArticle row for an article, fetched or inserted.
    /// The row id is unique, so deleting an article a stale row already
    /// names must reuse that row, never insert a second one.
    private func deletionRow(feedID: String, article: Article,
                             in context: ModelContext) -> DeletedArticle {
        let rowID = "\(feedID):\(article.id)"
        var descriptor = FetchDescriptor<DeletedArticle>(predicate: #Predicate { $0.id == rowID })
        descriptor.fetchLimit = 1
        if let existing = (try? context.fetch(descriptor))?.first { return existing }
        let row = DeletedArticle(feedID: feedID, article: article)
        context.insert(row)
        return row
    }

    /// Saves and speaks the outcome honestly: a deletion that did not
    /// reach the store must not be announced as done. No rollback, which
    /// would also discard unrelated unsaved work in the same context
    /// (a filter rule deleting mid-refresh, for example).
    private func save(_ context: ModelContext, success: String, failure: String) {
        do {
            try context.save()
            Announcer.announce(success)
        } catch {
            Announcer.announce(failure)
        }
    }

    /// Deletes an article following the configured delete behaviour
    /// (desktop Settings: move to Deleted Articles, delete permanently,
    /// or move to a category). The default keeps the desktop behaviour:
    /// snapshot into DeletedArticle (tombstone), then remove, matching
    /// desktop delete/restore in core/db.py.
    func deleteArticle(_ article: Article, in context: ModelContext) {
        guard let feed = article.feed else { return }
        switch UserDefaults.standard.string(forKey: "deleteBehavior") ?? "deleted" {
        case "permanent":
            // Direct permanent deletion records the same stripped
            // tombstone as purging from the bin (#9); it used to record
            // nothing, so refresh brought the article straight back.
            let title = article.title
            let row = deletionRow(feedID: feed.id, article: article, in: context)
            row.url = article.url
            row.markPermanentlyDeleted()
            context.delete(article)
            save(context, success: "Deleted \(title) permanently.",
                 failure: "The permanent deletion could not be saved.")
        case "category":
            let category = UserDefaults.standard.string(forKey: "deleteCategory") ?? ""
            let target = category.isEmpty ? "Deleted" : category
            article.movedCategory = target
            article.hiddenFromFeed = true
            try? context.save()
            Announcer.announce("Moved \(article.title) to \(target).")
        default:
            let title = article.title
            deletionRow(feedID: feed.id, article: article, in: context)
                .refreshSnapshot(from: article)
            context.delete(article)
            save(context, success: "Deleted \(title).",
                 failure: "The deletion could not be saved.")
        }
    }

    // MARK: Fetching

    func fetchFeed(at url: URL) async throws -> ParsedFeed {
        try await Self.fetchParsed(session: session, url: url)
    }

    /// Network plus XML parsing off the main actor: parsing a large feed
    /// used to block the UI thread for its whole duration.
    nonisolated static func fetchParsed(session: URLSession, url: URL) async throws -> ParsedFeed {
        var request = URLRequest(url: url)
        request.setValue("BlindRSS-iOS/1.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LibraryError.httpStatus(http.statusCode)
        }
        return try await Task.detached(priority: .userInitiated) {
            try FeedParser.parse(data: data, sourceURL: url)
        }.value
    }

    /// Inserts new entries, updates changed ones, respects delete tombstones.
    /// Returns how many articles were added, how many of those may raise
    /// the new-article notification (feed not muted, no rule said skip,
    /// article not deleted by a rule), and a notification candidate per
    /// inserted article for the individual-notification policy (#20).
    /// Tombstone-suppressed entries never reach the candidates because
    /// they are never inserted.
    // Internal, not private, so tests can refresh a feed from parsed
    // entries without the network (#9).
    @discardableResult
    func merge(entries: [ParsedEntry], into feed: Feed, in context: ModelContext) -> (added: Int, notifiable: Int, candidates: [ArticleNotificationCandidate]) {
        let tombstones = DeletionTombstones.index(feedID: feed.id, in: context)
        let ambiguousURLs = DeletionTombstoneIndex.ambiguousURLs(
            entries.map { (id: "\(feed.id):\($0.guid)", url: $0.link) })
        // One dictionary build replaces a linear scan per entry: a feed
        // with 2,000 stored articles and 100 new entries used to do
        // 200,000 string comparisons per refresh.
        var existingByID: [String: Article] = [:]
        existingByID.reserveCapacity(feed.articles.count)
        for article in feed.articles { existingByID[article.id] = article }
        // Filter rules are fetched once per merge, not once per article.
        let filterRules = (try? context.fetch(FetchDescriptor<FilterRule>(sortBy: [SortDescriptor(\.position)]))) ?? []
        let cutoff = Self.retentionCutoff
        var added = 0
        var notifiable = 0
        var candidates: [ArticleNotificationCandidate] = []
        for entry in entries {
            let articleID = "\(feed.id):\(entry.guid)"
            if tombstones.suppressesID(articleID: articleID, alternateID: entry.guid) { continue }
            if let existing = existingByID[articleID] {
                // Write only fields that changed. Unconditional writes
                // dirtied every stored article on every refresh, so each
                // refresh re-saved them all and re-rendered every row.
                func update<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<Article, T>, _ value: T) {
                    if existing[keyPath: keyPath] != value { existing[keyPath: keyPath] = value }
                }
                update(\.title, entry.title)
                update(\.content, entry.contentHTML.isEmpty ? (entry.summaryHTML ?? "") : entry.contentHTML)
                update(\.summary, entry.summaryHTML)
                update(\.date, entry.date)
                update(\.dateRaw, entry.dateRaw)
                update(\.author, entry.author)
                update(\.mediaURL, entry.mediaURL)
                update(\.mediaType, entry.mediaType)
            } else {
                // A deleted article whose guid changed upstream is still
                // the deleted article when the link is the same (#9).
                // Only re-adds are blocked: a live article sharing the
                // link keeps updating above.
                if tombstones.suppressesURL(entry.link, ambiguous: ambiguousURLs) { continue }
                // Retention: a refresh never inserts articles already
                // past the cutoff (desktop issue #106).
                if let cutoff, let date = entry.date, date < cutoff { continue }
                let article = Article(
                    id: articleID, title: entry.title, url: entry.link,
                    content: entry.contentHTML.isEmpty ? (entry.summaryHTML ?? "") : entry.contentHTML,
                    summary: entry.summaryHTML, date: entry.date, dateRaw: entry.dateRaw,
                    author: entry.author, mediaURL: entry.mediaURL,
                    mediaType: entry.mediaType, feed: feed)
                article.chapterURL = entry.chapterURL
                for parsed in entry.inlineChapters {
                    let chapter = Chapter(id: "\(articleID)-ch-\(parsed.start)", start: parsed.start,
                                          title: parsed.title, href: parsed.href, article: article)
                    article.chapters.append(chapter)
                    context.insert(chapter)
                }
                feed.articles.append(article)
                context.insert(article)
                existingByID[articleID] = article
                added += 1
                let ruleAllowsNotification = applyFilterRules(rules: filterRules, to: article, in: context)
                if ruleAllowsNotification, feed.notificationsEnabled {
                    notifiable += 1
                }
                candidates.append(ArticleNotificationCandidate(
                    articleID: article.id, title: article.title, feedTitle: feed.title,
                    isUnread: !article.isRead,
                    feedNotificationsEnabled: feed.notificationsEnabled,
                    suppressedByRule: !ruleAllowsNotification,
                    suppressedByTombstone: false))
                if let chapterURL = entry.chapterURL {
                    Task { await self.loadChapters(articleID: articleID, chapterURL: chapterURL, in: context) }
                }
            }
        }
        return (added, notifiable, candidates)
    }

    /// Desktop auto-download: after refresh, download newest episodes up
    /// to the configured limit (max_downloads, default 32).
    private func autoDownloadPodcasts(feed: Feed) async {
        guard UserDefaults.standard.bool(forKey: "autoDownloadPodcasts") else { return }
        let limit = max(1, UserDefaults.standard.integer(forKey: "maxDownloads") == 0 ? 32 : UserDefaults.standard.integer(forKey: "maxDownloads"))
        let pending = feed.articles
            .filter { $0.hasMedia && $0.localFileName == nil }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            .prefix(limit)
        for article in pending {
            try? await DownloadService.download(article: article)
        }
        if !pending.isEmpty {
            Announcer.announce("Auto-downloaded \(pending.count) episodes from \(feed.title).")
        }
    }

    /// Downloads a Podcasting 2.0 chapters document into Chapter rows.
    func loadChapters(articleID: String, chapterURL: String, in context: ModelContext) async {
        let parsed = await PodcastService.fetchChapters(urlString: chapterURL)
        // Fetch the one article by id. This used to load the whole Article
        // table once per new episode with a chapters URL.
        var descriptor = FetchDescriptor<Article>(predicate: #Predicate { $0.id == articleID })
        descriptor.fetchLimit = 1
        guard !parsed.isEmpty,
              let article = (try? context.fetch(descriptor))?.first,
              article.chapters.isEmpty else { return }
        for item in parsed {
            let chapter = Chapter(id: "\(articleID)-ch-\(item.start)", start: item.start,
                                  title: item.title, href: item.href, article: article)
            article.chapters.append(chapter)
            context.insert(chapter)
        }
        try? context.save()
    }

    /// Wayback Podcast Archive: merges episodes from the oldest feed
    /// snapshot so back catalogues appear beside current episodes.
    func recoverArchive(feed: Feed, in context: ModelContext) async {
        guard let snapshot = await PodcastService.waybackSnapshotURL(forFeed: feed.url) else {
            Announcer.announce("No archived snapshot found for \(feed.title).")
            return
        }
        do {
            let (data, _) = try await URLSession.shared.data(from: snapshot)
            let parsed = try FeedParser.parse(data: data, sourceURL: URL(string: feed.url) ?? snapshot)
            let added = merge(entries: parsed.entries, into: feed, in: context).added
            try context.save()
            Announcer.announce("Archive recovery for \(feed.title) added \(added) episodes.")
        } catch {
            Announcer.announce("Archive recovery failed for \(feed.title).")
        }
    }

    /// Desktop Filter Rules pipeline on arrival (core/filters.py):
    /// every matching rule contributes its actions in order; a stop rule
    /// ends the pipeline. Returns whether the new-article notification
    /// may include this article (not when a rule deleted it or said to
    /// skip its notification).
    private func applyFilterRules(rules: [FilterRule], to article: Article, in context: ModelContext) -> Bool {
        let effects = FilterRule.pipeline(rules: rules, article: article)
        if effects.markRead { article.isRead = true }
        if effects.favorite { article.isFavorite = true }
        if let move = effects.moveCategory { article.movedCategory = move }
        for label in effects.labels where !article.labels.contains(label) {
            article.labels.append(label)
        }
        if effects.delete {
            deleteArticle(article, in: context)
            return false
        }
        return !effects.skipNotification
    }
}

enum LibraryError: LocalizedError {
    case invalidURL
    case emptyTitle
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "That is not a valid feed URL."
        case .emptyTitle: return "A feed needs a title. Nothing was changed."
        case .httpStatus(let code): return "The feed server returned HTTP \(code)."
        }
    }
}
