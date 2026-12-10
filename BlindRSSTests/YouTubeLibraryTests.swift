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
}

