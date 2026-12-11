// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftData
import XCTest

final class YouTubeLibraryTests: XCTestCase {
    private let channelA = "UC" + String(repeating: "a", count: 22)
    private let channelB = "UC" + String(repeating: "b", count: 22)
    private let channelC = "UC" + String(repeating: "c", count: 22)

    override func setUp() {
        super.setUp()
        YouTubeSyncSettings.clearAccountData()
    }

    override func tearDown() {
        YouTubeSyncSettings.clearAccountData()
        super.tearDown()
    }

    // MARK: Fixture parsing

    func testParseSubscribedChannelsFixture() {
        let json = """
        {"contents":[
          {"tileRenderer":{"contentType":"TILE_CONTENT_TYPE_CHANNEL","contentId":"\(channelA)",
            "metadata":{"tileMetadataRenderer":{"title":{"simpleText":"Channel A"}}}}},
          {"tileRenderer":{"contentType":"TILE_CONTENT_TYPE_VIDEO","contentId":"abcdefghijk",
            "metadata":{"tileMetadataRenderer":{"title":{"simpleText":"A Video"}}}}},
          {"tileRenderer":{"contentType":"TILE_CONTENT_TYPE_CHANNEL","contentId":"\(channelB)",
            "metadata":{"tileMetadataRenderer":{"title":{"simpleText":""}}}}},
          {"tileRenderer":{"contentType":"TILE_CONTENT_TYPE_CHANNEL","contentId":"\(channelA)",
            "metadata":{"tileMetadataRenderer":{"title":{"simpleText":"Duplicate Title Ignored"}}}}}
        ]}
        """
        let channels = YouTubeTVAuth.parseSubscribedChannels(Data(json.utf8))
        XCTAssertEqual(channels.map(\.channelID), [channelA, channelB])
        XCTAssertEqual(channels[0].title, "Channel A")
        // A missing title falls back to the id, never an empty row.
        XCTAssertEqual(channels[1].title, channelB)
    }

    func testContinuationTokenFixture() {
        let json = """
        {"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[
          {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"TOK123"}}}}
        ]}}]}
        """
        XCTAssertEqual(YouTubeTVAuth.continuationToken(in: Data(json.utf8)), "TOK123")
        XCTAssertNil(YouTubeTVAuth.continuationToken(in: Data("{}".utf8)))
        XCTAssertNil(YouTubeTVAuth.continuationToken(in: Data("not json".utf8)))
    }

    func testParseUploadsPageFixture() {
        let json = """
        {"contents":[
          {"richItemRenderer":{"content":{"videoRenderer":{
            "videoId":"vid00000001","title":{"runs":[{"text":"Old One"}]},
            "shortBylineText":{"runs":[{"text":"Channel A"}]},
            "publishedTimeText":{"simpleText":"3 years ago"},
            "lengthText":{"simpleText":"10:00"}}}}},
          {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"NEXTPAGE"}}}}
        ]}
        """
        let page = YouTubeLibraryTests.parse(json)
        XCTAssertEqual(page.videos.map(\.videoID), ["vid00000001"])
        XCTAssertEqual(page.videos.first?.title, "Old One")
        XCTAssertEqual(page.videos.first?.publishedText, "3 years ago")
        XCTAssertEqual(page.continuation, "NEXTPAGE")
    }

    private static func parse(_ json: String) -> (videos: [YouTubeService.VideoResult], continuation: String?) {
        YouTubeBackfill.parsePage(Data(json.utf8))
    }

    // MARK: Channel identity and sync planning

    func testChannelIDFromFeedURL() {
        XCTAssertEqual(
            YouTubeLibrarySync.channelID(fromFeedURL: YouTubeLibrarySync.channelFeedURL(channelID: channelA)),
            channelA)
        XCTAssertNil(YouTubeLibrarySync.channelID(fromFeedURL: "https://example.com/feed.xml"))
        XCTAssertNil(YouTubeLibrarySync.channelID(
            fromFeedURL: "https://www.youtube.com/feeds/videos.xml?channel_id=UCshort"))
        XCTAssertNil(YouTubeLibrarySync.channelID(fromFeedURL: YouTubeLibrarySync.recommendationsFeedURL))
    }

