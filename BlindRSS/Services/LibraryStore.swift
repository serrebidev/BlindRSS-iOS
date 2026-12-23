// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation
import SwiftData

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
    /// Injectable beside the session so import and refresh tests
    /// read their own log file, never the device one.
    let rssLog: RSSLogStore

    init(session: URLSession = .shared,
         hostedConfig: @escaping () -> HostedConfig? = { HostedConfig.load() },
         rssLog: RSSLogStore = .shared) {
        self.session = session
        self.hostedConfig = hostedConfig
        self.rssLog = rssLog
    }

    // MARK: Feeds

    /// `localOnly` keeps the feed on this device even when a hosted
    /// account is signed in (YouTube subscription sync, audit 3300
    /// finding 1: synced channels are ordinary local feeds, never
    /// subscriptions created on the hosted server). `quiet`
    /// suppresses the per-feed VoiceOver announcements, for the
    /// same bulk path and for every periodic caller.
    func addFeed(urlString: String, category: String = Category.uncategorized,
                 quiet: Bool = false, localOnly: Bool = false,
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
            return try await reuseSubscription(existing, category: selected, quiet: quiet, in: context)
        }
        // An active hosted account owns new subscriptions (#8): the
        // server subscribes first and the mirror comes from its answer,
        // so a feed never exists only on this device and the next sync
        // cannot duplicate it under a local id. A remote failure throws
        // with nothing added. `localOnly` callers (YouTube sync,
        // audit 3300) skip the server entirely.
        if !localOnly, let config = hostedConfig() {
            let feed = try await HostedSync(session: session)
                .subscribe(urlString: key, category: selected, config: config, in: context)
            if !quiet {
                Announcer.announce("Subscribed to \(feed.title) on \(config.kind.title). \(feed.articles.count) articles.")
            }
            return feed
        }
        let parsed = await skyResolved(try await fetchFeed(at: url))
        if let existing = try context.fetch(lookup).first {
            return try await reuseSubscription(existing, category: selected, quiet: quiet, in: context)
        }
        let feed = Feed(id: url.absoluteString, url: url.absoluteString,
                        title: parsed.title, category: selected.isEmpty ? Category.uncategorized : selected,
                        language: parsed.language)
        feed.feedDescription = parsed.feedDescription
        context.insert(feed)
        merge(entries: parsed.entries, into: feed, in: context)
        try context.save()
        if !quiet {
            Announcer.announce("Subscribed to \(feed.title). \(parsed.entries.count) articles.")
        }
        return feed
    }

    private func reuseSubscription(_ feed: Feed, category: String, quiet: Bool = false, in context: ModelContext) async throws -> Feed {
        if !category.isEmpty, category != Category.uncategorized, feed.category != category {
            try await updateFeed(feed, title: feed.title, category: category, in: context)
            if !quiet { Announcer.announce("Moved \(feed.title) to \(feed.category).") }
        } else if !quiet {
            Announcer.announce("Already subscribed to \(feed.title).")
        }
        return feed
    }

    /// One bulk import (OPML, YouTube Takeout) with an audit trail.
    /// This used to be a `try?` per feed in the view: a dead server,
    /// a refused hosted subscription, and a broken address all
    /// vanished into "import complete", and nobody could say which
    /// feeds never arrived. Every feed now gets an RSS log line with
    /// its title, sanitized address, and outcome or reason, the
    /// per-feed announcements stay quiet (hundreds of them helped
    /// no one), and the caller announces the counts.
    func importFeeds(_ items: [OPMLService.OPMLFeed], source: String,
                     in context: ModelContext) async -> FeedImportOutcome {
        var outcome = FeedImportOutcome()
        for item in items {
            let address = item.xmlURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let lookup = FetchDescriptor<Feed>(
                predicate: #Predicate { $0.id == address || $0.url == address })
            let known = (try? context.fetch(lookup).first) != nil
            do {
                let feed = try await addFeed(urlString: item.xmlURL, category: item.category,
                                             quiet: true, in: context)
                if known { outcome.alreadySubscribed += 1 } else { outcome.imported += 1 }
                rssLog.record(category: .feedImport, failed: false, feedTitle: feed.title,
                              url: item.xmlURL,
                              message: known
                                  ? "\(source) import: already subscribed."
                                  : "\(source) import: subscribed in \(CategoryPath.spoken(feed.category)).")
            } catch {
                outcome.failed += 1
                rssLog.record(category: .feedImport, failed: true, feedTitle: item.title,
                              url: item.xmlURL,
                              message: "\(source) import failed. \(error.localizedDescription)")
            }
        }
        return outcome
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
        PodcastArchiveStatusStore.clear(feedID: feedID)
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

    // MARK: Category rename and delete

    /// The signed-in account for a hosted category branch, or a
    /// spoken refusal. Every hosted feed in the branch must belong
    /// to that one account; another account (or no account) refuses
    /// before any network use or local change, mixed local feeds
    /// in the branch included.
    private func hostedConfigForCategory(_ hostedFeeds: [Feed]) throws -> HostedConfig {
        guard let config = hostedConfig() else {
            throw HostedCategoryError.missingAccount
        }
        for feed in hostedFeeds where !feed.id.hasPrefix(HostedSync.accountPrefix(for: config)) {
            throw HostedCategoryError.wrongAccount
        }
        guard !config.token.isEmpty else {
            throw HostedSubscriptionError.missingToken(config.kind.title)
        }
        return config
    }

    private func categoryBranchFeeds(_ feeds: [Feed], branch: String) -> [Feed] {
        feeds.filter { CategoryPath.contains(branch, CategoryPath.normalized($0.category)) }
    }

    /// Rewrites a renamed branch locally: descendant feeds, article
    /// moves, and article labels keep their place under the new
    /// path. Article moves and labels are local-only data, so they
    /// are applied last, after any provider change has succeeded.
    private func applyLocalCategoryRename(_ branch: String, to newName: String,
                                          feeds: [Feed], articles: [Article]) {
        for feed in feeds {
            if let moved = CategoryPath.rewriting(CategoryPath.normalized(feed.category),
                                                  from: branch, to: newName) {
                feed.category = moved
            }
        }
        for article in articles {
            if let current = article.movedCategory,
               let moved = CategoryPath.rewriting(current, from: branch, to: newName) {
                article.movedCategory = moved
            }
            article.labels = article.labels.map {
                CategoryPath.rewriting($0, from: branch, to: newName) ?? $0
            }
        }
    }

    /// Deletes a branch locally: its feeds return to
    /// Uncategorized, and article moves and labels into the branch
    /// are cleared. No feed is ever deleted here.
    private func applyLocalCategoryDelete(_ branch: String, feeds: [Feed], articles: [Article]) {
        for feed in feeds where CategoryPath.contains(branch, CategoryPath.normalized(feed.category)) {
            feed.category = Category.uncategorized
        }
        for article in articles {
            if let moved = article.movedCategory, CategoryPath.contains(branch, moved) {
                article.movedCategory = nil
                article.hiddenFromFeed = false
            }
            article.labels.removeAll { CategoryPath.contains(branch, $0) }
        }
    }

    /// Renames a whole category branch by full path. With no
    /// hosted feeds in the branch this is the established local
    /// rewrite. With hosted feeds of the signed-in account, the
    /// provider is renamed and verified first (see HostedSync)
    /// and the local rewrite lands only after that succeeds; any
    /// failure throws a spoken error with the local library
    /// unchanged. Hosted Uncategorized is refused: there is no
    /// folder to rename on Google Reader providers, and the
    /// Miniflux default category is not a user folder either.
    func renameCategory(from old: String, to rawNewName: String,
                        in context: ModelContext) async throws {
        let feeds = try context.fetch(FetchDescriptor<Feed>())
        let articles = try context.fetch(FetchDescriptor<Article>())
        let branch = CategoryPath.normalized(old)
        let newName = CategoryPath.normalized(rawNewName)
        guard newName != branch, newName != Category.uncategorized else {
            throw HostedCategoryError.invalidRename(CategoryPath.spoken(branch),
                                                    CategoryPath.spoken(newName))
        }
        var stored = Set<String>()
        for feed in feeds { stored.insert(feed.category) }
        for article in articles {
            if let moved = article.movedCategory { stored.insert(moved) }
            stored.formUnion(article.labels)
        }
        let names = CategoryPath.allPaths(Array(stored))
        guard !names.contains(newName), !CategoryPath.contains(branch, newName) else {
            throw HostedCategoryError.destinationExists(CategoryPath.spoken(branch),
                                                        CategoryPath.spoken(newName))
        }
        let hostedFeeds = categoryBranchFeeds(feeds, branch: branch).filter(\.isHosted)
        guard !hostedFeeds.isEmpty else {
            applyLocalCategoryRename(branch, to: newName, feeds: feeds, articles: articles)
            try context.save()
            return
        }
        let config = try hostedConfigForCategory(hostedFeeds)
        guard branch != Category.uncategorized else {
            throw HostedCategoryError.hostedUncategorized(config.kind.title)
        }
        let localRefs = hostedFeeds.map {
            HostedSync.HostedCategoryFeed(id: $0.id, category: CategoryPath.normalized($0.category))
        }
        if config.kind == .inoreader {
            // Inoreader folder names cannot contain slashes, so a
            // nested destination (or a descendant rewrite that
            // would nest) is refused before any network use.
            for ref in localRefs {
                let rewritten = CategoryPath.rewriting(ref.category, from: branch, to: newName) ?? newName
                if rewritten.contains("/") {
                    throw HostedCategoryError.inoreaderNested(CategoryPath.spoken(rewritten))
                }
            }
        }
        try await HostedSync(session: session).renameHostedCategory(
            branch: branch, to: newName, localFeeds: localRefs, config: config)
        applyLocalCategoryRename(branch, to: newName, feeds: feeds, articles: articles)
        try context.save()
    }

    /// Deletes a whole category branch by full path, keeping every
    /// feed. Local-only branches behave as before. Hosted branches
    /// of the signed-in account are changed on the provider first
    /// and verified there; the local delete lands only after that
    /// succeeds. One honest exception: when Miniflux feeds are
    /// already safe in Uncategorized but an empty category could
    /// not be removed there, the local library is updated to match
    /// the server (feeds in Uncategorized) and the error is then
    /// rethrown saying exactly that. Hosted Uncategorized is
    /// refused, as for rename.
    func deleteCategory(_ rawBranch: String, in context: ModelContext) async throws {
        let feeds = try context.fetch(FetchDescriptor<Feed>())
        let articles = try context.fetch(FetchDescriptor<Article>())
        let branch = CategoryPath.normalized(rawBranch)
        let hostedFeeds = categoryBranchFeeds(feeds, branch: branch).filter(\.isHosted)
        guard !hostedFeeds.isEmpty else {
            applyLocalCategoryDelete(branch, feeds: feeds, articles: articles)
            try context.save()
            return
        }
        let config = try hostedConfigForCategory(hostedFeeds)
        guard branch != Category.uncategorized else {
            throw HostedCategoryError.hostedUncategorized(config.kind.title)
        }
        let localRefs = hostedFeeds.map {
            HostedSync.HostedCategoryFeed(id: $0.id, category: CategoryPath.normalized($0.category))
        }
        do {
            try await HostedSync(session: session).deleteHostedCategory(
                branch: branch, localFeeds: localRefs, config: config)
        } catch let error as HostedCategoryError {
            if case .emptyDeleteFailed(_, _) = error {
                // The provider already holds the feeds safely in
                // Uncategorized: match the local library to that,
                // then let the spoken error report the empty
                // category left behind on the provider.
                applyLocalCategoryDelete(branch, feeds: feeds, articles: articles)
                try context.save()
            }
            throw error
        }
        applyLocalCategoryDelete(branch, feeds: feeds, articles: articles)
        try context.save()
    }


    /// Sky News podcast items carry an image enclosure even when the
    /// item is a podcast episode; the episode audio lives in the
    /// Podfollow series feed the summary links (or, failing that, the
    /// article page, for podcast-shaped items, capped per batch).
    /// Resolve those enclosures before merging, and drop an
    /// image-only enclosure that does not resolve, so no broken Play
    /// or Download action is offered for it (desktop/Android parity).
    private func skyResolved(_ parsed: ParsedFeed) async -> ParsedFeed {
        guard parsed.entries.contains(where: SkyPodcast.isCandidate) else { return parsed }
        let fallback = Set(SkyPodcast.articleFallbackIndexes(parsed.entries))
        let resolver = SkyResolver(fetch: SkyPodcast.liveFetch)
        var entries = parsed.entries
        for idx in entries.indices where SkyPodcast.isCandidate(entries[idx]) {
            let entry = entries[idx]
            let hint = entry.contentHTML + "\n" + (entry.summaryHTML ?? "")
            let resolved: (url: String, type: String)?
            if SkyPodcast.podfollowURL(hint) != nil {
                resolved = await resolver.resolve(articleURL: entry.link, title: entry.title, htmlHint: hint)
            } else if fallback.contains(idx) {
                resolved = await resolver.resolve(articleURL: entry.link, title: entry.title)
            } else {
                resolved = nil
            }
            let desired = SkyPodcast.desiredMedia(mediaURL: entry.mediaURL, mediaType: entry.mediaType,
                                                  resolved: resolved)
            entries[idx].mediaURL = desired.url
            entries[idx].mediaType = desired.type
        }
        var parsed = parsed
        parsed.entries = entries
        return parsed
    }

    func refresh(feed: Feed, in context: ModelContext) async {
        // The persisted YouTube recommendations feed (#4) has no
        // RSS to fetch: its refresh is the account browse, and a
        // failure there is reported without touching its rows.
        if YouTubeLibrarySync.isRecommendationsFeed(feed) {
            _ = await YouTubeLibrarySync.refreshRecommendations(feed: feed, in: context)
            return
        }
        if feed.isHosted {
            await syncHosted(in: context)
            return
        }
        guard let url = URL(string: feed.url) else {
            rssLog.record(category: .refresh, failed: true, feedTitle: feed.title,
                          url: feed.url, message: "The feed address is not a valid URL.")
            return
        }
        do {
            let parsed = await skyResolved(try await fetchFeed(at: url))
            let merged = apply(parsed: parsed, to: feed, in: context)
            try? context.save()
            // Individual notifications (#20): only this normal refresh
            // path notifies, never add-feed, archive recovery, or other
            // backfill merges, which also pass through merge().
            await ArticleNotifier.postNotifications(candidates: merged.candidates, fallbackCount: 0)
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
            rssLog.record(category: .refresh, failed: true, feedTitle: config.kind.title,
                          url: config.baseURL,
                          message: "Account sync failed. \(error.localizedDescription)")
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
        // Seed feed lineage (#8): the URL this feed currently answers
        // under is remembered so later archive recovery finds its
        // history even after the publisher moves the feed.
        PodcastArchiveStatusStore.recordKnownURLs([feed.url], feedID: feed.id)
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
        // The feed row keeps only the latest error; the log keeps the
        // history, with a five-minute refresh coalesced into one
        // counted line per day instead of hundreds of twins.
        if let urlError = error as? URLError,
           urlError.code == .notConnectedToInternet || urlError.code == .dataNotAllowed {
            // No connection is one fact, not one per feed: hundreds of
            // identical offline lines would push the import audit and
            // every real failure out of a 500-line log in one refresh.
            rssLog.record(category: .refresh, failed: true,
                          message: "Refresh could not reach the internet. \(urlError.localizedDescription)")
        } else {
            rssLog.record(category: .refresh, failed: true, feedTitle: feed.title,
                          url: feed.url, message: error.localizedDescription)
        }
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
        // The recommendations feed refreshes through the account
        // (#4), never as RSS, and its new rows raise no new-article
        // notification: it is a rolling snapshot, not a subscription.
        let localFeeds = feeds.filter { !$0.isHosted && !YouTubeLibrarySync.isRecommendationsFeed($0) }
        for feed in feeds where YouTubeLibrarySync.isRecommendationsFeed(feed) {
            if case .success(let added) = await YouTubeLibrarySync.refreshRecommendations(
                feed: feed, in: context, quiet: quiet) {
                newTotal += added
            }
        }
        let feedsByID = Dictionary(localFeeds.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var jobs: [(Feed, URL)] = []
        for feed in localFeeds {
            if let url = URL(string: feed.url) {
                jobs.append((feed, url))
            } else {
                // Dropped silently before: a feed whose address cannot
                // even be parsed refreshed never and said nothing.
                rssLog.record(category: .refresh, failed: true, feedTitle: feed.title,
                              url: feed.url, message: "The feed address is not a valid URL.")
            }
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
        // Automatic podcast archive recovery (#8) runs after the merge,
        // off the refresh critical path; it is bounded, cooldown-gated,
        // and inserts recovered episodes read and quiet.
        Task { await self.recoverPodcastArchives(feeds: feeds, in: context) }
        if !quiet {
            Announcer.announce("Refresh complete. \(newTotal) new articles.")
        } else if newTotal > 0 {
            Announcer.announce("\(newTotal) new articles.")
        }
        // One notification call per refresh (#20): individual articles
        // when opted in, otherwise the count. Hosted sync articles
        // have no candidates, so a hosted-only refresh still falls
        // through to the count; with no titles to compare they cannot
        // be notify-once deduplicated and always count.
        await ArticleNotifier.postNotifications(candidates: notifyCandidates,
                                                fallbackCount: notifyTotal)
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
    /// `recovered` marks archive recovery (#8): inserts land read and
    /// never count toward new-article alerts, retention does not drop
    /// the back catalogue the user asked to recover, and an episode
    /// already stored under a changed GUID (matched by enclosure, page,
    /// or title+date) is not inserted a second time. Tombstone
    /// suppression (#9) applies in both modes.
    @discardableResult
    func merge(entries: [ParsedEntry], into feed: Feed, in context: ModelContext, recovered: Bool = false) -> (added: Int, notifiable: Int, candidates: [ArticleNotificationCandidate]) {
        let tombstones = DeletionTombstones.index(feedID: feed.id, in: context)
        var recoveredExistingKeys = Set<String>()
        if recovered {
            for article in feed.articles {
                let prefix = "\(feed.id):"
                let guid = article.id.hasPrefix(prefix) ? String(article.id.dropFirst(prefix.count)) : article.id
                recoveredExistingKeys.formUnion(PodcastArchive.identityKeys(
                    title: article.title, guid: guid, link: article.url,
                    mediaURL: article.mediaURL, date: article.date, dateRaw: article.dateRaw))
            }
        }
        let ambiguousURLs = DeletionTombstoneIndex.ambiguousURLs(
            entries.map { (id: "\(feed.id):\($0.guid)", url: $0.link) })
        // Finding 5: enclosures shared by several batch entries do not
        // identify one deleted episode, so they never suppress by media.
        let ambiguousMedia: Set<String> = recovered ? PodcastArchive.ambiguousMediaKeys(
            entries.map { (id: "\(feed.id):\($0.guid)", mediaURL: $0.mediaURL) }) : []
        // Finding 4: explicit chapter fetches are collected here and run
        // bounded after the loop instead of one task per entry.
        var chapterJobs: [(articleID: String, chapterURL: String)] = []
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
                // Finding 2: recovered merges never update a live
                // article. A stale snapshot would otherwise overwrite
                // the current title, content, date, author, and media
                // with archived values. Skipping is safer than
                // fill-only-empty, so live rows stay exactly as the
                // current feed left them.
                if recovered { continue }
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
                // Finding 5: in recovered merges a deleted episode also
                // stays deleted when GUID and link both changed but the
                // enclosure is the same. Scoped to recovered merges so
                // ordinary refresh behaviour is unchanged.
                if recovered, tombstones.suppressesMedia(entry.mediaURL, ambiguousMedia: ambiguousMedia) { continue }
                // Recovered overlap (#8): the same episode under a
                // changed GUID is already in the library.
                if recovered, !PodcastArchive.identityKeys(for: entry).isDisjoint(with: recoveredExistingKeys) { continue }
                // Retention: a refresh never inserts articles already
                // past the cutoff (desktop issue #106). Recovery is the
                // explicit back-catalogue request, so it is exempt.
                if !recovered, let cutoff, let date = entry.date, date < cutoff { continue }
                let article = Article(
                    id: articleID, title: entry.title, url: entry.link,
                    content: entry.contentHTML.isEmpty ? (entry.summaryHTML ?? "") : entry.contentHTML,
                    summary: entry.summaryHTML, date: entry.date, dateRaw: entry.dateRaw,
                    author: entry.author, mediaURL: entry.mediaURL,
                    mediaType: entry.mediaType, feed: feed)
                article.chapterURL = entry.chapterURL
                // Quiet read insertion (#8): recovered history never
                // arrives as unread alerts.
                if recovered { article.isRead = true }
                for parsed in entry.inlineChapters {
                    let chapter = Chapter(id: "\(articleID)-ch-\(parsed.start)", start: parsed.start,
                                          title: parsed.title, href: parsed.href, article: article)
                    article.chapters.append(chapter)
                    context.insert(chapter)
                }
                feed.articles.append(article)
                context.insert(article)
                existingByID[articleID] = article
                if recovered {
                    recoveredExistingKeys.formUnion(PodcastArchive.identityKeys(for: entry))
                }
                added += 1
                let ruleAllowsNotification = applyFilterRules(rules: filterRules, to: article, in: context)
                if recovered { article.isRead = true }
                if ruleAllowsNotification, feed.notificationsEnabled, !recovered {
                    notifiable += 1
                }
                candidates.append(ArticleNotificationCandidate(
                    articleID: article.id, title: article.title, feedTitle: feed.title,
                    isUnread: !article.isRead,
                    feedNotificationsEnabled: feed.notificationsEnabled,
                    suppressedByRule: !ruleAllowsNotification,
                    suppressedByTombstone: false))
                if let chapterURL = entry.chapterURL {
                    chapterJobs.append((articleID: articleID, chapterURL: chapterURL))
                }
            }
        }
        // Finding 4: bounded chapter fetching. Recovered merges fetch
        // none now (the chapter URL is stored and loads at playback via
        // ensureChaptersAtPlayback); ordinary merges fetch at most
        // maxChapterFetchesPerMerge, sequentially in one task, instead
        // of one concurrent task per recovered entry.
        let jobsToRun = PodcastArchive.chapterFetchesToRun(recovered: recovered, requested: chapterJobs.count)
        if jobsToRun > 0 {
            let boundedJobs = Array(chapterJobs.prefix(jobsToRun))
            Task { await self.runChapterJobs(boundedJobs, in: context) }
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

    /// Runs bounded chapter jobs sequentially (finding 4): one task,
    /// one fetch at a time, so a merge can never fan out into hundreds
    /// of concurrent chapter downloads.
    private func runChapterJobs(_ jobs: [(articleID: String, chapterURL: String)], in context: ModelContext) async {
        for job in jobs {
            await loadChapters(articleID: job.articleID, chapterURL: job.chapterURL, in: context)
        }
    }

    /// Chapter loading at playback (finding 4): explicit Podcasting 2.0
    /// chapter URLs deferred by recovered merges load here, on first
    /// play; articles without one fall through to the embedded-chapter
    /// read. Already-loaded chapters are never refetched.
    func ensureChaptersAtPlayback(article: Article, in context: ModelContext) async {
        guard article.chapters.isEmpty else { return }
        if let chapterURL = article.chapterURL, !chapterURL.isEmpty {
            await loadChapters(articleID: article.id, chapterURL: chapterURL, in: context)
            return
        }
        _ = await ensureEmbeddedChapters(article: article, in: context)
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

    /// Wayback Podcast Archive (#8): bounded, repeatable recovery of a
    /// podcast back catalogue from historical feed snapshots. Every URL
    /// the feed is known under is scanned (a changed feed URL still
    /// recovers into the same feed), snapshots are deduplicated by
    /// GUID/enclosure/page/title+date, and recovered episodes merge
    /// into the ordinary feed read and quiet. Archive fetches are
    /// cookie-free (PodcastArchive.archiveSession) even for hosted
    /// feeds, and the feed URL itself is only disclosed to
    /// web.archive.org when it passes the fail-closed public-URL gate
    /// (finding 1); private or tokenised URLs are refused, spoken, and
    /// never sent. A failed scan records its error in the status
    /// side-store and leaves the library untouched.
    @discardableResult
    func recoverArchive(feed: Feed, in context: ModelContext, announceResult: Bool = true) async -> Int {
        let feedTitle = feed.title
        // Finding 1, fail closed for automatic and manual runs alike:
        // recovery sends the full feed URL to web.archive.org, so a
        // private, local, credentialed, or tokenised feed URL is
        // refused with a spoken explanation instead of disclosed. A
        // manual run cannot override this: it would leak the same way.
        guard PodcastArchive.isUsableFeedURL(feed.url) else {
            let message = "This feed URL looks private or tokenised, so it was not sent to the web archive."
            PodcastArchiveStatusStore.recordRun(feedID: feed.id, recovered: 0, snapshotsScanned: 0,
                                                snapshotsFound: 0, error: message)
            if announceResult {
                Announcer.announce("Archive recovery is not available for \(feedTitle). \(message)")
            }
            return 0
        }
        PodcastArchiveStatusStore.recordKnownURLs([feed.url], feedID: feed.id)
        let knownURLs = PodcastArchiveStatusStore.load(feedID: feed.id).knownURLs
        var budget = PodcastArchive.maxSnapshotsPerRun
        var snapshotsFound = 0
        var snapshotsScanned = 0
        var collected: [ParsedEntry] = []
        var discoveredLineage: [String] = []
        // Finding 3: snapshots loaded by earlier runs are remembered in
        // the side-store and excluded from this selection, so repeat
        // runs advance through the full history.
        var alreadyScanned = PodcastArchiveStatusStore.scannedSnapshotKeys(feedID: feed.id)
        var newlyScanned: [String] = []
        for (index, feedURL) in knownURLs.enumerated() {
            guard budget > 0 else { break }
            // Finding 3: per-URL budget share, so the current URL cannot
            // consume the whole run budget and later lineage URLs still
            // get slots this run.
            let remainingURLs = knownURLs.count - index
            let share = min(budget, PodcastArchive.budgetShare(remainingBudget: budget, remainingURLs: remainingURLs))
            guard share > 0,
                  let cdx = await PodcastArchive.fetchCDX(feedURL: feedURL, maxSnapshots: share,
                                                          alreadyScanned: alreadyScanned) else { continue }
            snapshotsFound += cdx.totalFound
            for snapshot in cdx.snapshots {
                guard budget > 0 else { break }
                budget -= 1
                guard let data = await PodcastArchive.fetchSnapshotData(
                    timestamp: snapshot.timestamp, originalURL: snapshot.originalURL) else { continue }
                snapshotsScanned += 1
                let key = PodcastArchive.snapshotKey(snapshot)
                newlyScanned.append(key)
                alreadyScanned.insert(key)
                discoveredLineage += PodcastArchive.lineageURLs(
                    inFeedData: data, baseURL: snapshot.originalURL)
                let sourceURL = URL(string: snapshot.originalURL) ?? URL(string: feedURL)
                guard let sourceURL, let parsed = try? FeedParser.parse(data: data, sourceURL: sourceURL) else { continue }
                for entry in parsed.entries where !(entry.mediaURL ?? "").isEmpty {
                    collected.append(entry)
                }
            }
        }
        if !newlyScanned.isEmpty {
            PodcastArchiveStatusStore.recordScannedSnapshots(newlyScanned, feedID: feed.id)
        }
        if !discoveredLineage.isEmpty {
            PodcastArchiveStatusStore.recordKnownURLs([feed.url] + discoveredLineage, feedID: feed.id)
        }
        let deduped = Array(PodcastArchive.deduplicate(entries: collected)
            .prefix(PodcastArchive.maxRecoveredEntriesPerRun))
        let added = merge(entries: deduped, into: feed, in: context, recovered: true).added
        try? context.save()
        let errorMessage: String? = snapshotsScanned == 0
            ? "No archived snapshots could be read." : nil
        PodcastArchiveStatusStore.recordRun(feedID: feed.id, recovered: added,
                                            snapshotsScanned: snapshotsScanned,
                                            snapshotsFound: snapshotsFound, error: errorMessage)
        if announceResult {
            if snapshotsScanned == 0 {
                Announcer.announce("No archived snapshot found for \(feedTitle).")
            } else {
                Announcer.announce("Archive recovery for \(feedTitle) added \(added) episodes.")
            }
        }
        return added
    }

    /// Automatic recovery (#8), hooked into refresh: podcast feeds
    /// (any stored episode with media, hosted feeds included when
    /// their feed URL is known) whose cooldown has expired are scanned
    /// quietly, at most a bounded number per refresh. The rest stay
    /// due and are picked up by a later refresh.
    func recoverPodcastArchives(feeds: [Feed], in context: ModelContext) async {
        var scanned = 0
        for feed in feeds {
            guard scanned < PodcastArchive.maxAutomaticFeedsPerRun else { break }
            // This runs in a background task after refresh returns: a
            // feed deleted meanwhile is detached, and reading its
            // articles traps instead of answering.
            guard feed.modelContext != nil else { continue }
            guard feed.articles.contains(where: { $0.hasMedia }) else { continue }
            guard PodcastArchiveStatusStore.isDue(feedID: feed.id) else { continue }
            _ = await recoverArchive(feed: feed, in: context, announceResult: false)
            scanned += 1
        }
    }

    /// Embedded MP3/M4A chapters (#16) for one article, loaded when
    /// playback starts. Explicit sources stay authoritative: an
    /// article with a Podcasting 2.0 chapters URL or any chapters
    /// already is left exactly as it is. Malformed or chapter-free
    /// media adds nothing and says nothing.
    @discardableResult
    func ensureEmbeddedChapters(article: Article, in context: ModelContext) async -> Int {
        guard article.chapters.isEmpty, article.chapterURL == nil,
              let mediaURL = article.mediaURL, !mediaURL.isEmpty else { return 0 }
        let parsed: [ParsedChapter]
        if let local = DownloadService.localURL(for: article) {
            parsed = EmbeddedChapters.localFileChapters(url: local, mediaType: article.mediaType)
        } else {
            parsed = await EmbeddedChapters.fetchEmbeddedChapters(
                mediaURL: mediaURL, mediaType: article.mediaType)
        }
        guard !parsed.isEmpty else { return 0 }
        // Re-check after the await: an explicit chapters load may have
        // landed meanwhile, and it always wins. Capture the plain id:
        // #Predicate cannot read a property off a captured model object.
        let articleID = article.id
        var descriptor = FetchDescriptor<Article>(predicate: #Predicate { $0.id == articleID })
        descriptor.fetchLimit = 1
        guard let current = (try? context.fetch(descriptor))?.first,
              current.chapters.isEmpty, current.chapterURL == nil else { return 0 }
        for item in parsed {
            let title = item.title.isEmpty ? "Chapter" : item.title
            let chapter = Chapter(id: "\(current.id)-ch-\(item.start)", start: item.start,
                                  title: title, href: item.href, article: current)
            current.chapters.append(chapter)
            context.insert(chapter)
        }
        try? context.save()
        Announcer.announce("Found \(parsed.count) embedded chapters for \(current.title).")
        return parsed.count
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

/// What the feed list shows about the whole library: unread and favorite
/// counts, and the categories articles were moved to or labeled with.
/// Read in its own context off the main thread, because it touches every
/// article; done while drawing, it kept a large library from opening.
struct LibrarySummary: Sendable {
    var unreadByFeed: [PersistentIdentifier: Int] = [:]
    var unread = 0
    var favorites = 0
    var articleCategories: Set<String> = []

    static func load(from container: ModelContainer) async -> LibrarySummary {
        await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            var summary = LibrarySummary()
            summary.favorites = (try? context.fetchCount(
                FetchDescriptor<Article>(predicate: #Predicate { $0.isFavorite }))) ?? 0
            // Only the named columns are fetched, never the article text.
            var unread = FetchDescriptor<Article>(predicate: #Predicate { !$0.isRead })
            unread.propertiesToFetch = [\.feed]
            for article in (try? context.fetch(unread)) ?? [] {
                summary.unread += 1
                // Never feed.id: that loads the feed, which traps if a
                // refresh or the user deleted it during this scan.
                if let feed = article.feed?.persistentModelID { summary.unreadByFeed[feed, default: 0] += 1 }
            }
            var filed = FetchDescriptor<Article>()
            filed.propertiesToFetch = [\.movedCategory, \.labels]
            for article in (try? context.fetch(filed)) ?? [] {
                if let moved = article.movedCategory { summary.articleCategories.insert(moved) }
                summary.articleCategories.formUnion(article.labels)
            }
            return summary
        }.value
    }
}