    func testPlanNewChannelsSkipsKnownExistingAndDuplicates() {
        let subscribed = [
            YouTubeTVAuth.ChannelRef(channelID: channelA, title: "A"),
            YouTubeTVAuth.ChannelRef(channelID: channelB, title: "B"),
            YouTubeTVAuth.ChannelRef(channelID: channelC, title: "C"),
            YouTubeTVAuth.ChannelRef(channelID: channelC, title: "C again"),
        ]
        let planned = YouTubeLibrarySync.planNewChannels(
            subscribed: subscribed, known: [channelA], existing: [channelB])
        XCTAssertEqual(planned.map(\.channelID), [channelC])
    }

    func testBackfillChannelIDFromUploadsPlaylistFeed() {
        let playlistID = "UU" + String(channelA.dropFirst(2))
        let feedURL = "https://www.youtube.com/feeds/videos.xml?playlist_id=\(playlistID)"
        XCTAssertEqual(YouTubeBackfill.channelID(fromFeedURL: feedURL), channelA)
        XCTAssertEqual(YouTubeBackfill.uploadsPlaylistID(channelID: channelA), playlistID)
        XCTAssertNil(YouTubeBackfill.uploadsPlaylistID(channelID: "UCshort"))
    }

    // MARK: Settings

    func testSyncSettingsDueAndClear() {
        XCTAssertFalse(YouTubeSyncSettings.isDue())
        YouTubeSyncSettings.isEnabled = true
        XCTAssertTrue(YouTubeSyncSettings.isDue())
        YouTubeSyncSettings.recordSuccess("ok", at: Date())
        XCTAssertFalse(YouTubeSyncSettings.isDue())
        let longAgo = Date().addingTimeInterval(-(YouTubeSyncSettings.intervalSeconds + 1))
        YouTubeSyncSettings.recordSuccess("ok", at: longAgo)
        XCTAssertTrue(YouTubeSyncSettings.isDue())

        YouTubeSyncSettings.category = "Video / YouTube"
        XCTAssertEqual(YouTubeSyncSettings.category, "Video / YouTube")
        YouTubeSyncSettings.knownChannelIDs = [channelA]
        YouTubeSyncSettings.clearAccountData()
        XCTAssertFalse(YouTubeSyncSettings.isEnabled)
        XCTAssertEqual(YouTubeSyncSettings.category, YouTubeSyncSettings.defaultCategory)
        XCTAssertTrue(YouTubeSyncSettings.knownChannelIDs.isEmpty)
        XCTAssertNil(YouTubeSyncSettings.lastSyncAt)
        XCTAssertTrue(YouTubeSyncSettings.lastStatus.isEmpty)
    }

    // MARK: Recommendations merge

    @MainActor
    private func makeContainer() throws -> ModelContainer {
        try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                           DeletedArticle.self, FilterRule.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func video(_ id: String, title: String? = nil) -> YouTubeService.VideoResult {
        YouTubeService.VideoResult(videoID: id, title: title ?? "Video \(id)",
                                   channel: "Channel A", durationText: "10:00",
                                   publishedText: "2 days ago")
    }

    @MainActor
    func testRecommendationsMergePreservesStatePrunesAndRespectsTombstones() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let feed = YouTubeLibrarySync.ensureRecommendationsFeed(in: context)

        let first = YouTubeLibrarySync.mergeRecommendations(
            videos: [video("aaaaaaaaaaa"), video("bbbbbbbbbbb")], into: feed, in: context)
        XCTAssertEqual(first.added, 2)
        try context.save()
        let readOne = try XCTUnwrap(feed.articles.first { $0.id.hasSuffix("yt:video:aaaaaaaaaaa") })
        readOne.isRead = true
        let favoriteTwo = try XCTUnwrap(feed.articles.first { $0.id.hasSuffix("yt:video:bbbbbbbbbbb") })
        favoriteTwo.isFavorite = true
        try context.save()

        // Second page: aaa still recommended (renamed), bbb gone
        // but favorited, ccc new. State survives; bbb is kept.
        let second = YouTubeLibrarySync.mergeRecommendations(
            videos: [video("aaaaaaaaaaa", title: "Renamed"), video("ccccccccccc")],
            into: feed, in: context)
        XCTAssertEqual(second.added, 1)
        XCTAssertEqual(second.pruned, 0)
        try context.save()
        XCTAssertTrue(readOne.isRead)
        XCTAssertEqual(readOne.title, "Renamed")
        XCTAssertTrue(feed.articles.contains { $0.id.hasSuffix("yt:video:bbbbbbbbbbb") })

        // Permanently deleted through the normal path: the
        // tombstone stops the next merge from resurrecting it.
        let previousBehavior = UserDefaults.standard.string(forKey: "deleteBehavior")
        UserDefaults.standard.set("deleted", forKey: "deleteBehavior")
        defer {
            if let previousBehavior {
                UserDefaults.standard.set(previousBehavior, forKey: "deleteBehavior")
            } else {
                UserDefaults.standard.removeObject(forKey: "deleteBehavior")
            }
        }
        LibraryStore().deleteArticle(readOne, in: context)
        let third = YouTubeLibrarySync.mergeRecommendations(
            videos: [video("aaaaaaaaaaa"), video("ccccccccccc")], into: feed, in: context)
        XCTAssertEqual(third.added, 0)
        XCTAssertFalse(feed.articles.contains { $0.id.hasSuffix("yt:video:aaaaaaaaaaa") })
    }

    @MainActor
    func testRecommendationsPruneDropsStaleUnfavoriteRows() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let feed = YouTubeLibrarySync.ensureRecommendationsFeed(in: context)
        YouTubeLibrarySync.mergeRecommendations(
            videos: [video("aaaaaaaaaaa")], into: feed, in: context)
        try context.save()
        let result = YouTubeLibrarySync.mergeRecommendations(
            videos: [video("bbbbbbbbbbb")], into: feed, in: context)
        XCTAssertEqual(result.pruned, 1)
        XCTAssertEqual(feed.articles.map(\.id),
                       ["\(YouTubeLibrarySync.recommendationsFeedID):yt:video:bbbbbbbbbbb"])
    }

    @MainActor
    func testSignOutCleanupRemovesRecommendationsFeedKeepsChannelFeeds() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let feed = YouTubeLibrarySync.ensureRecommendationsFeed(in: context)
        YouTubeLibrarySync.mergeRecommendations(
            videos: [video("aaaaaaaaaaa")], into: feed, in: context)
        let channelFeed = Feed(id: YouTubeLibrarySync.channelFeedURL(channelID: channelA),
                               url: YouTubeLibrarySync.channelFeedURL(channelID: channelA),
                               title: "Channel A", category: "Video / YouTube")
        context.insert(channelFeed)
        try context.save()

        YouTubeSyncSettings.isEnabled = true
        YouTubeSyncSettings.category = "Video / YouTube"
        YouTubeSyncSettings.knownChannelIDs = [channelA]
        YouTubeSyncSettings.recordSuccess("synced")

        YouTubeLibrarySync.removeAccountData(in: context)

        let remaining = try context.fetch(FetchDescriptor<Feed>())
        XCTAssertEqual(remaining.map(\.id), [channelFeed.id])
        XCTAssertFalse(YouTubeSyncSettings.isEnabled)
        XCTAssertTrue(YouTubeSyncSettings.knownChannelIDs.isEmpty)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Article>()).count, 0)
    }

    @MainActor
    func testSyncNowSignedOutChangesNothing() async throws {
        try XCTSkipUnless(!YouTubeAccount.shared.isSignedIn, "requires a signed-out test account")
        let container = try makeContainer()
        let context = container.mainContext
        let feed = Feed(id: "https://example.com/feed", url: "https://example.com/feed", title: "Kept")
        context.insert(feed)
        try context.save()

        let outcome = await YouTubeLibrarySync.syncNow(in: context, quiet: true)
        XCTAssertFalse(outcome.succeeded)
        XCTAssertEqual(outcome.addedChannels, 0)
        let remaining = try context.fetch(FetchDescriptor<Feed>())
        XCTAssertEqual(remaining.map(\.id), [feed.id])
    }

    // MARK: Backfill (#17)

    func testBackfillDateParsing() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(YouTubeBackfill.date(fromPublishedText: "3 days ago", now: now),
                       now.addingTimeInterval(-3 * 86_400))
        XCTAssertEqual(YouTubeBackfill.date(fromPublishedText: "Streamed 2 years ago", now: now),
                       now.addingTimeInterval(-2 * 31_536_000))
        XCTAssertNil(YouTubeBackfill.date(fromPublishedText: "Jan 3, 2020", now: now))
        XCTAssertNil(YouTubeBackfill.date(fromPublishedText: "", now: now))
    }

    func testBackfillNewVideosDedupesCapsAndKeepsOrder() {
        let many = (0..<600).map { video(String(format: "vid%08d", $0)) }
        let capped = YouTubeBackfill.newVideos(many, existingVideoIDs: [])
        XCTAssertEqual(capped.count, YouTubeBackfill.maxItemsPerRun)
        XCTAssertEqual(capped.first?.videoID, "vid00000000")

        let withExisting = YouTubeBackfill.newVideos(
            [video("vid00000000"), video("vid00000001"), video("vid00000001")],
            existingVideoIDs: ["vid00000000"])
        XCTAssertEqual(withExisting.map(\.videoID), ["vid00000001"])
    }

    @MainActor
    func testBackfillInsertHistoryIsReadQuietAndTombstoneSafe() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let feedURL = YouTubeLibrarySync.channelFeedURL(channelID: channelA)
        let feed = Feed(id: feedURL, url: feedURL, title: "Channel A")
        context.insert(feed)
        // One recent video already in the feed, unread: backfill
        // must keep that read state and not duplicate it.
        let recent = Article(id: "\(feedURL):yt:video:vid00000001", title: "Recent",
                             url: "https://www.youtube.com/watch?v=vid00000001", content: "",
                             author: "Channel A", feed: feed)
        feed.articles.append(recent)
        context.insert(recent)
        // One tombstoned video: deleted earlier, must stay gone.
        let gone = Article(id: "\(feedURL):yt:video:vid00000002", title: "Gone",
                           url: "https://www.youtube.com/watch?v=vid00000002", content: "",
                           author: "Channel A", feed: feed)
        feed.articles.append(gone)
        context.insert(gone)
        context.insert(DeletedArticle(feedID: feedURL, article: gone))
        context.delete(gone)
        feed.articles.removeAll { $0.id == gone.id }
        try context.save()

        let added = YouTubeBackfill.insertHistory(
            videos: [video("vid00000001"), video("vid00000002"), video("vid00000003")],
            into: feed, in: context)
        XCTAssertEqual(added, 1)
        try context.save()
        XCTAssertFalse(recent.isRead)
        let inserted = try XCTUnwrap(feed.articles.first { $0.id.hasSuffix("yt:video:vid00000003") })
        XCTAssertTrue(inserted.isRead)
        XCTAssertEqual(feed.articles.count, 2)

        // A second pass over the same batch adds nothing.
        XCTAssertEqual(YouTubeBackfill.insertHistory(
            videos: [video("vid00000003")], into: feed, in: context), 0)
    }

    @MainActor
    func testBackfillRejectsNonYouTubeFeedWithoutChanges() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let feed = Feed(id: "https://example.com/feed", url: "https://example.com/feed", title: "Blog")
        context.insert(feed)
        try context.save()
        let outcome = await YouTubeBackfill.backfill(feed: feed, in: context, quiet: true)
        XCTAssertFalse(outcome.succeeded)
        XCTAssertEqual(outcome.added, 0)
        XCTAssertEqual(feed.articles.count, 0)
        XCTAssertFalse(YouTubeBackfill.status(feedID: feed.id).isEmpty)
    }

    // MARK: Audit 3300 findings 2-5

    /// Finding 4: one exact channel-id validation everywhere,
    /// and an exact host check (no substring look-alikes).
    func testChannelIDValidationUnifiedAndExactHost() {
        XCTAssertTrue(YouTubeTVAuth.isValidChannelID(channelA))
        XCTAssertFalse(YouTubeTVAuth.isValidChannelID("UC" + String(repeating: "a", count: 21)))
        XCTAssertFalse(YouTubeTVAuth.isValidChannelID("UC" + String(repeating: "a", count: 23)))
        XCTAssertFalse(YouTubeTVAuth.isValidChannelID("UC" + String(repeating: "a", count: 21) + "!"))
        XCTAssertFalse(YouTubeTVAuth.isValidChannelID("UU" + String(repeating: "a", count: 22)))
        // Parsing rejects the malformed id the old >10 rule took.
        let json = """
        {"contents":[
          {"tileRenderer":{"contentType":"TILE_CONTENT_TYPE_CHANNEL","contentId":"UCaaaaaaaaa",
            "metadata":{"tileMetadataRenderer":{"title":{"simpleText":"Short"}}}}},
          {"tileRenderer":{"contentType":"TILE_CONTENT_TYPE_CHANNEL","contentId":"\(channelA)",
            "metadata":{"tileMetadataRenderer":{"title":{"simpleText":"Channel A"}}}}}
        ]}
        """
        XCTAssertEqual(YouTubeTVAuth.parseSubscribedChannels(Data(json.utf8)).map(\.channelID), [channelA])
        // Look-alike hosts never read as YouTube channel feeds.
        for host in ["youtube.com.evil.example", "notyoutube.com", "evil-youtube.com"] {
            let url = "https://\(host)/feeds/videos.xml?channel_id=\(channelA)"
            XCTAssertNil(YouTubeLibrarySync.channelID(fromFeedURL: url), host)
            XCTAssertFalse(YouTubeLibrarySync.isExactYouTubeHost(host), host)
        }
        XCTAssertTrue(YouTubeLibrarySync.isExactYouTubeHost("www.youtube.com"))
        XCTAssertTrue(YouTubeLibrarySync.isExactYouTubeHost("youtube.com"))
        XCTAssertNil(YouTubeBackfill.uploadsPlaylistID(channelID: "UC" + String(repeating: "a", count: 21) + "!"))
    }

    /// Finding 2: a failed attempt backs off for the full
    /// interval instead of being due again immediately.
    func testSyncSettingsFailureBackoff() {
        YouTubeSyncSettings.isEnabled = true
        // A whole second, not Date(): the stamp round-trips through
        // UserDefaults as a Double of seconds since 1970, and that
        // conversion loses sub-microsecond precision against Date's
        // 2001 reference, so exact equality with a live clock date
        // fails about half the time.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        YouTubeSyncSettings.recordFailure("boom", at: now)
        XCTAssertEqual(YouTubeSyncSettings.lastAttemptAt, now)
        XCTAssertFalse(YouTubeSyncSettings.isDue(now: now))
        XCTAssertFalse(YouTubeSyncSettings.isDue(now: now.addingTimeInterval(YouTubeSyncSettings.intervalSeconds - 1)))
        XCTAssertTrue(YouTubeSyncSettings.isDue(now: now.addingTimeInterval(YouTubeSyncSettings.intervalSeconds + 1)))
        YouTubeSyncSettings.recordSuccess("ok", at: now)
        XCTAssertNil(YouTubeSyncSettings.lastAttemptAt, "success clears the failure stamp")
        XCTAssertFalse(YouTubeSyncSettings.isDue(now: now))
        YouTubeSyncSettings.rememberReadRecommendationIDs(["vid00000001"])
        YouTubeSyncSettings.clearAccountData()
        XCTAssertNil(YouTubeSyncSettings.lastAttemptAt)
        XCTAssertTrue(YouTubeSyncSettings.rememberedReadRecommendationIDs.isEmpty)
    }

    func testRememberedReadIDsAreBounded() {
        let ids = (0..<600).map { String(format: "vid%08d", $0) }
        YouTubeSyncSettings.rememberedReadRecommendationIDs = ids
        let stored = YouTubeSyncSettings.rememberedReadRecommendationIDs
        XCTAssertEqual(stored.count, YouTubeSyncSettings.maxRememberedReadIDs)
        XCTAssertEqual(stored.first, "vid00000100")
        XCTAssertEqual(stored.last, "vid00000599")
    }

    /// Finding 3: read recommendations survive leaving the
    /// current page (retained read rows), and a read id pruned
    /// past the retention cap returns read when recommended again.
    @MainActor
    func testRecommendationsReadPersistsAcrossSnapshots() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let feed = YouTubeLibrarySync.ensureRecommendationsFeed(in: context)
        YouTubeLibrarySync.mergeRecommendations(
            videos: [video("aaaaaaaaaaa"), video("bbbbbbbbbbb")], into: feed, in: context)
        try context.save()
        for article in feed.articles { article.isRead = true }
        try context.save()

        // Both leave the page: retained as read rows, none pruned.
        let second = YouTubeLibrarySync.mergeRecommendations(
            videos: [video("ccccccccccc")], into: feed, in: context)
        XCTAssertEqual(second.pruned, 0)
        XCTAssertTrue(feed.articles.contains { $0.id.hasSuffix("yt:video:aaaaaaaaaaa") && $0.isRead })

        // With a retention cap of 1, the older read row prunes
        // into the bounded remembered set...
        let third = YouTubeLibrarySync.mergeRecommendations(
            videos: [video("ddddddddddd")], into: feed, in: context, maxRetainedRead: 1)
        // The unread ccc prunes as before and the older read row
        // prunes past the retention cap of 1 (aaa retained).
        XCTAssertEqual(third.pruned, 2)
        XCTAssertTrue(YouTubeSyncSettings.rememberedReadRecommendationIDs.contains("bbbbbbbbbbb"))
        try context.save()

        // ...and returns read when recommended again.
        YouTubeLibrarySync.mergeRecommendations(
            videos: [video("bbbbbbbbbbb")], into: feed, in: context, maxRetainedRead: 1)
        let revived = try XCTUnwrap(feed.articles.first { $0.id.hasSuffix("yt:video:bbbbbbbbbbb") })
        XCTAssertTrue(revived.isRead, "remembered read state survives pruning")
    }

    /// Finding 5 (cap): more new channels than one sync may add
    /// is reported as incomplete with a named remainder.
    func testSyncOutcomeMessageCapIsHonest() {
        let capped = YouTubeLibrarySync.syncOutcomeMessage(
            added: 100, failed: 0, remaining: 25, recommendationsAdded: 3,
            recommendationsMessage: "", category: "YouTube")
        XCTAssertFalse(capped.succeeded)
        XCTAssertTrue(capped.message.hasPrefix("YouTube sync incomplete."))
        XCTAssertTrue(capped.message.contains("25 more channels remain"))
        XCTAssertTrue(capped.message.contains("next YouTube sync"))

        let done = YouTubeLibrarySync.syncOutcomeMessage(
            added: 2, failed: 0, remaining: 0, recommendationsAdded: 1,
            recommendationsMessage: "", category: "YouTube")
        XCTAssertTrue(done.succeeded)
        XCTAssertTrue(done.message.hasPrefix("YouTube sync complete."))
    }

    /// Finding 1: the quiet local-only add never routes to a
    /// signed-in hosted provider and lands as an ordinary feed.
    @MainActor
    func testLocalOnlyQuietAddBypassesHostedProvider() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        FakeProviderProtocol.reset()
        defer { FakeProviderProtocol.reset() }
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel><title>Channel A</title><link>https://www.youtube.com</link>
        <item><title>Video One</title><link>https://www.youtube.com/watch?v=aaaaaaaaaaa</link>
        <guid>yt:video:aaaaaaaaaaa</guid></item></channel></rss>
        """
        FakeProviderProtocol.handler = { request, _ in
            if request.url?.host == "rss.example.com" {
                return (500, Data("hosted must not be called".utf8))
            }
            return (200, Data(xml.utf8))
        }
        let config = HostedConfig(kind: .miniflux, baseURL: "https://rss.example.com",
                                  username: "", token: "tok")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeProviderProtocol.self]
        let store = LibraryStore(session: URLSession(configuration: configuration),
                                 hostedConfig: { config })
        let feedURL = YouTubeLibrarySync.channelFeedURL(channelID: channelA)
        let feed = try await store.addFeed(urlString: feedURL, category: "YouTube",
                                           quiet: true, localOnly: true, in: context)
        XCTAssertEqual(feed.id, feedURL)
        XCTAssertFalse(feed.isHosted, "synced channel feeds stay local even when signed in hosted")
        XCTAssertEqual(feed.category, "YouTube")
        XCTAssertEqual(feed.articles.count, 1)
        XCTAssertFalse(FakeProviderProtocol.recorded.contains {
            $0.request.url?.host == "rss.example.com"
        }, "no request reached the hosted provider")
        // Re-adding quietly reuses the local feed without error.
        let again = try await store.addFeed(urlString: feedURL, category: "YouTube",
                                            quiet: true, localOnly: true, in: context)
        XCTAssertEqual(again.id, feedURL)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Feed>()), 1)
    }
}

