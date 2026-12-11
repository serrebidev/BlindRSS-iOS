// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftData
import XCTest


final class FeedParserTests: XCTestCase {
    func testRSS20ParsesChannelItemsAndEnclosure() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel>
        <title>Example Podcast</title><link>https://example.com</link><language>en-us</language>
        <item><title>Episode One</title><link>https://example.com/1</link>
        <guid>ep-1</guid><pubDate>Mon, 20 Oct 2026 07:00:00 GMT</pubDate>
        <author>host@example.com (Host)</author>
        <description>First episode notes</description>
        <enclosure url="https://example.com/ep1.mp3" type="audio/mpeg" length="123"/>
        </item></channel></rss>
        """
        let feed = try FeedParser.parse(data: Data(xml.utf8), sourceURL: URL(string: "https://example.com/feed.xml")!)
        XCTAssertEqual(feed.title, "Example Podcast")
        XCTAssertEqual(feed.language, "en-us")
        XCTAssertEqual(feed.entries.count, 1)
        XCTAssertEqual(feed.entries[0].guid, "ep-1")
        XCTAssertEqual(feed.entries[0].mediaURL, "https://example.com/ep1.mp3")
        XCTAssertEqual(feed.entries[0].mediaType, "audio/mpeg")
        XCTAssertNotNil(feed.entries[0].date)
    }

    func testAtomParsesEntriesAndAlternateLink() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
        <title>Atom Blog</title><link href="https://blog.example.com"/>
        <entry><title>Hello</title><id>post-1</id>
        <link rel="alternate" href="https://blog.example.com/hello"/>
        <published>2026-10-20T07:00:00Z</published>
        <summary>Summary text</summary></entry></feed>
        """
        let feed = try FeedParser.parse(data: Data(xml.utf8), sourceURL: URL(string: "https://blog.example.com/feed")!)
        XCTAssertEqual(feed.title, "Atom Blog")
        XCTAssertEqual(feed.entries.first?.link, "https://blog.example.com/hello")
        XCTAssertEqual(feed.entries.first?.guid, "post-1")
    }

    func testJSONFeedParsesAttachments() throws {
        let json = """
        {"version":"https://jsonfeed.org/version/1.1","title":"JSON Show",
         "items":[{"id":"j1","url":"https://example.com/j1","title":"Json Ep",
                   "content_text":"notes","date_published":"2026-10-20T07:00:00Z",
                   "attachments":[{"url":"https://example.com/j1.mp3","mime_type":"audio/mpeg"}]}]}
        """
        let feed = try FeedParser.parse(data: Data(json.utf8), sourceURL: URL(string: "https://example.com/feed.json")!)
        XCTAssertEqual(feed.title, "JSON Show")
        XCTAssertEqual(feed.entries.first?.mediaURL, "https://example.com/j1.mp3")
    }

    func testNotAFeedThrows() {
        XCTAssertThrowsError(try FeedParser.parse(data: Data("<html><body>no</body></html>".utf8),
                                                  sourceURL: URL(string: "https://example.com")!))
    }
}

final class PodcastServiceTests: XCTestCase {
    func testChaptersJSONParsesAndSorts() throws {
        let json = #"{"version":"1.2.0","chapters":[{"startTime":120,"title":"Second"},{"startTime":0,"title":"First","url":"https://example.com"}]}"#
        let chapters = try PodcastService.parseChaptersJSON(data: Data(json.utf8))
        XCTAssertEqual(chapters.map(\.title), ["First", "Second"])
        XCTAssertEqual(chapters[0].href, "https://example.com")
    }

    func testResumePositionBacksUpTenSeconds() {
        XCTAssertEqual(PodcastService.resumePosition(saved: 600, duration: 3600), 590)
        XCTAssertEqual(PodcastService.resumePosition(saved: 15, duration: 3600), 5)
    }

    func testResumePositionRestartsNearEnd() {
        // Within the last 60 seconds counts as finished (desktop threshold).
        XCTAssertEqual(PodcastService.resumePosition(saved: 3590, duration: 3600), 0)
        XCTAssertEqual(PodcastService.resumePosition(saved: nil, duration: 3600), 0)
    }

    func testSearchJSONFiltersMissingFeedURLs() throws {
        let json = #"{"results":[{"collectionId":1,"collectionName":"Show","feedUrl":"https://example.com/feed"},{"collectionId":2,"collectionName":"NoFeed"}]}"#
        let results = try PodcastService.parseSearchJSON(data: Data(json.utf8))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].title, "Show")
    }

    func testInlinePodcastChaptersFromFeed() throws {
        let xml = """
        <rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0"><channel>
        <title>Show</title>
        <item><title>Ep</title><guid>e1</guid>
        <enclosure url="https://example.com/e.mp3" type="audio/mpeg"/>
        <podcast:chapters url="https://example.com/chapters.json" type="application/json+chapters"/>
        <podcast:chapter start="0" title="Intro"/><podcast:chapter start="1:30" title="Main"/>
        </item></channel></rss>
        """
        let feed = try FeedParser.parse(data: Data(xml.utf8), sourceURL: URL(string: "https://example.com/feed")!)
        XCTAssertEqual(feed.entries[0].chapterURL, "https://example.com/chapters.json")
        XCTAssertEqual(feed.entries[0].inlineChapters.count, 2)
        XCTAssertEqual(feed.entries[0].inlineChapters[1].start, 90)
    }

    func testGPodderJSONParses() throws {
        let json = #"[{"title":"Show","url":"https://example.com/feed","website":"https://example.com"}]"#
        let results = try PodcastService.parseGPodderJSON(data: Data(json.utf8))
        XCTAssertEqual(results.first?.title, "Show")
        XCTAssertEqual(results.first?.id, "https://example.com/feed")
    }

    func testLooksLikeURL() {
        XCTAssertTrue(PodcastService.looksLikeURL("https://example.com/blog"))
        XCTAssertTrue(PodcastService.looksLikeURL("example.com"))
        XCTAssertFalse(PodcastService.looksLikeURL("daily tech podcast"))
        XCTAssertFalse(PodcastService.looksLikeURL("news"))
    }

    func testTimestampParsing() {
        XCTAssertEqual(FeedParser.parseTimestamp("90"), 90)
        XCTAssertEqual(FeedParser.parseTimestamp("1:30"), 90)
        XCTAssertEqual(FeedParser.parseTimestamp("1:02:30"), 3750)
        XCTAssertNil(FeedParser.parseTimestamp("soon"))
    }

    /// Shared formatters must keep every supported format working.
    func testDateParsingFormats() {
        let expected = Date(timeIntervalSince1970: 1_792_479_600) // 2026-10-20 07:00:00 UTC
        XCTAssertEqual(FeedParser.parseDate("Tue, 20 Oct 2026 07:00:00 +0000"), expected)
        XCTAssertEqual(FeedParser.parseDate("Tue, 20 Oct 2026 07:00:00 GMT"), expected)
        XCTAssertEqual(FeedParser.parseDate("2026-10-20T07:00:00Z"), expected)
        XCTAssertEqual(FeedParser.parseDate("2026-10-20T00:00:00-07:00"), expected)
        XCTAssertEqual(FeedParser.parseDate("2026-10-20T07:00:00.000Z"), expected)
        XCTAssertNil(FeedParser.parseDate("not a date"))
        XCTAssertNil(FeedParser.parseDate(" "))
    }
}

final class HostedSyncTests: XCTestCase {
    @MainActor
    func testResubscribeMovesExistingFeedToPodcasts() async throws {
        let container = try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let url = "https://anchor.fm/s/11ae68f00/podcast/rss"
        let feed = Feed(id: url, url: url, title: "Good Vibes", category: "Old")
        context.insert(feed)
        try context.save()

        let result = try await LibraryStore().addFeed(urlString: url, category: "Podcasts", in: context)
        XCTAssertEqual(result.id, feed.id)
        XCTAssertEqual(result.category, "Podcasts")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Feed>()), 1)
        _ = try await LibraryStore().addFeed(urlString: url, in: context)
        XCTAssertEqual(feed.category, "Podcasts")
    }

    func testNormalizedBaseURLAddsScheme() {
        XCTAssertEqual(HostedSync.normalizedBaseURL("rss.example.com"), "https://rss.example.com")
        XCTAssertEqual(HostedSync.normalizedBaseURL("https://rss.example.com/"), "https://rss.example.com")
        XCTAssertEqual(HostedSync.normalizedBaseURL(" http://rss.example.com "), "http://rss.example.com")
    }

    /// A credential only ever goes to a secure, pinned base (#13).
    func testHostedCredentialBaseURL() {
        XCTAssertEqual(HostedSync.secureBaseURL("rss.example.com"), "https://rss.example.com")
        XCTAssertEqual(HostedSync.secureBaseURL("https://rss.example.com/miniflux/"),
                       "https://rss.example.com/miniflux")
        XCTAssertNil(HostedSync.secureBaseURL("http://rss.example.com"))
        XCTAssertNil(HostedSync.secureBaseURL("https://user:secret@rss.example.com"))
        XCTAssertNil(HostedSync.secureBaseURL(""))
        // A stale or typed host never redirects a hosted service's token.
        let stale = HostedConfig(kind: .inoreader, baseURL: "https://bazqux.com",
                                 username: "", token: "t")
        XCTAssertEqual(HostedSync.requestBaseURL(for: stale), "https://www.inoreader.com")
        let selfHosted = HostedConfig(kind: .miniflux, baseURL: "rss.example.com",
                                      username: "", token: "t")
        XCTAssertEqual(HostedSync.requestBaseURL(for: selfHosted), "https://rss.example.com")
        let clearText = HostedConfig(kind: .miniflux, baseURL: "http://rss.example.com",
                                     username: "", token: "t")
        XCTAssertNil(HostedSync.requestBaseURL(for: clearText))
    }

    /// ClientLogin is pinned per service and only for the two
    /// credential providers (#13); forms match the desktop providers.
    func testClientLoginEndpointsAndForms() {
        XCTAssertEqual(HostedSync.clientLoginURL(for: .theOldReader)?.absoluteString,
                       "https://theoldreader.com/accounts/ClientLogin")
        XCTAssertEqual(HostedSync.clientLoginURL(for: .bazqux)?.absoluteString,
                       "https://www.bazqux.com/accounts/ClientLogin")
        XCTAssertNil(HostedSync.clientLoginURL(for: .miniflux))
        XCTAssertNil(HostedSync.clientLoginURL(for: .inoreader))
        let oldReader = HostedSync.clientLoginForm(kind: .theOldReader,
                                                   email: "a@example.com", password: "p")
        XCTAssertEqual(oldReader?["client"], "BlindRSS")
        XCTAssertEqual(oldReader?["accountType"], "HOSTED_OR_GOOGLE")
        XCTAssertEqual(oldReader?["service"], "reader")
        let bazqux = HostedSync.clientLoginForm(kind: .bazqux,
                                                email: "a@example.com", password: "p")
        XCTAssertEqual(bazqux?["Email"], "a@example.com")
        XCTAssertNil(bazqux?["accountType"])
        XCTAssertNil(HostedSync.clientLoginForm(kind: .inoreader, email: "a", password: "p"))
        // A password with form metacharacters must survive intact.
        let body = String(data: HostedSync.formURLEncoded(["Passwd": "a&b=c+d e@f"]), encoding: .utf8)
        XCTAssertEqual(body, "Passwd=a%26b%3Dc%2Bd%20e%40f")
    }

    func testClientLoginTokenParsing() {
        XCTAssertEqual(HostedSync.parseClientLoginToken(Data("SID=x\nLSID=y\nAuth=tok123\n".utf8)), "tok123")
        XCTAssertEqual(HostedSync.parseClientLoginToken(Data(#"{"Auth":"jsontok"}"#.utf8)), "jsontok")
        XCTAssertNil(HostedSync.parseClientLoginToken(Data("Error=BadAuthentication\n".utf8)))
        XCTAssertNil(HostedSync.parseClientLoginToken(Data("Error=BadAuthentication\nAuth=tok\n".utf8)))
        XCTAssertNil(HostedSync.parseClientLoginToken(Data(#"{"Error":"BadAuthentication"}"#.utf8)))
        XCTAssertNil(HostedSync.parseClientLoginToken(Data("Auth=\n".utf8)))
        XCTAssertNil(HostedSync.parseClientLoginToken(Data("".utf8)))
    }

    /// Fake provider responses (#13): no real account, no network.
    @MainActor
    func testCredentialLoginWithFakeResponses() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeProviderProtocol.self]
        let hosted = HostedSync(session: URLSession(configuration: configuration))

        FakeProviderProtocol.status = 200
        FakeProviderProtocol.body = Data("SID=x\nAuth=faketoken\n".utf8)
        let token = try await hosted.loginWithCredentials(
            kind: .theOldReader, email: " a@example.com ", password: "a&b")
        XCTAssertEqual(token, "faketoken")
        XCTAssertEqual(FakeProviderProtocol.lastRequest?.url?.absoluteString,
                       "https://theoldreader.com/accounts/ClientLogin")
        XCTAssertEqual(FakeProviderProtocol.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(FakeProviderProtocol.lastRequest?.value(forHTTPHeaderField: "Content-Type"),
                       "application/x-www-form-urlencoded")
        XCTAssertNil(FakeProviderProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization"))
        let sent = String(data: FakeProviderProtocol.lastBody, encoding: .utf8) ?? ""
        XCTAssertTrue(sent.contains("Email=a%40example.com"), sent)
        XCTAssertTrue(sent.contains("Passwd=a%26b"), sent)

        FakeProviderProtocol.status = 401
        FakeProviderProtocol.body = Data("Error=BadAuthentication\n".utf8)
        do {
            _ = try await hosted.loginWithCredentials(kind: .bazqux, email: "a@example.com", password: "wrong")
            XCTFail("a rejected password must throw")
        } catch let error as HostedLoginError {
            XCTAssertTrue((error.errorDescription ?? "").contains("BazQux rejected"))
            XCTAssertFalse((error.errorDescription ?? "").contains("wrong"))
        }

        FakeProviderProtocol.status = 200
        FakeProviderProtocol.body = Data("Error=BadAuthentication\n".utf8)
        do {
            _ = try await hosted.loginWithCredentials(kind: .bazqux, email: "a@example.com", password: "wrong")
            XCTFail("a 200 without a token must throw")
        } catch is HostedLoginError {}

        do {
            _ = try await hosted.loginWithCredentials(kind: .inoreader, email: "a@example.com", password: "p")
            XCTFail("Inoreader is OAuth, not ClientLogin")
        } catch is HostedLoginError {}
    }


    // MARK: Hosted read and favorite sync (#7)

    @MainActor
    private func fakeHostedSync() -> HostedSync {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeProviderProtocol.self]
        return HostedSync(session: URLSession(configuration: configuration))
    }

    /// Both directions for Miniflux: a pending local read survives a
    /// refresh that still says unread (the write failed), the server
    /// wins every field that is not pending, and the retry sends the
    /// desktop provider's exact batches and bookmark toggle.
    @MainActor
    func testMinifluxReadFavoriteSyncBothDirections() async throws {
        let container = try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                                           DeletedArticle.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let feed = Feed(id: "miniflux:1", url: "https://x.example/feed", title: "F")
        context.insert(feed)
        let pending = Article(id: "miniflux:11", title: "A", url: "https://x.example/11",
                              content: "", isRead: true, isFavorite: false, feed: feed)
        pending.pendingHostedRead = true
        let stale = Article(id: "miniflux:12", title: "B", url: "https://x.example/12",
                            content: "", isRead: true, isFavorite: true, feed: feed)
        feed.articles.append(contentsOf: [pending, stale])
        context.insert(pending)
        context.insert(stale)
        try context.save()

        let entry: @Sendable (Int, String, Bool) -> String = { id, status, starred in
            #"{"id":\#(id),"feed_id":1,"title":"T\#(id)","url":"https://x.example/\#(id)","content":"","published_at":"2026-12-10T00:00:00Z","author":"","status":"\#(status)","starred":\#(starred),"enclosures":[]}"#
        }
        var writesFail = true
        FakeProviderProtocol.reset()
        defer { FakeProviderProtocol.reset() }
        FakeProviderProtocol.handler = { request, _ in
            let path = request.url?.path ?? ""
            if request.httpMethod == "PUT" {
                return writesFail ? (500, Data()) : (204, Data())
            }
            if path == "/v1/feeds" {
                return (200, Data(#"[{"id":1,"title":"F","site_url":null,"feed_url":"https://x.example/feed","category":null}]"#.utf8))
            }
            if path == "/v1/entries/11" { return (200, Data(entry(11, "read", true).utf8)) }
            if path == "/v1/entries/12" { return (200, Data(entry(12, "unread", true).utf8)) }
            // Server: 11 unread but starred, 12 unread and unstarred, 13 new.
            let page = #"{"entries":[\#(entry(11, "unread", true)),\#(entry(12, "unread", false)),\#(entry(13, "read", true))]}"#
            return (200, Data(page.utf8))
        }
        let config = HostedConfig(kind: .miniflux, baseURL: "https://rss.example.com",
                                  username: "", token: "tok")
        let hosted = fakeHostedSync()
        let added = try await hosted.sync(config: config, in: context)
        XCTAssertEqual(added, 1)
        // The failed write stays queued and refresh did not clobber it,
        // while the unpending favorite took the server's value.
        XCTAssertTrue(pending.isRead)
        XCTAssertEqual(pending.pendingHostedRead, true)
        XCTAssertTrue(pending.isFavorite)
        // No pending change: the server wins both fields.
        XCTAssertFalse(stale.isRead)
        XCTAssertFalse(stale.isFavorite)

        // Retry: read batch, a favorite the server has not caught up
        // with (toggle sent), and one it already has (no toggle).
        writesFail = false
        pending.isFavorite = false
        pending.pendingHostedFavorite = false
        stale.isFavorite = true
        stale.pendingHostedFavorite = true
        try context.save()
        FakeProviderProtocol.recorded = []
        let waiting = await hosted.pushPending(config: config, in: context)
        XCTAssertEqual(waiting, 0)
        XCTAssertNil(pending.pendingHostedRead)
        XCTAssertNil(pending.pendingHostedFavorite)
        XCTAssertNil(stale.pendingHostedFavorite)
        let puts = FakeProviderProtocol.recorded.filter { $0.request.httpMethod == "PUT" }
        let batch = puts.first { $0.request.url?.path == "/v1/entries" }
        XCTAssertNotNil(batch)
        XCTAssertEqual(batch?.request.value(forHTTPHeaderField: "X-Auth-Token"), "tok")
        XCTAssertFalse((batch?.request.url?.absoluteString ?? "").contains("tok"))
        let sent = try JSONSerialization.jsonObject(with: batch?.body ?? Data()) as? [String: Any]
        XCTAssertEqual(sent?["entry_ids"] as? [Int], [11])
        XCTAssertEqual(sent?["status"] as? String, "read")
        let bookmarks = puts.map { $0.request.url?.path ?? "" }.filter { $0.hasSuffix("/bookmark") }
        XCTAssertEqual(bookmarks, ["/v1/entries/11/bookmark"])
    }

    /// Mark-all-read pushes per-article batches of 200, never a feed
    /// or account mark-all that would touch unlisted articles.
    @MainActor
    func testMinifluxMarkAllReadBatchesOf200() async throws {
        let container = try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let feed = Feed(id: "miniflux:1", url: "https://x.example/feed", title: "F")
        context.insert(feed)
        for id in 1...201 {
            let article = Article(id: "miniflux:\(id)", title: "T\(id)", url: "",
                                  content: "", isRead: true, feed: feed)
            article.pendingHostedRead = true
            feed.articles.append(article)
            context.insert(article)
        }
        try context.save()
        FakeProviderProtocol.reset()
        defer { FakeProviderProtocol.reset() }
        FakeProviderProtocol.handler = { _, _ in (204, Data()) }
        let config = HostedConfig(kind: .miniflux, baseURL: "https://rss.example.com",
                                  username: "", token: "tok")
        let waiting = await fakeHostedSync().pushPending(config: config, in: context)
        XCTAssertEqual(waiting, 0)
        XCTAssertEqual(FakeProviderProtocol.recorded.count, 2)
        let sizes = FakeProviderProtocol.recorded.map { recorded -> Int in
            XCTAssertEqual(recorded.request.url?.path, "/v1/entries")
            let object = (try? JSONSerialization.jsonObject(with: recorded.body)) as? [String: Any]
            return (object?["entry_ids"] as? [Int])?.count ?? -1
        }
        XCTAssertEqual(sizes.sorted(), [1, 200])
    }

    /// Both directions for the Google Reader family: existing items
    /// are reconciled instead of skipped, a pending local change
    /// survives a failed edit-tag, and the retry sends the desktop
    /// providers' exact edit-tag form.
    @MainActor
    func testGReaderReadFavoriteSyncBothDirections() async throws {
        let container = try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                                           DeletedArticle.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let itemID = "tag:google.com,2005:reader/item/abc"
        let feed = Feed(id: "greader:theOldReader:feed/https://x.example/feed",
                        url: "https://x.example/feed", title: "F")
        context.insert(feed)
        let pending = Article(id: "greader:theOldReader:\(itemID)", title: "A", url: "",
                              content: "", isRead: true, isFavorite: false, feed: feed)
        pending.pendingHostedRead = true
        let stale = Article(id: "greader:theOldReader:item2", title: "B", url: "",
                            content: "", isRead: false, isFavorite: false, feed: feed)
        feed.articles.append(contentsOf: [pending, stale])
        context.insert(pending)
        context.insert(stale)
        try context.save()

        var writesFail = true
        FakeProviderProtocol.reset()
        defer { FakeProviderProtocol.reset() }
        FakeProviderProtocol.handler = { request, _ in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/edit-tag") {
                return writesFail ? (500, Data()) : (200, Data("OK".utf8))
            }
            if path.hasSuffix("/subscription/list") {
                return (200, Data(#"{"subscriptions":[{"id":"feed/https://x.example/feed","title":"F","url":"https://x.example/feed","categories":[]}]}"#.utf8))
            }
            // Server: pending item unread but starred, stale item read
            // and starred, one new item.
            let items = #"""
            {"items":[
             {"id":"\#(itemID)","title":"A","categories":["user/-/state/com.google/starred"]},
             {"id":"item2","title":"B","categories":["user/-/state/com.google/read","user/-/state/com.google/starred"]},
             {"id":"item3","title":"C","categories":[]}]}
            """#
            return (200, Data(items.utf8))
        }
        let config = HostedConfig(kind: .theOldReader, baseURL: "https://theoldreader.com",
                                  username: "", token: "tok")
        let hosted = fakeHostedSync()
        let added = try await hosted.sync(config: config, in: context)
        XCTAssertEqual(added, 1)
        XCTAssertTrue(pending.isRead)
        XCTAssertEqual(pending.pendingHostedRead, true)
        XCTAssertTrue(pending.isFavorite)
        XCTAssertTrue(stale.isRead)
        XCTAssertTrue(stale.isFavorite)

        writesFail = false
        pending.isFavorite = false
        pending.pendingHostedFavorite = false
        stale.isRead = false
        stale.pendingHostedRead = false
        try context.save()
        FakeProviderProtocol.recorded = []
        let waiting = await hosted.pushPending(config: config, in: context)
        XCTAssertEqual(waiting, 0)
        XCTAssertNil(pending.pendingHostedRead)
        XCTAssertNil(pending.pendingHostedFavorite)
        XCTAssertNil(stale.pendingHostedRead)
        let bodies = FakeProviderProtocol.recorded.map { String(data: $0.body, encoding: .utf8) ?? "" }
        XCTAssertEqual(FakeProviderProtocol.recorded.count, 3)
        for recorded in FakeProviderProtocol.recorded {
            XCTAssertEqual(recorded.request.url?.absoluteString,
                           "https://theoldreader.com/reader/api/0/edit-tag")
            XCTAssertEqual(recorded.request.value(forHTTPHeaderField: "Authorization"),
                           "GoogleLogin auth=tok")
            XCTAssertEqual(recorded.request.value(forHTTPHeaderField: "Content-Type"),
                           "application/x-www-form-urlencoded")
        }
        // Item ids with colons, commas and slashes survive form encoding.
        XCTAssertTrue(bodies.contains(
            "i=tag%3Agoogle.com%2C2005%3Areader%2Fitem%2Fabc&a=user%2F-%2Fstate%2Fcom.google%2Fread"), "\(bodies)")
        XCTAssertTrue(bodies.contains("i=item2&r=user%2F-%2Fstate%2Fcom.google%2Fread"), "\(bodies)")
        XCTAssertTrue(bodies.contains(
            "i=tag%3Agoogle.com%2C2005%3Areader%2Fitem%2Fabc&r=user%2F-%2Fstate%2Fcom.google%2Fstarred"), "\(bodies)")
    }

    /// One stored account never sends another provider's or a local
    /// feed's ids, and their queued changes stay queued.
    @MainActor
    func testHostedPrefixGuard() async throws {
        XCTAssertEqual(HostedSync.remoteArticleID("miniflux:12", for: .miniflux), "12")
        XCTAssertNil(HostedSync.remoteArticleID("miniflux:abc", for: .miniflux))
        XCTAssertNil(HostedSync.remoteArticleID("miniflux:1:2", for: .miniflux))
        XCTAssertNil(HostedSync.remoteArticleID("miniflux:0", for: .miniflux))
        XCTAssertNil(HostedSync.remoteArticleID("greader:inoreader:item", for: .theOldReader))
        XCTAssertNil(HostedSync.remoteArticleID("greader:theOldReader:", for: .theOldReader))
        XCTAssertNil(HostedSync.remoteArticleID("https://x.example/feed:guid", for: .miniflux))
        XCTAssertEqual(HostedSync.remoteArticleID("greader:bazqux:tag:x", for: .bazqux), "tag:x")

        let container = try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let other = Article(id: "greader:inoreader:item", title: "A", url: "",
                            content: "", isRead: true)
        other.pendingHostedRead = true
        context.insert(other)
        try context.save()
        FakeProviderProtocol.reset()
        defer { FakeProviderProtocol.reset() }
        FakeProviderProtocol.handler = { _, _ in (204, Data()) }
        let config = HostedConfig(kind: .miniflux, baseURL: "https://rss.example.com",
                                  username: "", token: "tok")
        let waiting = await fakeHostedSync().pushPending(config: config, in: context)
        XCTAssertEqual(waiting, 0)
        XCTAssertTrue(FakeProviderProtocol.recorded.isEmpty)
        XCTAssertEqual(other.pendingHostedRead, true)
    }

    /// The actions themselves queue hosted changes in the same save
    /// and leave local articles purely local. No account is stored in
    /// the test app, so nothing is pushed in the background.
    @MainActor
    func testActionsQueueHostedChangesOnly() throws {
        HostedConfig.clear()
        let container = try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let hosted = Article(id: "miniflux:11", title: "A", url: "", content: "")
        let second = Article(id: "greader:bazqux:item", title: "B", url: "", content: "")
        let local = Article(id: "https://x.example/feed:guid", title: "C", url: "", content: "")
        for article in [hosted, second, local] { context.insert(article) }
        try context.save()
        let store = LibraryStore()
        store.markOpenedRead(hosted, in: context)
        XCTAssertTrue(hosted.isRead)
        XCTAssertEqual(hosted.pendingHostedRead, true)
        store.setRead(hosted, read: false, in: context)
        XCTAssertEqual(hosted.pendingHostedRead, false)
        store.toggleFavorite(hosted, in: context)
        XCTAssertEqual(hosted.pendingHostedFavorite, true)
        store.markAllRead(in: [hosted, second, local], context: context)
        XCTAssertEqual(hosted.pendingHostedRead, true)
        XCTAssertEqual(second.pendingHostedRead, true)
        XCTAssertTrue(local.isRead)
        XCTAssertNil(local.pendingHostedRead)
        XCTAssertNil(local.pendingHostedFavorite)
    }

    /// Hosted feeds refresh through the account, never by feed URL.
    func testHostedFeedDetection() throws {
        // SwiftData models need a live container for their type.
        let container = try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        defer { _ = container }
        XCTAssertTrue(Feed(id: "miniflux:12", url: "https://a.example/feed", title: "A").isHosted)
        XCTAssertTrue(Feed(id: "greader:inoreader:feed/x", url: "", title: "B").isHosted)
        XCTAssertFalse(Feed(id: "https://c.example/feed", url: "https://c.example/feed", title: "C").isHosted)
    }
}

final class YouTubeServiceTests: XCTestCase {
    func testVideoIDFromWatchURL() {
        XCTAssertEqual(YouTubeService.videoID(from: "https://www.youtube.com/watch?v=abc123XYZ"), "abc123XYZ")
        XCTAssertEqual(YouTubeService.videoID(from: "https://youtu.be/abc123XYZ"), "abc123XYZ")
        XCTAssertNil(YouTubeService.videoID(from: "https://example.com/video"))
    }

    func testChaptersFromDescription() {
        let chapters = YouTubeService.chapters(fromDescription: "Intro line\n0:00 Start\n2:30 Middle\n1:02:00 End")
        XCTAssertEqual(chapters.count, 3)
        XCTAssertEqual(chapters[1].start, 150)
        XCTAssertEqual(chapters[2].start, 3720)
    }
}

final class HTMLTextTests: XCTestCase {
    func testStripsTagsAndBreaksParagraphs() {
        let text = HTMLText.plainText(from: "<p>One</p><p>Two &amp; three</p><script>junk</script>")
        XCTAssertEqual(text, "One\nTwo & three")
    }

    func testPreviewTruncates() {
        let long = String(repeating: "word ", count: 100)
        XCTAssertTrue(HTMLText.preview(from: long, maxChars: 20).hasSuffix("…"))
    }

    func testDecodesNumericAndNamedEntitiesOnce() {
        XCTAssertEqual(HTMLText.decodeEntities("It&#8217;s &#x2014; &rsquo;x&hellip; &amp;lt; &bogus; a & b"),
                       "It\u{2019}s \u{2014} \u{2019}x\u{2026} &lt; &bogus; a & b")
    }

    func testArticleBlocksKeepArticleAndDropPageChrome() {
        let page = """
        <html><head><title>T</title><script>var x = "<p>nope</p>";</script></head><body>
        <nav><ul><li><a href=/>Home</a></li><li><a href=/news>News, sport, and weather today</a></li></ul></nav>
        <header>Site name and a long tagline that is not article text at all</header>
        <div class="layout"><div class="article-body">
        <h2>Section heading</h2>
        <p>First paragraph of the article, long enough to count as real text, with commas, too.
        <p>Second paragraph, it&#8217;s also long enough to be read as real article text here.</p>
        <p>Yes.</p>
        <p>Advertisement</p>
        <div class="share-tools"><p>Share this article on every social network you can think of today</p></div>
        <ul><li><p>A list item with a nested paragraph inside it for the reader.</p></li></ul>
        <blockquote>Hey Jeff,<br><br>Quoted line two.</blockquote>
        </div>
        <aside><p>Sidebar paragraph that should never be read out as part of the article body text.</p></aside>
        </div>
        <footer><p>Copyright and a very long footer paragraph that should not be included in the text.</p></footer>
        </body></html>
        """
        let blocks = HTMLText.articleBlocks(fromPage: page)
        XCTAssertEqual(blocks.map(\.text), [
            "Section heading",
            "First paragraph of the article, long enough to count as real text, with commas, too.",
            "Second paragraph, it\u{2019}s also long enough to be read as real article text here.",
            "Yes.",
            "A list item with a nested paragraph inside it for the reader.",
            "Hey Jeff,",
            "Quoted line two.",
        ])
        XCTAssertEqual(blocks.map(\.isHeading), [true, false, false, false, false, false, false])
    }

    func testArticleBlocksKeepsSiblingContentDivs() {
        // Ars Technica splits one article across sibling content divs.
        func half(_ range: ClosedRange<Int>) -> String {
            range.map { "<p>Paragraph \($0) of real article text, long enough to be scored as text.</p>" }.joined()
        }
        let page = "<article><div class=\"post-content\">\(half(1...4))</div><div class=\"post-content\">\(half(5...8))</div></article>"
        let blocks = HTMLText.articleBlocks(fromPage: page)
        XCTAssertEqual(blocks.count, 8)
    }

    func testPlainTextBlocksSplitByLine() {
        XCTAssertEqual(HTMLText.blocks(fromPlainText: "One\n\nTwo").map(\.text), ["One", "Two"])
    }

    func testPlainTextDropsVideoFallbackLink() {
        // Windows Latest (WordPress [video] shortcode) feed body.
        let mp4 = "https://www.windowslatest.com/wp-content/uploads/2026/09/Code-in-the-new-Copilot-app.mp4"
        let html = "<p>Lets everyone build their own solutions.</p><div class=\"wp-video\">"
            + "<video class=\"wp-video-shortcode\" controls=\"controls\"><source type=\"video/mp4\" src=\"\(mp4)?_=2\" />"
            + "<a href=\"\(mp4)\">\(mp4)</a></video></div><p>That era is behind us.</p>"
        let text = HTMLText.plainText(from: html)
        XCTAssertFalse(text.contains(".mp4"), text)
        XCTAssertTrue(text.contains("Lets everyone build their own solutions."), text)
        XCTAssertTrue(text.contains("That era is behind us."), text)
    }

    // Article list previews (0.1.30): the derivation and the
    // derive-once memo behind the rows. (They started life in their
    // own test class; the gate failures of 2026-12-05 were chased
    // through a bisect that briefly blamed the class — the real
    // failure was testArticlePreviewFlattensNewlines catching that
    // the derivation kept double spaces at paragraph breaks. The
    // tests live here now, beside the HTMLText tests they resemble.)
    func testArticlePreviewPrefersFullTextOverFeedText() throws {
        XCTAssertEqual(ArticlePreview.text(fullText: "Full text wins.", feedText: "Feed text."),
                       "Full text wins.")
        XCTAssertEqual(ArticlePreview.text(fullText: "", feedText: "Feed text."), "Feed text.")
        XCTAssertEqual(ArticlePreview.text(fullText: nil, feedText: "Feed text."), "Feed text.")
    }

    func testArticlePreviewFlattensNewlines() throws {
        XCTAssertEqual(ArticlePreview.text(fullText: nil, feedText: "One\n\nTwo"), "One Two")
    }

    func testArticlePreviewTruncatesAtAWordBoundary() throws {
        let long = String(repeating: "word ", count: 100).trimmingCharacters(in: .whitespaces)
        let preview = ArticlePreview.text(fullText: nil, feedText: long)
        XCTAssertTrue(preview.hasSuffix("…"))
        XCTAssertLessThanOrEqual(preview.count, ArticlePreview.maxCharacters + 1)
        // No partial word: everything before the ellipsis is whole
        // words from the start of the text.
        XCTAssertTrue(long.hasPrefix(String(preview.dropLast())))
    }

    func testArticlePreviewMemoDerivesOncePerArticle() throws {
        let memo = ArticlePreviewMemo()
        var derivations = 0
        let derive = { derivations += 1; return "Preview \(derivations)" }
        XCTAssertEqual(memo.preview(for: "a", derive: derive), "Preview 1")
        XCTAssertEqual(memo.preview(for: "a", derive: derive), "Preview 1")
        XCTAssertEqual(derivations, 1)
        XCTAssertEqual(memo.preview(for: "b", derive: derive), "Preview 2")
    }
}

final class OPMLServiceTests: XCTestCase {
    func testParsesNestedCategories() {
        let opml = """
        <opml version="1.0"><body>
        <outline text="Tech"><outline type="rss" text="Swift Blog" xmlUrl="https://swift.example.com/feed"/></outline>
        <outline type="rss" text="Loose" xmlUrl="https://loose.example.com/feed"/>
        </body></opml>
        """
        let feeds = OPMLService.parse(data: Data(opml.utf8))
        XCTAssertEqual(feeds.count, 2)
        XCTAssertEqual(feeds.first { $0.title == "Swift Blog" }?.category, "Tech")
        XCTAssertEqual(feeds.first { $0.title == "Loose" }?.category, "Uncategorized")
    }

    // MARK: Nested categories and OPML hierarchy (#10)

    private func feed(_ title: String, _ category: String) -> Feed {
        let url = "https://\(title.lowercased().replacingOccurrences(of: " ", with: "-")).example.com/feed"
        return Feed(id: url, url: url, title: title, category: category)
    }

    /// The desktop identity model (core/db.py): " / " joins segments,
    /// the full path is the identity, and a flat name is one segment.
    func testCategoryPathIdentityMatchesDesktop() {
        XCTAssertEqual(CategoryPath.separator, " / ")
        XCTAssertEqual(CategoryPath.components("Tech / News"), ["Tech", "News"])
        XCTAssertEqual(CategoryPath.components("Tech"), ["Tech"])
        XCTAssertEqual(CategoryPath.normalized("  Tech  /  News  "), "Tech / News")
        XCTAssertEqual(CategoryPath.normalized("Podcasts"), "Podcasts")
        XCTAssertEqual(CategoryPath.leaf(of: "Tech / News"), "News")
        XCTAssertEqual(CategoryPath.leaf(of: "Video / News"), "News")
        XCTAssertNotEqual(CategoryPath.normalized("Tech / News"), CategoryPath.normalized("Video / News"))
        XCTAssertEqual(CategoryPath.parent(of: "A / B / C"), "A / B")
        XCTAssertNil(CategoryPath.parent(of: "Tech"))
        XCTAssertNil(CategoryPath.parent(of: "Uncategorized"))
        // VoiceOver hears the whole path, root first, so the two News
        // folders are distinguishable by ear.
        XCTAssertEqual(CategoryPath.spoken("Tech / News"), "Tech, News")
        XCTAssertEqual(CategoryPath.spoken("Video / News"), "Video, News")
        XCTAssertEqual(CategoryPath.spoken("Tech"), "Tech")
        XCTAssertEqual(CategoryPath.spoken("Uncategorized"), "Uncategorized")
    }

    /// Branch membership is segment-wise, never a string prefix.
    func testBranchContainmentIsSegmentWise() {
        XCTAssertTrue(CategoryPath.contains("Tech", "Tech"))
        XCTAssertTrue(CategoryPath.contains("Tech", "Tech / News / Local"))
        XCTAssertFalse(CategoryPath.contains("Tech", "Technology"))
        XCTAssertFalse(CategoryPath.contains("Tech / News", "Tech / Newsletter"))
        XCTAssertFalse(CategoryPath.contains("Tech / News", "Video / News"))
        XCTAssertFalse(CategoryPath.contains("Tech / News", "Tech"))
        XCTAssertTrue(CategoryPath.contains("Uncategorized", "Uncategorized"))
        XCTAssertFalse(CategoryPath.contains("Uncategorized", "Tech"))
        XCTAssertFalse(CategoryPath.contains("Tech", "Uncategorized"))
    }

    func testMalformedAndEmptySegmentsAreSafe() {
        XCTAssertEqual(CategoryPath.normalized(""), "Uncategorized")
        XCTAssertEqual(CategoryPath.normalized("   "), "Uncategorized")
        XCTAssertEqual(CategoryPath.normalized("Tech /  / News"), "Tech / News")
        XCTAssertEqual(CategoryPath.components("Uncategorized"), [])
        XCTAssertEqual(CategoryPath.appending("", to: "Tech"), "Tech")
        XCTAssertEqual(CategoryPath.appending("Uncategorized", to: "Tech"), "Tech")
        XCTAssertEqual(CategoryPath.appending("News", to: "Uncategorized"), "News")
        // A folder title carrying the separator nests, as on the desktop.
        XCTAssertEqual(CategoryPath.appending("News / Local", to: "Tech"), "Tech / News / Local")
        XCTAssertEqual(CategoryPath.sanitizeLeaf("News / Local"), "News - Local")
        // A nameless outline in a file adds no level and loses no feed.
        let opml = """
        <opml version="1.0"><body>
        <outline text="Tech"><outline text=""><outline type="rss" text="Kept" xmlUrl="https://kept.example.com/feed"/></outline></outline>
        </body></opml>
        """
        let parsed = OPMLService.parse(data: Data(opml.utf8))
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed.first?.category, "Tech")
    }

    /// Two same-named leaves under different parents survive a full
    /// parse, export, re-parse round trip as distinct folders.
    func testOPMLRoundTripsSameNamedLeavesUnderDifferentParents() {
        let opml = """
        <opml version="1.0"><body>
        <outline text="Tech"><outline text="News">
        <outline type="rss" text="Tech Daily" xmlUrl="https://tech.example.com/feed"/>
        </outline><outline type="rss" text="Tech Root" xmlUrl="https://root.example.com/feed"/></outline>
        <outline text="Video"><outline text="News">
        <outline type="rss" text="Video Daily" xmlUrl="https://video.example.com/feed"/>
        </outline></outline>
        <outline type="rss" text="Loose" xmlUrl="https://loose.example.com/feed"/>
        </body></opml>
        """
        let parsed = OPMLService.parse(data: Data(opml.utf8))
        XCTAssertEqual(parsed.first { $0.title == "Tech Daily" }?.category, "Tech / News")
        XCTAssertEqual(parsed.first { $0.title == "Video Daily" }?.category, "Video / News")
        XCTAssertEqual(parsed.first { $0.title == "Tech Root" }?.category, "Tech")
        XCTAssertEqual(parsed.first { $0.title == "Loose" }?.category, "Uncategorized")

        let feeds = parsed.map { Feed(id: $0.xmlURL, url: $0.xmlURL, title: $0.title, category: $0.category) }
        let exported = OPMLService.export(feeds: feeds)
        let reparsed = OPMLService.parse(data: exported)
        XCTAssertEqual(reparsed.count, parsed.count)
        for item in parsed {
            XCTAssertEqual(reparsed.first { $0.xmlURL == item.xmlURL }?.category, item.category,
                           "\(item.title) must re-import into \(item.category)")
        }
        // Both News folders are in the file, nested, not collapsed.
        let text = String(decoding: exported, as: UTF8.self)
        XCTAssertEqual(text.components(separatedBy: "<outline text=\"News\"").count - 1, 2)
        XCTAssertFalse(text.contains("Tech / News"), "only leaves go in outlines; nesting carries the path")
    }

    /// Flat providers and existing flat libraries: one outline per
    /// category, same names back, Uncategorized at the top level.
    func testFlatCategoriesAreUnchanged() {
        let feeds = [feed("Swift Blog", "Tech"), feed("Cast", "Podcasts"), feed("Loose", "Uncategorized")]
        let reparsed = OPMLService.parse(data: OPMLService.export(feeds: feeds))
        XCTAssertEqual(reparsed.first { $0.title == "Swift Blog" }?.category, "Tech")
        XCTAssertEqual(reparsed.first { $0.title == "Cast" }?.category, "Podcasts")
        XCTAssertEqual(reparsed.first { $0.title == "Loose" }?.category, "Uncategorized")
        let folders = CategoryPath.folders(for: feeds)
        XCTAssertEqual(folders.map(\.path), ["Podcasts", "Tech", "Uncategorized"])
        XCTAssertTrue(folders.allSatisfy { $0.children.isEmpty })
    }

    /// Branch export holds that folder and everything under it, with
    /// hierarchy, and nothing else — not the other News, not a
    /// string-prefix neighbour.
    func testBranchExportContainsOnlyThatBranch() {
        let feeds = [feed("Tech Root", "Tech"), feed("Tech Daily", "Tech / News"),
                     feed("Local", "Tech / News / Local"), feed("Video Daily", "Video / News"),
                     feed("Neighbour", "Technology"), feed("Loose", "Uncategorized")]
        let branch = OPMLService.parse(data: OPMLService.export(feeds: feeds, branch: "Tech"))
        XCTAssertEqual(Set(branch.map(\.title)), ["Tech Root", "Tech Daily", "Local"])
        XCTAssertEqual(branch.first { $0.title == "Local" }?.category, "Tech / News / Local")
        XCTAssertEqual(branch.first { $0.title == "Tech Root" }?.category, "Tech")

        let leaf = OPMLService.parse(data: OPMLService.export(feeds: feeds, branch: "Video / News"))
        XCTAssertEqual(leaf.map(\.title), ["Video Daily"])
        XCTAssertEqual(leaf.first?.category, "Video / News", "a branch file re-imports into the same full path")

        let uncategorized = OPMLService.parse(data: OPMLService.export(feeds: feeds, branch: "Uncategorized"))
        XCTAssertEqual(uncategorized.map(\.title), ["Loose"])
        XCTAssertTrue(OPMLService.parse(data: OPMLService.export(feeds: feeds, branch: "Missing")).isEmpty)
    }

    /// The tree the feed list renders: ancestors implied by nested
    /// paths, same-named leaves separate, counts over the branch.
    func testFolderTreeKeepsBranchesDistinct() {
        let folders = CategoryPath.folders(for: [feed("Tech Daily", "Tech / News"),
                                                 feed("Local", "Tech / News / Local"),
                                                 feed("Video Daily", "Video / News"),
                                                 feed("Loose", "Uncategorized")])
        XCTAssertEqual(folders.map(\.path), ["Tech", "Uncategorized", "Video"])
        let tech = folders.first { $0.path == "Tech" }
        XCTAssertEqual(tech?.feeds.count, 0, "Tech exists as an ancestor with no direct feeds")
        XCTAssertEqual(tech?.children.map(\.path), ["Tech / News"])
        XCTAssertEqual(tech?.children.first?.children.map(\.path), ["Tech / News / Local"])
        XCTAssertEqual(tech?.feedCount, 2)
        XCTAssertEqual(folders.first { $0.path == "Video" }?.children.map(\.path), ["Video / News"])
        XCTAssertEqual(CategoryPath.allPaths(["Tech / News", "Video / News"]),
                       ["Tech", "Tech / News", "Video", "Video / News"])
    }

    /// Renaming a folder rewrites its branch and leaves other branches,
    /// including a same-named leaf elsewhere, alone.
    func testRewritingABranch() {
        XCTAssertEqual(CategoryPath.rewriting("Tech", from: "Tech", to: "Computing"), "Computing")
        XCTAssertEqual(CategoryPath.rewriting("Tech / News / Local", from: "Tech", to: "Computing"),
                       "Computing / News / Local")
        XCTAssertEqual(CategoryPath.rewriting("Tech / News", from: "Tech / News", to: "Media / News"),
                       "Media / News")
        XCTAssertNil(CategoryPath.rewriting("Video / News", from: "Tech", to: "Computing"))
        XCTAssertNil(CategoryPath.rewriting("Technology", from: "Tech", to: "Computing"))
    }

    /// A feed can be moved to either same-named branch, and the move is
    /// what the store keeps.
    @MainActor
    func testMoveFeedToEitherBranch() throws {
        let container = try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let moving = feed("Wanderer", "Uncategorized")
        context.insert(moving)
        context.insert(feed("Tech Daily", "Tech / News"))
        context.insert(feed("Video Daily", "Video / News"))
        try context.save()

        let store = LibraryStore()
        XCTAssertEqual(store.moveFeed(moving, to: "Tech / News", in: context), "Tech / News")
        XCTAssertEqual(moving.category, "Tech / News")
        XCTAssertEqual(store.moveFeed(moving, to: "Video / News", in: context), "Video / News")
        XCTAssertEqual(moving.category, "Video / News")
        // Typed loosely, stored canonically; empty never makes a nameless folder.
        XCTAssertEqual(store.moveFeed(moving, to: "  Tech  /  News ", in: context), "Tech / News")
        XCTAssertEqual(store.moveFeed(moving, to: "  ", in: context), "Uncategorized")
        // A flat hosted-style name moves exactly as before.
        XCTAssertEqual(store.moveFeed(moving, to: "Podcasts", in: context), "Podcasts")
    }

    /// Titles and folder names that need escaping still round-trip.
    func testNestedExportEscapesNames() {
        let feeds = [Feed(id: "https://x.example.com/feed?a=1&b=2", url: "https://x.example.com/feed?a=1&b=2",
                          title: "A & \"B\"", category: "Tech & Science / News")]
        let reparsed = OPMLService.parse(data: OPMLService.export(feeds: feeds))
        XCTAssertEqual(reparsed.count, 1)
        XCTAssertEqual(reparsed.first?.category, "Tech & Science / News")
        XCTAssertEqual(reparsed.first?.xmlURL, "https://x.example.com/feed?a=1&b=2")
    }
}

// MARK: - 0.1.12 desktop-parity features

import Compression

final class ParityFeatureTests: XCTestCase {

    // MARK: Feed description

    func testChannelDescriptionBecomesFeedDescription() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel>
        <title>Described Pod</title><link>https://example.com</link>
        <description>All about examples</description>
        <item><title>Ep</title><link>https://example.com/1</link><guid>g1</guid>
        <description>Episode notes</description></item>
        </channel></rss>
        """
        let feed = try FeedParser.parse(data: Data(xml.utf8), sourceURL: URL(string: "https://example.com/feed.xml")!)
        XCTAssertEqual(feed.feedDescription, "All about examples")
        XCTAssertEqual(feed.entries.first?.summaryHTML, "Episode notes")
    }

    // MARK: Takeout

    func testTakeoutCSVParsing() {
        let csv = "Channel ID,Channel URL,Channel title\r\nUCabc123,https://www.youtube.com/channel/UCabc123,\"Chan, nel\"\r\nUCdef456,https://www.youtube.com/channel/UCdef456,Plain\n"
        let entries = TakeoutService.csvEntries(text: csv, idHeader: "channel id", titleHeader: "channel title",
                                                template: "https://www.youtube.com/feeds/videos.xml?channel_id={id}")
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.first?.title, "Chan, nel")
        XCTAssertEqual(entries.first?.feedURL, "https://www.youtube.com/feeds/videos.xml?channel_id=UCabc123")
    }

    func testTakeoutZIPRoundTrip() {
        let subscriptions = "Channel ID,Channel URL,Channel title\nUCabc123,https://www.youtube.com/channel/UCabc123,Chan\n"
        let playlists = "Playlist ID,Playlist title (original)\nPLxyz789,My List\n"
        let history = "<html><a href=\"https://www.youtube.com/channel/UChist999\">Watched</a></html>"
        let zip = Self.makeZIP(entries: [
            (name: "Takeout/YouTube and YouTube Music/subscriptions/subscriptions.csv", data: Data(subscriptions.utf8), deflate: false),
            (name: "Takeout/YouTube and YouTube Music/playlists/playlists.csv", data: Data(playlists.utf8), deflate: true),
            (name: "Takeout/YouTube and YouTube Music/history/watch-history.html", data: Data(history.utf8), deflate: false),
        ])
        let entries = TakeoutService.feedEntries(fromTakeout: zip)
        let urls = Set(entries.map(\.feedURL))
        XCTAssertTrue(urls.contains("https://www.youtube.com/feeds/videos.xml?channel_id=UCabc123"))
        XCTAssertTrue(urls.contains("https://www.youtube.com/feeds/videos.xml?playlist_id=PLxyz789"))
        XCTAssertTrue(urls.contains("https://www.youtube.com/feeds/videos.xml?channel_id=UChist999"))
    }

    // MARK: Directories

    func testDirectoryExtractors() {
        let fyyd = DirectorySearch.parseFyyd(Data(#"{"data":[{"title":"Pod A","author":"Ann","xmlURL":"https://a.example/feed.xml"}]}"#.utf8))
        XCTAssertEqual(fyyd.first?.url, "https://a.example/feed.xml")
        XCTAssertEqual(fyyd.first?.source, "fyyd")

        let podverse = DirectorySearch.parsePodverse(Data(#"[[{"title":"Pod B","feedUrls":[{"url":"https://b.example/feed.xml"}]}],1]"#.utf8))
        XCTAssertEqual(podverse.first?.url, "https://b.example/feed.xml")

        let feedly = DirectorySearch.parseFeedly(Data(#"{"results":[{"feedId":"feed/https://c.example/rss","title":"Blog C"}]}"#.utf8))
        XCTAssertEqual(feedly.first?.url, "https://c.example/rss")

        let newsblur = DirectorySearch.parseNewsBlur(Data(#"{"feeds":[{"value":"https://d.example/feed","label":"Blog D","tagline":"","num_subscribers":3}]}"#.utf8))
        XCTAssertEqual(newsblur.first?.url, "https://d.example/feed")

        let reddit = DirectorySearch.parseReddit(Data(#"{"data":{"children":[{"data":{"display_name":"swift","public_description":""}}]}}"#.utf8))
        XCTAssertEqual(reddit.first?.url, "https://www.reddit.com/r/swift/.rss")

        let lemmy = DirectorySearch.parseCommunities(
            Data(#"{"communities":[{"community":{"title":"Swift","name":"swift","actor_id":"https://lemmy.world/c/swift"}}]}"#.utf8), source: "Lemmy")
        XCTAssertEqual(lemmy.first?.url, "https://lemmy.world/feeds/c/swift.xml")

        let kbin = DirectorySearch.communityFeedURL(actorID: "https://kbin.example/m/swift")
        XCTAssertEqual(kbin, "https://kbin.example/m/swift/rss")

        let mastodon = DirectorySearch.parseMastodon(
            Data(#"{"accounts":[{"display_name":"Ann","url":"https://mastodon.social/@ann"}],"hashtags":[{"name":"swift"}]}"#.utf8),
            instance: "https://mastodon.social")
        XCTAssertEqual(Set(mastodon.map(\.url)),
                       Set(["https://mastodon.social/@ann.rss", "https://mastodon.social/tags/swift.rss"]))

        let bluesky = DirectorySearch.parseBluesky(Data(#"{"actors":[{"handle":"ann.bsky.social","displayName":"Ann"}]}"#.utf8))
        XCTAssertEqual(bluesky.first?.url, "https://bsky.app/profile/ann.bsky.social/rss")

        let news = DirectorySearch.constructedNewsResults(term: "space flight")
        XCTAssertEqual(news.count, 2)
        XCTAssertTrue(news[0].url.hasPrefix("https://news.google.com/rss/search?q=space"))
        XCTAssertTrue(news[1].url.contains("bing.com/news/search"))
    }

    func testGroupsIOAndFeedspotExtraction() {
        let groups = DirectorySearch.parseGroupsIO("<a href=\"/g/podcasts\">Podcast Group</a> <a href=\"https://groups.io/g/radio\">Radio</a>")
        XCTAssertEqual(Set(groups.map(\.url)),
                       Set(["https://groups.io/g/podcasts/rss", "https://groups.io/g/radio/rss"]))

        let html = "<h3 class=\"feed_heading\"><a href=\"https://rss.feedspot.com/x\">Cool Blog</a></h3><a class=\"ext\" href=\"https://cool.example/feed.xml\">Feed</a>"
        let feedspot = DirectorySearch.parseFeedspot(html)
        XCTAssertEqual(feedspot.first?.url, "https://cool.example/feed.xml")
        XCTAssertEqual(feedspot.first?.title, "Cool Blog")
    }

    // MARK: Social resolution

    func testSocialResolver() {
        XCTAssertEqual(SocialResolver.feedURL(forPageURL: "https://www.reddit.com/r/swift"),
                       "https://www.reddit.com/r/swift/.rss")
        XCTAssertEqual(SocialResolver.feedURL(forPageURL: "https://mastodon.social/@ann"),
                       "https://mastodon.social/@ann.rss")
        XCTAssertEqual(SocialResolver.feedURL(forPageURL: "https://bsky.app/profile/ann.bsky.social"),
                       "https://bsky.app/profile/ann.bsky.social/rss")
        XCTAssertEqual(SocialResolver.feedURL(forPageURL: "https://lemmy.world/c/swift"),
                       "https://lemmy.world/feeds/c/swift.xml")
        XCTAssertEqual(SocialResolver.feedURL(forPageURL: "https://groups.io/g/podcasts"),
                       "https://groups.io/g/podcasts/rss")
        XCTAssertEqual(SocialResolver.feedURL(forPageURL: "https://github.com/serrebidev/BlindRSS"),
                       "https://github.com/serrebidev/BlindRSS/releases.atom")
        XCTAssertEqual(SocialResolver.feedURL(forPageURL: "https://www.youtube.com/playlist?list=PLxyz"),
                       "https://www.youtube.com/feeds/videos.xml?playlist_id=PLxyz")
        XCTAssertEqual(SocialResolver.feedURL(forPageURL: "https://www.youtube.com/channel/UCabc1234567"),
                       "https://www.youtube.com/feeds/videos.xml?channel_id=UCabc1234567")
        XCTAssertNil(SocialResolver.feedURL(forPageURL: "https://example.com/blog/post"))
        XCTAssertNil(SocialResolver.feedURL(forPageURL: "https://www.youtube.com/watch?v=abc"))
        XCTAssertTrue(SocialResolver.isYouTubeChannelPage("https://www.youtube.com/@SomeHandle"))
        XCTAssertFalse(SocialResolver.isYouTubeChannelPage("https://www.youtube.com/watch?v=abc"))
    }

    func testYouTubeChannelPageExtraction() {
        // Exactly 24 chars: the shared channel-id validation
        // (audit 3300 finding 4) rejects shorter ids.
        let html = "<script>var x = {\"channelId\":\"UCabcdefghij123456789012\",\"other\":1};</script>"
        XCTAssertEqual(SocialResolver.channelFeedURL(fromChannelPageHTML: html),
                       "https://www.youtube.com/feeds/videos.xml?channel_id=UCabcdefghij123456789012")
    }

    // MARK: YouTube transcript

    func testTranscriptJSON3() {
        let json = #"{"events":[{"segs":[{"utf8":"Hello "},{"utf8":"world."}]},{"segs":[{"utf8":"[Music]"}]},{"segs":[{"utf8":"Second line here."}]}]}"#
        let paragraphs = YouTubeService.parseTranscriptJSON3(Data(json.utf8))
        XCTAssertEqual(paragraphs, ["Hello world. Second line here."])
    }

    func testCaptionTrackPreference() {
        let manual = #"{"captions":{"playerCaptionsTracklistRenderer":{"captionTracks":[{"baseUrl":"https://example.com/asr","kind":"asr"},{"baseUrl":"https://example.com/manual"}]}}}"#
        XCTAssertEqual(YouTubeService.captionTrackURL(fromPlayerResponse: Data(manual.utf8))?.absoluteString,
                       "https://example.com/manual&fmt=json3")
        let asrOnly = #"{"captions":{"playerCaptionsTracklistRenderer":{"captionTracks":[{"baseUrl":"https://example.com/asr","kind":"asr"}]}}}"#
        XCTAssertEqual(YouTubeService.captionTrackURL(fromPlayerResponse: Data(asrOnly.utf8))?.absoluteString,
                       "https://example.com/asr&fmt=json3")
        XCTAssertNil(YouTubeService.captionTrackURL(fromPlayerResponse: Data("{}".utf8)))
    }

    // MARK: Filter pipeline

    func testFilterPipelineCombinesAndStops() {
        let article = Article(id: "a1", title: "Swift news", url: "https://example.com/1", content: "")
        let read = FilterRule(name: "r1", field: "title", contains: "swift", action: "markRead", position: 0)
        let favorite = FilterRule(name: "r2", field: "title", contains: "swift", action: "favorite", position: 1)
        let effects = FilterRule.pipeline(rules: [read, favorite], article: article)
        XCTAssertTrue(effects.markRead)
        XCTAssertTrue(effects.favorite)

        let stopper = FilterRule(name: "s", field: "title", contains: "swift", action: "markRead", position: 0)
        stopper.stop = true
        let afterStop = FilterRule.pipeline(rules: [stopper, favorite], article: article)
        XCTAssertTrue(afterStop.markRead)
        XCTAssertFalse(afterStop.favorite)

        // A move/label-only rule as the 0.1.12 form creates it: no legacy
        // action, so the fallback adds nothing.
        let mover = FilterRule(name: "m", field: "title", contains: "swift", action: "", position: 0)
        mover.moveCategory = "Tech"
        mover.labelCategory = "Swift"
        mover.skipNotification = true
        let moved = FilterRule.pipeline(rules: [mover], article: article)
        XCTAssertEqual(moved.moveCategory, "Tech")
        XCTAssertEqual(moved.labels, ["Swift"])
        XCTAssertTrue(moved.skipNotification)
        XCTAssertFalse(moved.markRead)

        // Rules stored before the multi-action fields fall back to the
        // legacy single action.
        let legacyDelete = FilterRule(name: "d", field: "title", contains: "swift", action: "delete", position: 0)
        XCTAssertTrue(FilterRule.pipeline(rules: [legacyDelete], article: article).delete)
    }

    func testSavedSearchMatching() {
        let search = SavedSearch(name: "Swift", term: "swift", position: 0)
        let byTitle = Article(id: "1", title: "Swift Weekly", url: "", content: "")
        let byAuthor = Article(id: "2", title: "Other", url: "", content: "", author: "Swift Fan")
        XCTAssertTrue(search.matches(byTitle, titlesOnly: true))
        XCTAssertFalse(search.matches(byAuthor, titlesOnly: true))
        XCTAssertTrue(search.matches(byAuthor, titlesOnly: false))
    }

    // MARK: Retention and reader presentation (UserDefaults-backed)

    @MainActor
    func testRetentionCutoff() {
        let defaults = UserDefaults.standard
        defaults.set(30, forKey: "retentionDays")
        let cutoff = LibraryStore.retentionCutoff
        XCTAssertNotNil(cutoff)
        if let cutoff {
            let age = Date().timeIntervalSince(cutoff)
            XCTAssertTrue(age > 29 * 86_400 && age < 31 * 86_400)
        }
        defaults.set(0, forKey: "retentionDays")
        XCTAssertNil(LibraryStore.retentionCutoff)
        defaults.removeObject(forKey: "retentionDays")
    }

    func testReaderPresentationToggles() {
        let defaults = UserDefaults.standard
        defer {
            for key in ["reader.bullets", "reader.quotes", "reader.links", "reader.altText"] {
                defaults.removeObject(forKey: key)
            }
        }
        let plain = HTMLText.plainText(from: "<ul><li>One</li></ul>")
        XCTAssertFalse(plain.contains("•"))

        defaults.set(true, forKey: "reader.bullets")
        XCTAssertTrue(HTMLText.plainText(from: "<ul><li>One</li></ul>").contains("• One"))

        defaults.set(true, forKey: "reader.quotes")
        XCTAssertTrue(HTMLText.plainText(from: "<blockquote>Wise words</blockquote>").contains("Quote: Wise words"))

        defaults.set(true, forKey: "reader.links")
        XCTAssertTrue(HTMLText.plainText(from: "<p>See <a href=\"https://example.com/x\">this page</a> now</p>")
            .contains("this page (https://example.com/x)"))

        defaults.set(true, forKey: "reader.altText")
        XCTAssertTrue(HTMLText.plainText(from: "<p><img src=\"x.png\" alt=\"A cat\"> After</p>").contains("[Image: A cat]"))
    }

    // MARK: ZIP construction for the Takeout round trip

    private static func makeZIP(entries: [(name: String, data: Data, deflate: Bool)]) -> Data {
        func u16(_ value: UInt16, _ data: inout Data) {
            data.append(UInt8(value & 0xFF)); data.append(UInt8(value >> 8))
        }
        func u32(_ value: UInt32, _ data: inout Data) {
            data.append(UInt8(value & 0xFF)); data.append(UInt8((value >> 8) & 0xFF))
            data.append(UInt8((value >> 16) & 0xFF)); data.append(UInt8(value >> 24))
        }
        var out = Data()
        var central = Data()
        for entry in entries {
            let nameBytes = [UInt8](entry.name.utf8)
            var payload = entry.data
            var method: UInt16 = 0
            if entry.deflate {
                let capacity = entry.data.count + 128
                var buffer = [UInt8](repeating: 0, count: capacity)
                let written = entry.data.withUnsafeBytes { raw in
                    buffer.withUnsafeMutableBufferPointer { destination in
                        compression_encode_buffer(destination.baseAddress!, capacity,
                                                  raw.baseAddress!.assumingMemoryBound(to: UInt8.self),
                                                  entry.data.count, nil, COMPRESSION_ZLIB)
                    }
                }
                XCTAssertGreaterThan(written, 0)
                payload = Data(buffer[..<written])
                method = 8
            }
            let offset = out.count
            var local = Data()
            u32(0x0403_4B50, &local); u16(20, &local); u16(0, &local); u16(method, &local)
            u16(0, &local); u16(0, &local); u32(0, &local)
            u32(UInt32(payload.count), &local); u32(UInt32(entry.data.count), &local)
            u16(UInt16(nameBytes.count), &local); u16(0, &local)
            out.append(local); out.append(contentsOf: nameBytes); out.append(payload)
            var record = Data()
            u32(0x0201_4B50, &record); u16(20, &record); u16(20, &record); u16(0, &record); u16(method, &record)
            u16(0, &record); u16(0, &record); u32(0, &record)
            u32(UInt32(payload.count), &record); u32(UInt32(entry.data.count), &record)
            u16(UInt16(nameBytes.count), &record); u16(0, &record); u16(0, &record)
            u16(0, &record); u16(0, &record); u32(0, &record); u32(UInt32(offset), &record)
            central.append(record); central.append(contentsOf: nameBytes)
        }
        let centralOffset = out.count
        out.append(central)
        var end = Data()
        u32(0x0605_4B50, &end); u16(0, &end); u16(0, &end)
        u16(UInt16(entries.count), &end); u16(UInt16(entries.count), &end)
        u32(UInt32(central.count), &end); u32(UInt32(centralOffset), &end); u16(0, &end)
        out.append(end)
        return out
    }
}

// MARK: - Research round 0.1.13

final class ResearchRoundTests: XCTestCase {
    // SponsorBlock

    func testSponsorBlockParsesSegments() {
        let json = """
        [{"segment":[10.5,25.0],"category":"sponsor","UUID":"a","videoDuration":600},
         {"segment":[0,4.25],"category":"intro","UUID":"b","videoDuration":600},
         {"segment":[9,9],"category":"broken","UUID":"c","videoDuration":600}]
        """
        let segments = SponsorBlockService.parseSegments(Data(json.utf8))
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[0].category, "intro")
        XCTAssertEqual(segments[1].start, 10.5)
        XCTAssertEqual(SponsorBlockService.segment(at: 12, in: segments)?.category, "sponsor")
        XCTAssertNil(SponsorBlockService.segment(at: 24.9, in: segments))
        XCTAssertNil(SponsorBlockService.segment(at: 30, in: segments))
    }

    func testSponsorBlockNotFoundParsesEmpty() {
        XCTAssertTrue(SponsorBlockService.parseSegments(Data("Not Found".utf8)).isEmpty)
    }

    // Translation

    func testTranslateParsesLingvaAndLibreTranslate() {
        XCTAssertEqual(TranslateService.parseLingva(Data(#"{"translation":"Hola mundo","info":{"detectedSource":"en"}}"#.utf8)), "Hola mundo")
        XCTAssertEqual(TranslateService.parseLibreTranslate(Data(#"{"translatedText":"Bonjour"}"#.utf8)), "Bonjour")
        XCTAssertNil(TranslateService.parseLingva(Data(#"{"error":"nope"}"#.utf8)))
        XCTAssertNil(TranslateService.parseLibreTranslate(Data(#"{"error":"nope"}"#.utf8)))
    }

    func testTranslateChunksSplitLongText() {
        let paragraph = String(repeating: "Sentence one is here. ", count: 40)
        let text = (0..<5).map { _ in paragraph }.joined(separator: "\n")
        let chunks = TranslateService.chunks(of: text, maxLength: 300)
        XCTAssertGreaterThan(chunks.count, 3)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 300 })
        XCTAssertEqual(TranslateService.chunks(of: "short"), ["short"])
        XCTAssertEqual(TranslateService.chunks(of: "  "), [])
    }

    // Lemmy threads

    func testLemmyPostURLDetection() {
        let post = ForumService.lemmyPost(from: "https://lemmy.world/post/12345")
        XCTAssertEqual(post?.base, "https://lemmy.world")
        XCTAssertEqual(post?.id, "12345")
        XCTAssertNil(ForumService.lemmyPost(from: "https://lemmy.world/c/technology"))
        XCTAssertNil(ForumService.lemmyPost(from: "https://example.com/post/abc"))
    }

    func testLemmyParsesPostAndComments() {
        let postJSON = """
        {"post_view":{"post":{"id":7,"name":"A post","body":"Post body text",
        "url":"https://example.com/story"},"creator":{"name":"op"},"community":{"name":"tech"}}}
        """
        let parsed = ForumService.parsePost(Data(postJSON.utf8))
        XCTAssertEqual(parsed?.title, "A post")
        XCTAssertEqual(parsed?.body, "Post body text")

        let commentsJSON = """
        {"comments":[
          {"comment":{"id":1,"content":"Top level","path":"0.1"},"creator":{"name":"amy"}},
          {"comment":{"id":2,"content":"A reply","path":"0.1.2"},"creator":{"name":"bob"}},
          {"comment":{"id":3,"content":"Deep reply","path":"0.1.2.3"},"creator":{"name":"cy"}},
          {"comment":{"id":4,"content":"gone","path":"0.4","deleted":true},"creator":{"name":"dan"}}
        ]}
        """
        let comments = ForumService.parseComments(Data(commentsJSON.utf8))
        XCTAssertEqual(comments.count, 4)
        XCTAssertEqual(comments.map(\.depth), [0, 1, 2, 0])
        XCTAssertEqual(comments[3].text, "[deleted]")
        let thread = ForumService.Thread(title: "A post", body: "Post body text", comments: comments)
        let lines = ForumService.lines(for: thread)
        XCTAssertEqual(lines[0], "Post body text")
        XCTAssertEqual(lines[1], "Comment, amy: Top level")
        XCTAssertTrue(lines[2].contains("Reply, level 1, bob: A reply"))
    }

    // Awesome RSS catalogue

    func testAwesomeRSSMapsOPMLToResults() {
        let opml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <opml version="1.0"><body>
        <outline text="News" title="News">
          <outline type="rss" text="CBC Top Stories" title="CBC Top Stories" xmlUrl="https://example.com/cbc.xml"/>
        </outline>
        <outline type="rss" text="Solo Feed" title="Solo Feed" xmlUrl="https://example.com/solo.xml"/>
        </body></opml>
        """
        let entry = AwesomeRSSService.Entry(name: "Canada", path: "countries/with_category/Canada.opml", group: "Countries")
        let results = AwesomeRSSService.results(fromOPML: Data(opml.utf8), entry: entry)
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].title, "CBC Top Stories")
        XCTAssertEqual(results[0].website, "News")
        XCTAssertNil(results[1].website)
        XCTAssertEqual(results[0].source, "Awesome RSS: Canada")
        XCTAssertEqual(AwesomeRSSService.catalogue.count,
                       AwesomeRSSService.countries.count + AwesomeRSSService.topics.count)
        XCTAssertEqual(AwesomeRSSService.fileURL(for: entry)?.absoluteString.contains("Canada.opml"), true)
    }

    // YouTube video search (Innertube)

    func testYouTubeSearchParsesVideoRenderers() {
        let json = """
        {"contents":{"twoColumnSearchResultsRenderer":{"primaryContents":
        {"sectionListRenderer":{"contents":[{"itemSectionRenderer":{"contents":[
          {"videoRenderer":{"videoId":"abc123XYZ_-","title":{"runs":[{"text":"A Video"}]},
            "longBylineText":{"runs":[{"text":"A Channel"}]},
            "lengthText":{"simpleText":"12:34"},"publishedTimeText":{"simpleText":"3 days ago"}}},
          {"shelfRenderer":{"title":{"runs":[{"text":"Shelf"}]}}}
        ]}}]}}}}}
        """
        let results = YouTubeService.parseSearchResults(Data(json.utf8))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].videoID, "abc123XYZ_-")
        XCTAssertEqual(results[0].title, "A Video")
        XCTAssertEqual(results[0].channel, "A Channel")
        XCTAssertEqual(results[0].durationText, "12:34")
        XCTAssertEqual(results[0].watchURL, "https://www.youtube.com/watch?v=abc123XYZ_-")
    }

    // SoundCloud and Mixcloud subscription conversion

    func testSoundCloudProfileScrapesUserRSS() {
        XCTAssertTrue(SocialResolver.isSoundCloudProfile("https://soundcloud.com/someartist"))
        XCTAssertFalse(SocialResolver.isSoundCloudProfile("https://soundcloud.com/someartist/a-track"))
        let html = #"<html><meta content="soundcloud://sounds:1"><link href="https://soundcloud.com/x">urn soundcloud:users:9876543 end</html>"#
        XCTAssertEqual(SocialResolver.soundCloudFeedURL(fromProfileHTML: html),
                       "https://feeds.soundcloud.com/users/soundcloud:users:9876543/sounds.rss")
        XCTAssertNil(SocialResolver.soundCloudFeedURL(fromProfileHTML: "<html>no id</html>"))
    }

    func testMixcloudProfileConvertsToAPIList() {
        XCTAssertEqual(SocialResolver.feedURL(forPageURL: "https://www.mixcloud.com/someuser/"),
                       "https://api.mixcloud.com/someuser/cloudcasts/?limit=100")
    }

    func testMixcloudAPIParsesAsFeed() throws {
        let json = """
        {"data":[
          {"key":"/someuser/mix-one/","name":"Mix One","url":"https://www.mixcloud.com/someuser/mix-one/",
           "created_time":"2026-10-01T10:00:00Z","user":{"username":"someuser","name":"Some User"}},
          {"key":"/someuser/mix-two/","name":"Mix Two","url":"https://www.mixcloud.com/someuser/mix-two/",
           "created_time":"2026-10-20T10:00:00Z","user":{"username":"someuser","name":"Some User"}}
        ]}
        """
        let feed = try FeedParser.parse(data: Data(json.utf8),
                                        sourceURL: URL(string: "https://api.mixcloud.com/someuser/cloudcasts/?limit=100")!)
        XCTAssertEqual(feed.title, "Some User on Mixcloud")
        XCTAssertEqual(feed.entries.count, 2)
        XCTAssertEqual(feed.entries[0].guid, "/someuser/mix-one/")
        XCTAssertEqual(feed.entries[0].link, "https://www.mixcloud.com/someuser/mix-one/")
        XCTAssertNotNil(feed.entries[0].date)
        XCTAssertNil(feed.entries[0].mediaURL)
    }
}

// MARK: - YouTube account sign-in (0.1.14, SmartTube audit)

final class YouTubeAuthTests: XCTestCase {
    func testBaseJSURLFromTVPage() {
        let html = #"<script id="base-js" src="/s/_/kabuki/_/js/k=kabuki.base.en_US.X.O/am=AA/d=1/rs=ANjR/m=base"></script>"#
        XCTAssertEqual(YouTubeTVAuth.baseJSURL(fromTVPageHTML: html)?.absoluteString,
                       "https://www.youtube.com/s/_/kabuki/_/js/k=kabuki.base.en_US.X.O/am=AA/d=1/rs=ANjR/m=base")
        XCTAssertNil(YouTubeTVAuth.baseJSURL(fromTVPageHTML: "<html>no script</html>"))
    }

    func testClientCredentialsExtractionTakesFirstPair() {
        let js = """
        var a={clientId:"111111111111-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.apps.googleusercontent.com",clientSecret:"FIRSTSECRET1234567890"};
        var b={clientId:"222222222222-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.apps.googleusercontent.com",clientSecret:"SECONDSECRET"};
        """
        let credentials = YouTubeTVAuth.clientCredentials(fromBaseJS: js)
        XCTAssertEqual(credentials?.id, "111111111111-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.apps.googleusercontent.com")
        XCTAssertEqual(credentials?.secret, "FIRSTSECRET1234567890")
        XCTAssertNil(YouTubeTVAuth.clientCredentials(fromBaseJS: "no constants here"))
    }

    func testParseUserCode() {
        let json = """
        {"device_code":"long-device-code","user_code":"KSS-MXW-SVSG",
         "verification_url":"https://www.google.com/device","expires_in":1800,"interval":5}
        """
        let code = YouTubeTVAuth.parseUserCode(Data(json.utf8))
        XCTAssertEqual(code?.userCode, "KSS-MXW-SVSG")
        XCTAssertEqual(code?.deviceCode, "long-device-code")
        XCTAssertEqual(code?.interval, 5)
        XCTAssertNil(YouTubeTVAuth.parseUserCode(Data("{}".utf8)))
    }

    func testParseTokenOutcomes() {
        let success = #"{"access_token":"ya29.example","expires_in":3600,"refresh_token":"1//refresh","scope":"s","token_type":"Bearer"}"#
        XCTAssertEqual(YouTubeTVAuth.parseToken(Data(success.utf8)),
                       .success(accessToken: "ya29.example", refreshToken: "1//refresh", expiresIn: 3600))
        let refreshed = #"{"access_token":"ya29.new","expires_in":3599,"token_type":"Bearer"}"#
        XCTAssertEqual(YouTubeTVAuth.parseToken(Data(refreshed.utf8)),
                       .success(accessToken: "ya29.new", refreshToken: nil, expiresIn: 3599))
        XCTAssertEqual(YouTubeTVAuth.parseToken(Data(#"{"error":"authorization_pending"}"#.utf8)), .pending)
        XCTAssertEqual(YouTubeTVAuth.parseToken(Data(#"{"error":"slow_down"}"#.utf8)), .pending)
        XCTAssertEqual(YouTubeTVAuth.parseToken(Data(#"{"error":"access_denied"}"#.utf8)), .failed("access_denied"))
        XCTAssertEqual(YouTubeTVAuth.parseToken(Data(#"{"error":"expired_token"}"#.utf8)), .failed("expired_token"))
    }

    func testBrowseParsesGridVideoRenderers() {
        // TV browse shape: grid items with overlay durations.
        let json = """
        {
          "contents": {
            "tvBrowseRenderer": {
              "content": {
                "tvSurfaceContentRenderer": {
                  "content": {
                    "gridRenderer": {
                      "items": [
                        {
                          "gridVideoRenderer": {
                            "videoId": "grid1234567",
                            "title": {
                              "runs": [
                                {
                                  "text": "Grid Video"
                                }
                              ]
                            },
                            "shortBylineText": {
                              "runs": [
                                {
                                  "text": "Grid Channel"
                                }
                              ]
                            },
                            "publishedTimeText": {
                              "simpleText": "2 days ago"
                            },
                            "thumbnailOverlays": [
                              {
                                "thumbnailOverlayTimeStatusRenderer": {
                                  "text": {
                                    "simpleText": "8:12"
                                  }
                                }
                              }
                            ]
                          }
                        }
                      ]
                    }
                  }
                }
              }
            }
          }
        }
        """
        let results = YouTubeService.parseSearchResults(Data(json.utf8))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].videoID, "grid1234567")
        XCTAssertEqual(results[0].title, "Grid Video")
        XCTAssertEqual(results[0].channel, "Grid Channel")
        XCTAssertEqual(results[0].durationText, "8:12")
        XCTAssertEqual(results[0].publishedText, "2 days ago")
    }
}


/// Full-screen guard: iOS only runs an app at the device's native
/// resolution when the app declares a launch screen. Without one the
/// app is scaled into a legacy canvas and never fills the screen —
/// the iPhone 17 Pro letterboxing fixed in 0.1.15. If this test fails,
/// the launch screen declaration was lost; do not ship.
final class LaunchConfigurationTests: XCTestCase {
    func testAppDeclaresLaunchScreenForNativeFullScreen() {
        let info = Bundle.main.infoDictionary ?? [:]
        XCTAssertTrue(info["UILaunchScreen"] != nil || info["UILaunchStoryboardName"] != nil,
                      "No launch screen declared: iOS will letterbox the app instead of using the full screen.")
    }
}


/// Full-text extraction across split containers (0.1.16). News bodies
/// routinely live in sibling containers — a standfirst block, body
/// sections in separate wrappers, promo boxes in between — and reading
/// only the single winning container silently dropped the rest, which
/// is how Al Jazeera articles arrived incomplete. These fixtures pin
/// the Readability-style sibling append and its junk gates.
final class FullTextExtractionTests: XCTestCase {
    private func extractedText(_ html: String) -> String {
        HTMLText.articleBlocks(fromPage: html).map(\.text).joined(separator: "\n")
    }

    func testSplitBodyAcrossSiblingContainersIsFullyRecovered() {
        let html = """
        <html><body>
        <div class="page-wrap">
          <div class="top-nav"><ul>
            <li><a href="https://example.com/1">World news section home page link</a></li>
            <li><a href="https://example.com/2">Politics coverage and analysis link</a></li>
            <li><a href="https://example.com/3">Business markets data and reports link</a></li>
            <li><a href="https://example.com/4">Culture arts books and film link text</a></li>
            <li><a href="https://example.com/5">Sport results fixtures and tables link</a></li>
            <li><a href="https://example.com/6">Weather forecast for your region link</a></li>
            <li><a href="https://example.com/7">Video reports and documentaries link</a></li>
            <li><a href="https://example.com/8">Live blogs and breaking news link text</a></li>
          </ul></div>
          <div class="standfirst"><p>Standfirst marker sentence: the council decision, announced late on Monday evening, ends months of speculation about the harbour project, its funding, and the people who depend on the water.</p></div>
          <div class="article-body-text">
            <p>Body paragraph one marker, which explains what the council actually decided on Monday, and why the vote mattered so much to the residents of the harbour district.</p>
            <p>Body paragraph two marker, with reaction from the harbour authority, local fishers, business owners along the quay, and the provincial government minister.</p>
            <p>Body paragraph three marker, covering the full cost of the project, the timeline for construction work, the detours planned for ferries, and the next public meeting.</p>
            <p>Body paragraph four marker, noting the opposition response in the chamber, the legal challenge that may follow the vote, and what the mayor promised happens now.</p>
            <p>Body paragraph five marker, returning to the crews who work on the water every morning, and what the decision means for their boats, their buyers, and their season.</p>
          </div>
          <div class="promo-box"><p>Promo marker sentence: subscribe today for unlimited access to every story, every podcast, and the complete searchable archive of the paper, forever.</p></div>
          <div class="article-body-text">
            <p>Body paragraph six marker, closing the story with the date of the final vote, the margin recorded in the chamber, and the reaction from the public gallery.</p>
            <p>Body paragraph seven marker, an editor note explaining how the reporting was done, who was interviewed for the story, and how readers can respond to it.</p>
          </div>
        </div>
        </body></html>
        """
        let text = extractedText(html)
        XCTAssertTrue(text.contains("Standfirst marker sentence"), "standfirst sibling was dropped")
        XCTAssertTrue(text.contains("Body paragraph one marker"))
        XCTAssertTrue(text.contains("Body paragraph five marker"))
        XCTAssertTrue(text.contains("Body paragraph six marker"), "second body container was dropped")
        XCTAssertTrue(text.contains("Body paragraph seven marker"))
        XCTAssertFalse(text.contains("Promo marker sentence"), "promo sibling leaked into the article")
        XCTAssertFalse(text.contains("World news section home page link"), "navigation leaked into the article")
        let standfirst = text.range(of: "Standfirst marker sentence")!.lowerBound
        let firstBody = text.range(of: "Body paragraph one marker")!.lowerBound
        let lastBody = text.range(of: "Body paragraph seven marker")!.lowerBound
        XCTAssertTrue(standfirst < firstBody && firstBody < lastBody, "blocks out of document order")
    }

    func testSingleContainerArticleStillExtracts() {
        let html = """
        <html><body>
        <div class="site-header"><ul><li><a href="https://example.com/nav">Header navigation link label</a></li></ul></div>
        <main id="main-content-area"><div class="container container--article">
        <div class="wysiwyg wysiwyg--all-content">
        <p>Wysiwyg paragraph one marker, the opening of a wire story about the court ruling, with the judge quoted directly in the second sentence of the report.</p>
        <p>Wysiwyg paragraph two marker, adding the background of the case, the earlier hearings held in the spring, and the arguments made by both legal teams.</p>
        <p>Wysiwyg paragraph three marker, ending the story with the reaction from the family, the statement from the department, and the date of the appeal.</p>
        </div>
        </div></main>
        <div class="footer-block"><p>Footer marker sentence with the copyright line, the company registration details, and a long list of office addresses around the world.</p></div>
        </body></html>
        """
        let text = extractedText(html)
        XCTAssertTrue(text.contains("Wysiwyg paragraph one marker"))
        XCTAssertTrue(text.contains("Wysiwyg paragraph two marker"))
        XCTAssertTrue(text.contains("Wysiwyg paragraph three marker"))
        XCTAssertFalse(text.contains("Footer marker sentence"))
        XCTAssertGreaterThan(text.count, 300)
    }

    func testParagraphOutsideInnerWrapperIsNotCut() {
        // The old tightest-inner step replaced the winner with an inner
        // wrapper holding 75 percent of the text and lost the rest.
        let html = """
        <html><body>
        <div class="article-body">
          <div class="inner-wrap">
            <p>Inner paragraph one marker, setting out the announcement from the ministry, the figures released with it, and the immediate market reaction.</p>
            <p>Inner paragraph two marker, with the detail of the programme, the regions included in the first phase, and the eligibility rules for applicants.</p>
            <p>Inner paragraph three marker, quoting the critics of the scheme, the unions representing the workers, and the audit office that reviewed it.</p>
          </div>
          <p>Closing paragraph marker, the part of the story that used to vanish, summing up what changes on the first of the month and who to contact.</p>
        </div>
        </body></html>
        """
        let text = extractedText(html)
        XCTAssertTrue(text.contains("Inner paragraph one marker"))
        XCTAssertTrue(text.contains("Inner paragraph three marker"))
        XCTAssertTrue(text.contains("Closing paragraph marker"), "text outside the inner wrapper was cut")
    }
}

/// Video pages (0.1.18): a news video page has only a caption, so the
/// video is found for transcription and playback.
final class VideoPageTests: XCTestCase {
    func testPicksSmallestMP4FromEscapedArcStreams() {
        // Arc XP (The Globe and Mail) escapes slashes in its JSON.
        let html = "<script>Fusion.globalContent={\"streams\":["
            + "{\"stream_type\":\"ts\",\"url\":\"https:\\/\\/cdn.x\\/v\\/master.m3u8\"},"
            + "{\"stream_type\":\"mp4\",\"url\":\"https:\\/\\/cdn.x\\/v\\/file_1920x1080-5400.mp4\"},"
            + "{\"stream_type\":\"mp4\",\"url\":\"https:\\/\\/cdn.x\\/v\\/file_320x180-160.mp4\"}]}</script>"
        XCTAssertEqual(HTMLText.pageVideoURL(fromPage: html)?.absoluteString, "https://cdn.x/v/file_320x180-160.mp4")
    }

    func testFallsBackToHLSAndFindsNothingOnTextPages() {
        XCTAssertEqual(HTMLText.pageVideoURL(fromPage: "<video src=\"https://x.com/a/master.m3u8\"></video>")?.absoluteString,
                       "https://x.com/a/master.m3u8")
        XCTAssertNil(HTMLText.pageVideoURL(fromPage: "<article><p>Only words here.</p></article>"))
    }

    func testPageLanguageAndTranscriptParagraphs() {
        XCTAssertEqual(HTMLText.pageLanguage(fromPage: "<!doctype html><html class=\"x\" lang=\"en-CA\">"), "en-CA")
        let paragraphs = HTMLText.paragraphs(fromPhrases: Array(repeating: "Trade talks moved forward today.", count: 30), target: 200)
        XCTAssertGreaterThan(paragraphs.count, 1)
        XCTAssertTrue(paragraphs.allSatisfy { $0.text.hasSuffix(".") && !$0.isHeading })
    }
}

/// Apple Intelligence (0.1.17): the pure parts around the model calls.
final class AppleIntelligenceTests: XCTestCase {
    func testCleanOutputDropsMarkdownForVoiceOver() {
        let raw = "## Summary\n- **First** point\n\n* Second __point__\n• Third\n1. Numbered stays"
        XCTAssertEqual(AppleIntelligence.cleanOutput(raw),
                       "Summary\nFirst point\nSecond point\nThird\n1. Numbered stays")
    }

    func testEmptyNoteDetection() {
        XCTAssertTrue(AppleIntelligence.isEmptyNote("NONE"))
        XCTAssertTrue(AppleIntelligence.isEmptyNote(" none. "))
        XCTAssertTrue(AppleIntelligence.isEmptyNote(""))
        XCTAssertFalse(AppleIntelligence.isEmptyNote("The bridge closed on Monday."))
    }

    func testBriefingTextCapsArticlesAndSnippets() {
        let items = (1...5).map { (title: "Title \($0)", feed: $0 == 1 ? "" : "Feed", snippet: String(repeating: "x", count: 300)) }
        let text = AppleIntelligence.briefingText(for: items, limit: 3, snippetLength: 10)
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0], "Title 1. xxxxxxxxxx")
        XCTAssertEqual(lines[1], "Feed: Title 2. xxxxxxxxxx")
    }

    func testRecentWindowDetectsSpokenWindows() {
        let lastHour = AppleIntelligence.recentWindow(for: "Give me a summary of articles from the last hour")
        XCTAssertEqual(lastHour?.seconds, 3600)
        XCTAssertEqual(lastHour?.label, "the last hour")
        XCTAssertEqual(AppleIntelligence.recentWindow(for: "the last 1 hour")?.label, "the last hour")
        let threeHours = AppleIntelligence.recentWindow(for: "What happened in the past 3 hours?")
        XCTAssertEqual(threeHours?.seconds, 3 * 3600)
        XCTAssertEqual(threeHours?.label, "the last 3 hours")
        let minutes = AppleIntelligence.recentWindow(for: "Summarize the last 30 minutes")
        XCTAssertEqual(minutes?.seconds, 30 * 60)
        XCTAssertEqual(minutes?.label, "the last 30 minutes")
        XCTAssertNil(AppleIntelligence.recentWindow(for: "What did my feeds say about the election this week?"))
    }

    func testRecentWindowTodayRunsFromStartOfDay() {
        var components = DateComponents()
        components.year = 2026; components.month = 12; components.day = 5; components.hour = 12
        let noon = Calendar.current.date(from: components)!
        let today = AppleIntelligence.recentWindow(for: "Summarize today's articles", now: noon)
        XCTAssertEqual(today?.seconds, 12 * 3600)
        XCTAssertEqual(today?.label, "today")
    }

    /// A time-scoped question whose window is empty answers plainly
    /// instead of failing — and needs no model, so it answers even
    /// here, where the simulator has none. (The test library starts
    /// empty, so its last hour holds nothing.)
    func testLastHourQuestionWithEmptyWindowAnswersPlainly() async throws {
        // The hosted app installs the real store-backed provider at
        // launch (BlindRSSApp.init), so this test's premise — an
        // uninstalled provider reading every window empty — does not
        // hold on its own: any article another test left in the shared
        // store within the last hour makes askLibrary take the model
        // path and throw here, where the simulator has no model. Pin
        // the empty provider the premise needs.
        await MainActor.run { AppleIntelligence.recentItemsProvider = { _ in [] } }
        let answer = try await AppleIntelligence.askLibrary("Give me a summary of articles from the last hour")
        XCTAssertEqual(answer, "No articles arrived in the last hour.")
    }

    func testEmptyWindowAnswersPlainlyForHoursAndToday() async throws {
        // The empty-window answer needs "in" before a span label
        // ("the last 3 hours") but not before "today" — the missing
        // preposition was the 0.1.30 gate failure (the answer read
        // "No articles arrived the last hour.").
        await MainActor.run { AppleIntelligence.recentItemsProvider = { _ in [] } }
        let hours = try await AppleIntelligence.askLibrary("What happened in the past 3 hours?")
        XCTAssertEqual(hours, "No articles arrived in the last 3 hours.")
        let today = try await AppleIntelligence.askLibrary("Summarize today's articles")
        XCTAssertEqual(today, "No articles arrived today.")
    }

    func testVisualSearchRelevanceCountsSharedWords() {
        XCTAssertEqual(AppleIntelligence.relevance(of: "Golden Gate Bridge closes for repairs", to: ["Golden Gate Bridge"]), 3)
        XCTAssertEqual(AppleIntelligence.relevance(of: "A cat naps", to: ["dog"]), 0)
        // Short words ("a", "of") never count as a match.
        XCTAssertEqual(AppleIntelligence.relevance(of: "A day of rain", to: ["a", "of"]), 0)
    }

    func testPromptsCarryTheQuestionAndTitle() {
        XCTAssertTrue(AppleIntelligence.notesPrompt(for: .question("Who won?"), chunk: "text").contains("Who won?"))
        XCTAssertTrue(AppleIntelligence.finalPrompt(for: .summary, title: "Headline", text: "Body").contains("Title: Headline"))
        XCTAssertEqual(AppleIntelligence.Request.keyPoints.heading, "Key Points")
    }

    func testImageReferencesResolveSkipTrackersAndDuplicates() {
        let html = "<p><img src='/a.jpg' alt='A &amp; B'>"
            + "<img data-src=\"https://cdn.x/b.png\" src=\"data:image/gif;base64,AAA\">"
            + "<img src=\"https://t.x/p.gif\" width=\"1\" height=\"1\"><IMG SRC=\"/a.jpg\">"
            + "<img src=\"//cdn.x/c.webp\"></p>"
        let refs = AppleIntelligence.imageReferences(inHTML: html, baseURL: URL(string: "https://site.com/news/story"))
        XCTAssertEqual(refs.map(\.url.absoluteString), ["https://site.com/a.jpg", "https://cdn.x/b.png", "https://cdn.x/c.webp"])
        XCTAssertEqual(refs.first?.alt, "A & B")
        // Without the page address, relative sources are skipped and
        // absolute ones still count toward the limit.
        XCTAssertEqual(AppleIntelligence.imageReferences(inHTML: html, baseURL: nil, limit: 1).map(\.url.absoluteString),
                       ["https://cdn.x/b.png"])
    }

    /// iOS 27 features fail with a spoken message, never a crash, when
    /// the model cannot run (the test simulator has none).
    func testLibraryQuestionsAndImageDescriptionsFailCleanly() async {
        guard !AppleIntelligence.status.isAvailable else { return }
        do {
            _ = try await AppleIntelligence.askLibrary("What is new?")
            XCTFail("askLibrary should throw without a model")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        do {
            _ = try await AppleIntelligence.describeImages(html: "<img src=\"https://x.com/a.jpg\">", pageURL: "https://x.com/")
            XCTFail("describeImages should throw without a model")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }

    /// The test simulator has no Apple Intelligence model: every request
    /// must fail with the spoken status message, never crash or hang.
    func testUnavailableModelFailsWithStatusMessage() async {
        let status = AppleIntelligence.status
        XCTAssertFalse(status.message.isEmpty)
        guard !status.isAvailable else { return }
        do {
            _ = try await AppleIntelligence.run(.summary, title: "T", text: "Some text.")
            XCTFail("run should throw when the model is unavailable")
        } catch {
            XCTAssertEqual(error.localizedDescription, status.message)
        }
    }
}


/// Private Cloud Compute entitlement probe (0.1.19): the PCC model is
/// never attempted on a build whose provisioning profile lacks the
/// entitlement — without it, requests error, hang, or rate-limit in
/// ways indistinguishable from a dead feature.
final class PrivateCloudEntitlementTests: XCTestCase {
    func testProfileWithEntitlementGrants() {
        let profile = """
        <key>Entitlements</key><dict>
        <key>application-identifier</key><string>TEAM.org.serrebidev.BlindRSS</string>
        <key>com.apple.developer.private-cloud-compute</key><true/>
        </dict>
        """
        XCTAssertTrue(AppleIntelligence.profileGrantsPrivateCloud(profile))
    }

    func testDevelopmentProfileDoesNotGrant() {
        let profile = """
        <key>Entitlements</key><dict>
        <key>application-identifier</key><string>TEAM.org.serrebidev.BlindRSS</string>
        <key>get-task-allow</key><true/>
        </dict>
        """
        XCTAssertFalse(AppleIntelligence.profileGrantsPrivateCloud(profile))
        XCTAssertFalse(AppleIntelligence.profileGrantsPrivateCloud(""))
    }
}


/// Cloud attempt backoff (0.1.20): Private Cloud Compute is always
/// attempted first when it reports available — Brandon wants the
/// attempt, with the on-device model as the fallback — but a failure
/// backs off so a build that cannot use the cloud does not pay the
/// attempt on every request.
final class CloudBackoffTests: XCTestCase {
    func testEntitledBuildRetriesSoon() {
        XCTAssertEqual(AppleIntelligence.cloudBackoff(entitled: true), 60)
    }

    func testUnentitledBuildBacksOffAWeek() {
        XCTAssertEqual(AppleIntelligence.cloudBackoff(entitled: false), 7 * 24 * 3600)
    }
}

/// Desktop site rules, fetch fallbacks and ID3 show notes (parity port 2026-11-30).
final class SiteRulesParityTests: XCTestCase {
    private let para = String(repeating: "This is a long paragraph of real article text, with commas, to score. ", count: 3)

    private func texts(_ html: String, _ url: String) -> [String] {
        HTMLText.articleBlocks(fromPage: html, url: url).map(\.text)
    }

    func testSkyInlineWidgetDroppedProseKept() {
        let page = "<html><body><article><p>\(para) Before.</p><p><strong>More from Sky News:</strong><br><a href='/a'>Musk pledges shares</a><br><a href='/b'>Crater left after test</a></p><p>\(para) After.</p><p>He said More from Sky News: is a label people know, in a sentence.</p></article></body></html>"
        let out = texts(page, "https://news.sky.com/story/x-13618113")
        XCTAssertTrue(out.contains { $0.hasSuffix("Before.") } && out.contains { $0.hasSuffix("After.") })
        XCTAssertFalse(out.contains { $0.contains("Musk pledges") })
        XCTAssertTrue(out.contains { $0.contains("in a sentence") })
    }

    func testSkyTrailingFooterTruncated() {
        let page = "<html><body><article><p>\(para) Body.</p><h2>More from Sky News</h2><p>Some teaser headline that is long enough to keep.</p></article></body></html>"
        XCTAssertEqual(texts(page, "https://news.sky.com/story/1").last?.hasSuffix("Body."), true)
    }

    func testCSSQuizRemovedSinglePollKept() {
        func radios(_ name: String) -> String { "<input type=\"radio\" name=\"\(name)\"><label>A</label><input type=radio name=\(name)>" }
        let quiz = "<html><body><article><p>\(para) Real.</p><div class=\"vq\">\(radios("q1"))\(radios("q2"))\(radios("q3"))<section><p>\(para) Quiz explanation.</p></section></div></article></body></html>"
        let out = texts(quiz, "https://www.howtogeek.com/x")
        XCTAssertFalse(out.contains { $0.contains("Quiz explanation") })
        XCTAssertTrue(out.contains { $0.contains("Real.") })
        let poll = "<html><body><article><p>\(para) Real.</p><div class=\"poll\">\(radios("p1"))<p>\(para) Poll text.</p></div></article></body></html>"
        XCTAssertTrue(texts(poll, "https://example.com/x").contains { $0.contains("Poll text") })
    }

    func testRegisterStoryArticleWithoutKicker() {
        let page = "<html><body><article class='teaser'><p>Short teaser one about stuff that is fine.</p></article><article><p>Security</p><p>\(para) Story one.</p><p>\(para) Story two.</p></article></body></html>"
        let out = texts(page, "https://www.theregister.com/2026/11/30/x/")
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out.first?.hasSuffix("Story one."), true)
    }

    func testPromoTailsAndProfileSections() {
        let google = "<html><body><article><p>\(para) Body.</p><p>Join 9to5Google Pro to get more stories and perks today.</p><p>\(para) promo tail.</p></article></body></html>"
        XCTAssertEqual(texts(google, "https://9to5google.com/2026/x").count, 1)
        let rebel = "<html><body><article><p>\(para) Body.</p><section class=\"posts-profile x\"><p>\(para) Author bio.</p></section></article></body></html>"
        XCTAssertFalse(texts(rebel, "https://www.rebelnews.com/x").contains { $0.contains("Author bio") })
        XCTAssertTrue(texts(rebel, "https://example.com/x").contains { $0.contains("Author bio") })
    }

    func testFallbackParsers() {
        XCTAssertEqual(FetchFallbacks.skyTranslateURL("https://news.sky.com/story/x-1")?.absoluteString,
                       "https://news-sky-com.translate.goog/story/x-1?_x_tr_sl=auto&_x_tr_tl=en&_x_tr_hl=en")
        XCTAssertNil(FetchFallbacks.skyTranslateURL("https://example.com/a"))
        XCTAssertEqual(FetchFallbacks.jinaURL("https://example.com/a")?.absoluteString, "https://r.jina.ai/http://example.com/a")
        XCTAssertEqual(FetchFallbacks.jinaText("Title: x\nMarkdown Content:\n# Title\n![img](i.png)\nSee [the docs](https://d) here\n* **bold** text"),
                       "Title\nSee the docs here\nbold text")
        let long = Array(repeating: "word", count: 80).joined(separator: " ")
        XCTAssertEqual(FetchFallbacks.smryText("event: s\ndata: {\"s\":1}\ndata: {\"article\":{\"textContent\":\"\(long)\"}}\n"), long)
        XCTAssertNil(FetchFallbacks.smryText("data: {\"article\":{\"textContent\":\"short\"}}"))
        let lookup = Data("{\"archived_snapshots\":{\"closest\":{\"available\":true,\"url\":\"http://web.archive.org/web/20250101000000/https://example.com/a\"}}}".utf8)
        XCTAssertEqual(FetchFallbacks.waybackSnapshots(lookup).map(\.absoluteString),
                       ["https://web.archive.org/web/20250101000000id_/https://example.com/a",
                        "https://web.archive.org/web/20250101000000/https://example.com/a"])
        XCTAssertTrue(FetchFallbacks.looksGated("<title>Just a moment</title> Performing security verification"))
        XCTAssertFalse(FetchFallbacks.looksGated("<p>About Cloudflare.</p>"))
    }

    private func frame(_ id: String, _ body: [UInt8]) -> [UInt8] {
        let n = body.count
        return Array(id.utf8) + [UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF), 0, 0] + body
    }
    private func tag(_ frames: [[UInt8]]) -> [UInt8] {
        let body = frames.flatMap { $0 }
        let n = body.count
        return [0x49, 0x44, 0x33, 3, 0, 0, UInt8(n >> 21 & 0x7F), UInt8(n >> 14 & 0x7F), UInt8(n >> 7 & 0x7F), UInt8(n & 0x7F)] + body
    }

    func testID3ShowNotes() {
        let notes = "Episode notes: we talk about screen readers and much more."
        let t = tag([frame("TIT2", [3] + Array("Episode 12".utf8)),
                     frame("TPE1", [1] + Array("Host Name".data(using: .utf16)!)),
                     frame("COMM", [0] + Array("eng".utf8) + [0] + Array("short".utf8)),
                     frame("COMM", [1] + Array("eng".utf8) + Array("".data(using: .utf16)!) + [0, 0] + Array(notes.data(using: .utf16)!)),
                     frame("TXXX", [3] + Array("iTunNORM".utf8) + [0] + Array(String(repeating: "x", count: 200).utf8))])
        XCTAssertEqual(ID3Notes.tagLength(Array(t.prefix(10))), t.count)
        XCTAssertEqual(ID3Notes.parse(t), ID3Notes.Notes(title: "Episode 12", author: "Host Name", content: notes))
        let html = ID3Notes.parse(tag([frame("TXXX", [3] + Array("Show Notes".utf8) + [0] + Array("<p>Notes with <a href='x'>a link</a>.</p>".utf8))]))
        XCTAssertEqual(html.map(ID3Notes.blocks)?.first?.text, "Notes with a link.")
        XCTAssertNil(ID3Notes.parse(tag([frame("TIT2", [3] + Array("t".utf8))])))
        XCTAssertTrue(ID3Notes.isMP3("https://c.example/ep.mp3?x=1"))
        XCTAssertFalse(ID3Notes.isMP3("https://c.example/ep.m4a"))
    }
}

/// Private Cloud Compute attempt decision: with 0.1.20's try-first
/// restored on every build, Summarize crashed the app on an AltStore
/// build (no PCC entitlement) — the cloud model object on a build
/// Apple has not approved is a trap, and no timeout or backoff can
/// contain a trap. The attempt is gated on the entitlement again;
/// these tests pin the decision so the gate cannot silently reopen.
final class PrivateCloudAttemptTests: XCTestCase {
    private let past = Date(timeIntervalSince1970: 1_000)
    private let now = Date(timeIntervalSince1970: 2_000)
    private let future = Date(timeIntervalSince1970: 3_000)

    func testUnentitledBuildNeverAttempts() {
        // Available model, setting on, backoff long past: still no
        // attempt. This is the crash configuration.
        XCTAssertFalse(AppleIntelligence.shouldAttemptPrivateCloud(
            entitled: false, enabled: true, retryAfter: past, now: now, modelAvailable: true))
    }

    func testEntitledBuildAttemptsWhenAllClear() {
        XCTAssertTrue(AppleIntelligence.shouldAttemptPrivateCloud(
            entitled: true, enabled: true, retryAfter: past, now: now, modelAvailable: true))
    }

    func testEntitledBuildWaitsOutBackoff() {
        XCTAssertFalse(AppleIntelligence.shouldAttemptPrivateCloud(
            entitled: true, enabled: true, retryAfter: future, now: now, modelAvailable: true))
    }

    func testSettingOffMeansNoAttempt() {
        XCTAssertFalse(AppleIntelligence.shouldAttemptPrivateCloud(
            entitled: true, enabled: false, retryAfter: past, now: now, modelAvailable: true))
    }

    func testUnavailableModelMeansNoAttempt() {
        XCTAssertFalse(AppleIntelligence.shouldAttemptPrivateCloud(
            entitled: true, enabled: true, retryAfter: past, now: now, modelAvailable: false))
    }
}


/// Podcast playback: episodes whose media is served over plain
/// http:// — still a large share of podcast enclosures, directly or
/// through a redirect — failed to load at all, because the app
/// declared no App Transport Security exception and AVPlayer obeys
/// ATS. The parser half (the http:// address survives parsing as the
/// episode's media) and the plist half (the media-only exception is
/// declared) are both pinned here; either one missing breaks playback
/// for those podcasts again.
final class PodcastPlaybackTests: XCTestCase {
    func testHTTPEnclosureParsesToMediaURL() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel>
        <title>HTTP Podcast</title><link>https://example.com</link>
        <item><title>Episode HTTP</title><link>https://example.com/1</link>
        <guid>ep-http</guid><pubDate>Mon, 20 Oct 2026 07:00:00 GMT</pubDate>
        <description>Notes</description>
        <enclosure url="http://media.example.com/ep1.mp3" type="audio/mpeg" length="123"/>
        </item></channel></rss>
        """
        let feed = try FeedParser.parse(data: Data(xml.utf8), sourceURL: URL(string: "https://example.com/feed.xml")!)
        XCTAssertEqual(feed.entries[0].mediaURL, "http://media.example.com/ep1.mp3")
        XCTAssertEqual(feed.entries[0].mediaType, "audio/mpeg")
    }

    /// The test bundle is hosted by the app (TEST_HOST), so
    /// Bundle.main is the app bundle and its Info.plist is the one
    /// that ships.
    func testMediaPlaybackAllowsPlainHTTP() {
        let ats = Bundle.main.infoDictionary?["NSAppTransportSecurity"] as? [String: Any]
        XCTAssertEqual(ats?["NSAllowsArbitraryLoadsInMedia"] as? Bool, true,
                       "NSAllowsArbitraryLoadsInMedia must be set or http:// podcast enclosures cannot load")
        // The exception is media-only: the blanket allowance that
        // would also loosen feed fetching must stay off.
        XCTAssertNil(ats?["NSAllowsArbitraryLoads"])
    }
}


/// The article list's row prefetch skips its main-thread HTML strip
/// when the full-text cache already holds the article (the Back-button
/// lag fix): rows re-appear on every return to the list, and stripping
/// again bought nothing. These tests pin the store/lookup round trip
/// the skip is predicated on.
@MainActor
final class FullTextCacheTests: XCTestCase {
    func testStoredBlocksAreFoundByLookup() {
        let cache = FullTextCache()
        XCTAssertNil(cache.blocks(for: "feed:1"))
        cache.store([ReaderBlock(isHeading: false, text: "Body text")], for: "feed:1")
        XCTAssertEqual(cache.blocks(for: "feed:1")?.first?.text, "Body text")
        XCTAssertNil(cache.blocks(for: "feed:2"))
    }
}

/// Full-text recovery improvements: the failure classes behind "full
/// text isn't working on many sites" — publishers who keep the article
/// in JSON-LD while the visible page is a shell, bodies written without
/// <p> markup, table layouts, consent walls, and the sites the generic
/// scorer gets wrong, which fivefilters rules name directly.
final class FullTextImprovementTests: XCTestCase {
    private func extractedText(_ html: String, _ url: String = "") -> String {
        HTMLText.articleBlocks(fromPage: html, url: url).map(\.text).joined(separator: "\n")
    }

    private func withRules(_ text: String, _ body: () -> Void) {
        FTRRuleStore.testText = text
        defer { FTRRuleStore.testText = nil }
        body()
    }

    func testJSONLDArticleBodyBeatsVisibleTeaser() {
        let body = "Embedded paragraph one marker, the full wire story about the ferry decision, with the council vote, the funding split, and the harbour authority response all spelled out in detail.\n\n"
            + "Embedded paragraph two marker, continuing with the reaction from the crews, the buyers at the morning market, and the provincial minister responsible for the file.\n\n"
            + "Embedded paragraph three marker, closing with the construction timeline, the detour plan for the winter schedule, and the date of the next public meeting."
        // JSON strings escape newlines; the page carries backslash-n.
        let jsonBody = body.replacingOccurrences(of: "\n", with: "\\n")
        let html = """
        <html><head><script type="application/ld+json">{"@context":"https://schema.org","@type":"NewsArticle","headline":"Ferry decision","articleBody":"\(jsonBody)"}</script></head>
        <body><div class="shell"><p>Teaser marker only, a short preview of the story that the site shows before its scripts run and the rest of the page loads.</p></div></body></html>
        """
        let text = extractedText(html)
        XCTAssertTrue(text.contains("Embedded paragraph one marker"), "JSON-LD articleBody was not used")
        XCTAssertTrue(text.contains("Embedded paragraph three marker"))
    }

    func testJSONLDArticleBodyWithMarkupExtractsParagraphs() {
        let html = """
        <html><head><script type="application/ld+json">{"@type":"Article","articleBody":"<p>Markup paragraph one marker, the opening of the embedded story, long enough to count as real article text on its own.</p><p>Markup paragraph two marker, the rest of the embedded story, with the quotes and the figures the desk published.</p>"}</script></head>
        <body><div class="shell"><p>Shell marker text that is all the visible page offers, a brief stand-in while the application loads its content.</p></div></body></html>
        """
        let text = extractedText(html)
        XCTAssertTrue(text.contains("Markup paragraph one marker"))
        XCTAssertTrue(text.contains("Markup paragraph two marker"))
        XCTAssertFalse(text.contains("<p>"), "markup was read out as text")
    }

    func testParagraphLessDivBodyExtracts() {
        let html = """
        <html><body>
        <div class="sidebar"><p>Most read marker headline about a celebrity story that readers clicked on yesterday morning.</p><p>Most read marker headline about a storm that knocked out power to homes across the valley.</p><p>Most read marker headline about a hockey trade that surprised the fans at the arena.</p></div>
        <div class="story-text">Bare div paragraph one marker, the council story written without any paragraph markup at all, just text and line breaks between the chunks of the report.<br><br>Bare div paragraph two marker, with the reaction from the harbour authority and the fishers who tie up along the quay each morning.<br><br>Bare div paragraph three marker, ending with the timeline for the work, the cost to the city, and the date the ferries change their route.</div>
        </body></html>
        """
        let text = extractedText(html)
        XCTAssertTrue(text.contains("Bare div paragraph one marker"), "paragraph-less body was not recovered")
        XCTAssertTrue(text.contains("Bare div paragraph three marker"))
        XCTAssertFalse(text.contains("Most read marker"), "sidebar headlines beat the story")
    }

    func testTableLayoutBodyExtracts() {
        let html = """
        <html><body><table><tr>
        <td class="navcell"><a href="/a">Section home link label</a><br><a href="/b">Another section link</a><br><a href="/c">Yet another section link</a></td>
        <td class="contentcell">Table body paragraph one marker, a full story laid out in a table cell the way sites were built years ago, with no paragraph tags anywhere in the cell. Table body paragraph two marker, continuing the same story with the background, the quotes from the officials involved, and the numbers from the report. Table body paragraph three marker, finishing with what happens next and when the decision takes effect for everyone.</td>
        </tr></table></body></html>
        """
        let text = extractedText(html)
        XCTAssertTrue(text.contains("Table body paragraph one marker"), "table-cell body was not recovered")
        XCTAssertTrue(text.contains("Table body paragraph three marker"))
        XCTAssertFalse(text.contains("Section home link label"))
    }

    func testConsentWallDoesNotBeatArticle() {
        let legal = String(repeating: "We and our partners store and access information on your device, such as cookies, and process personal data for advertising and content measurement purposes. ", count: 3)
        let html = """
        <html><body>
        <div class="onetrust-consent-sdk"><p>\(legal)</p><p>\(legal)</p></div>
        <div class="article-body"><p>Consent story paragraph one marker, the actual article about the transit plan, with the routes, the fares, and the start date for the new service.</p><p>Consent story paragraph two marker, with the reaction from riders, the union, and the mayor, and the cost of the first phase of the work.</p></div>
        </body></html>
        """
        let text = extractedText(html)
        XCTAssertTrue(text.contains("Consent story paragraph one marker"))
        XCTAssertFalse(text.contains("store and access information"), "consent wall text was read as the article")
    }

    func testFTRBodyRuleNamesTheStoryContainer() {
        let rules = """
        # host: example-news.test
        body: //div[@id='story-body']
        strip: //div[@class='sign-in-gate']
        strip_id_or_class: newsletter-box
        """
        withRules(rules) {
            let comment = String(repeating: "A reader comment paragraph, long and opinionated, with commas, history, and strong feelings about the harbour. ", count: 2)
            let html = """
            <html><body>
            <div class="comments"><p>\(comment)</p><p>\(comment)</p></div>
            <div id="story-body"><p>Ruled story paragraph one marker, the report the rule names directly, with the decision, the vote count, and the reaction in the chamber.</p><div class="sign-in-gate"><p>Gate marker text asking readers to sign in to keep reading this story for free.</p></div><div class="newsletter-box"><p>Newsletter marker text asking for an email address in exchange for a daily briefing.</p></div><p>Ruled story paragraph two marker, the rest of the report, with the timeline and the next steps the council announced.</p></div>
            </body></html>
            """
            let text = extractedText(html, "https://example-news.test/story")
            XCTAssertTrue(text.contains("Ruled story paragraph one marker"), "body rule did not select the story")
            XCTAssertTrue(text.contains("Ruled story paragraph two marker"))
            XCTAssertFalse(text.contains("reader comment paragraph"), "the longer comments beat the body rule")
            XCTAssertFalse(text.contains("Gate marker"), "strip rule was not applied")
            XCTAssertFalse(text.contains("Newsletter marker"), "strip_id_or_class was not applied")
        }
    }

    func testFTRClassTokenPredicateDoesNotMatchLongerClass() {
        let rules = """
        # host: tokens.test
        body: //div[contains(concat(' ',normalize-space(@class),' '),' story-body ')]
        """
        withRules(rules) {
            let other = String(repeating: "A different container of text that shares a class prefix, with plenty of words, commas, and detail to compete. ", count: 3)
            let html = """
            <html><body>
            <div class="story-body-extra"><p>\(other)</p></div>
            <div class="wrap story-body main"><p>Token story marker paragraph, the container whose class carries the exact token the rule names, with the report itself inside.</p><p>Token story marker paragraph two, the remainder of the report, with the figures and the closing quote from the chief.</p></div>
            </body></html>
            """
            let text = extractedText(html, "https://tokens.test/story")
            XCTAssertTrue(text.contains("Token story marker paragraph"), "class-token rule did not match")
            XCTAssertFalse(text.contains("different container of text"), "token matched a longer class name")
        }
    }

    func testFTRPositionalAndUnionPatterns() {
        let rules = """
        # host: multi.test
        body: (//div[@class='article-part'])[1] | //div[@id='article-tail']
        """
        withRules(rules) {
            let filler = String(repeating: "Second part filler text that the positional rule must skip, however long and detailed it gets here. ", count: 4)
            let html = """
            <html><body>
            <main><div class="article-part"><p>First part marker paragraph, the opening of the story the positional rule selects, with its own complete account of the announcement.</p></div>
            <div id="article-tail"><p>Tail marker paragraph, the closing section the union adds, with the final details of the story and the sign-off from the desk.</p></div></main>
            <div class="rail"><div class="article-part"><p>\(filler)</p></div></div>
            </body></html>
            """
            let text = extractedText(html, "https://multi.test/story")
            XCTAssertTrue(text.contains("First part marker paragraph"))
            XCTAssertTrue(text.contains("Tail marker paragraph"), "union alternative did not match")
            XCTAssertFalse(text.contains("Second part filler"), "positional [1] was not honoured")
        }
    }

    func testSingleAndNextPageLinksFromRules() {
        let rules = """
        # host: paged.test
        single_page_link: //a[contains(@href, '?view=print')]
        next_page_link: //a[@rel='next']
        """
        withRules(rules) {
            let html = "<html><body><p>Story</p><a href=\"/story?view=print\">Print version</a><a rel=\"next\" href=\"/story/2\">Next</a></body></html>"
            XCTAssertEqual(HTMLText.singlePageURL(fromPage: html, pageURL: "https://paged.test/story")?.absoluteString,
                           "https://paged.test/story?view=print")
            XCTAssertEqual(HTMLText.nextPageURL(fromPage: html, pageURL: "https://paged.test/story")?.absoluteString,
                           "https://paged.test/story/2")
        }
    }

    func testAMPLinkIsFound() {
        let html = "<html><head><link rel=\"amphtml\" href=\"https://amp.test/story/amp\"></head><body><p>Shell.</p></body></html>"
        XCTAssertEqual(HTMLText.ampURL(fromPage: html, base: "https://amp.test/story")?.absoluteString,
                       "https://amp.test/story/amp")
        XCTAssertNil(HTMLText.ampURL(fromPage: "<html><body><p>Plain.</p></body></html>", base: "https://amp.test/story"))
    }

    func testJSONLDWithNonASCIIBeforeScriptExtracts() {
        // İ (U+0130) lowercases to two characters, so indices taken
        // from a lowercased copy of the page no longer slice the
        // original: the embedded block was lost and only the teaser
        // survived.
        let body = "Embedded paragraph marker, the full wire story about the ferry decision, with the council vote, the funding split, the harbour authority response, the reaction from the crews, and the construction timeline all spelled out in detail for the reader."
        let html = """
        <html><head><title>İstanbul ferry decision</title><script type="application/ld+json">{"@context":"https://schema.org","@type":"NewsArticle","headline":"Ferry decision","articleBody":"\(body)"}</script></head>
        <body><div class="shell"><p>Teaser marker only, a short preview of the story that the site shows before its scripts run and the rest of the page loads.</p></div></body></html>
        """
        let text = extractedText(html)
        XCTAssertTrue(text.contains("Embedded paragraph marker"), "JSON-LD block after a non-ASCII title was not used")
        XCTAssertFalse(text.contains("Teaser marker"), "teaser beat the embedded article")
    }

    func testAMPLinkWithNonASCIITitleFound() {
        let html = "<html><head><title>İstanbul story</title><link rel=\"amphtml\" href=\"https://amp.test/story/amp\"></head><body><p>Shell.</p></body></html>"
        XCTAssertEqual(HTMLText.ampURL(fromPage: html, base: "https://amp.test/story")?.absoluteString,
                       "https://amp.test/story/amp")
    }

    func testFTRStripPositionalOnlyRemovesFirstDivList() {
        // The bundled Verge rule //*[@id="content"]/div[1]/ul: the [1]
        // belongs to the div step, so only the list under the first
        // direct div child is stripped — never the article lists under
        // the second child.
        let rules = """
        # host: verge.test
        strip: //*[@id="content"]/div[1]/ul
        """
        withRules(rules) {
            let html = """
            <html><body><div id="content">
            <div><ul><li>First list item marker, a navigation list under the first child that the strip rule should remove entirely from the story.</li></ul></div>
            <div><p>Article paragraph one marker, the real story, with the decision, the vote count, and the reaction in the chamber, long enough to stand as article text on its own.</p><ul><li>Article list item marker, a list of points inside the story that must survive because it sits under the second child.</li></ul><p>Article paragraph two marker, continuing the report with the timeline and the next steps the council announced for the coming weeks.</p></div>
            </div></body></html>
            """
            let text = extractedText(html, "https://verge.test/story")
            XCTAssertFalse(text.contains("First list item marker"), "positional strip removed more than the first div's list")
            XCTAssertTrue(text.contains("Article list item marker"), "article list under the second div was stripped")
            XCTAssertTrue(text.contains("Article paragraph one marker"))
        }
    }

    func testFTRBodyRuleStepPositionalSelectsSecondDiv() {
        // A [n] on a middle step of a body rule names that child, not
        // the nth match in the document.
        let rules = """
        # host: steppos.test
        body: //div[@id='content']/div[2]
        """
        withRules(rules) {
            let html = """
            <html><body><div id="content">
            <div><p>First div paragraph marker, a long opening section that the positional body rule must skip, with its own complete account of the announcement, the reaction from the chamber, and the funding split behind the decision.</p></div>
            <div><p>Second div paragraph marker, the section the body rule selects, with the decision, the vote count, the reaction in the chamber, and the timeline for the work ahead, all spelled out in full detail here.</p></div>
            </div></body></html>
            """
            let text = extractedText(html, "https://steppos.test/story")
            XCTAssertTrue(text.contains("Second div paragraph marker"), "step positional did not select the second div")
            XCTAssertFalse(text.contains("First div paragraph marker"), "first div leaked past the positional body rule")
        }
    }

    func testSinglePageLinkFromLinkElement() {
        // The bundled NYTimes single-page selector names a <link> in
        // the head; void elements were dropped from the tree, so it
        // could never match and extraction stayed on the partial page.
        let rules = """
        # host: nytimes.test
        single_page_link: //link[contains(@href, 'pagewanted=all')]
        """
        withRules(rules) {
            let html = "<html><head><link href=\"/story?pagewanted=all\"></head><body><p>Story part one.</p></body></html>"
            XCTAssertEqual(HTMLText.singlePageURL(fromPage: html, pageURL: "https://nytimes.test/story")?.absoluteString,
                           "https://nytimes.test/story?pagewanted=all")
        }
    }

    func testBundledRulesParseAndCompile() {
        let rules = FTRRuleParser.parse(SiteRulesData.bundledText)
        XCTAssertGreaterThanOrEqual(rules.count, 30)
        XCTAssertFalse(rules["theguardian.com"]?.body.isEmpty ?? true)
        XCTAssertFalse(rules["bbc.co.uk"]?.body.isEmpty ?? true)
        var total = 0, compiled = 0
        for (host, rule) in rules {
            // Body rules are the load-bearing ones: every one must
            // compile, or that host silently loses its named container.
            for pattern in rule.body {
                XCTAssertFalse(FTREngine.compile(pattern).isEmpty,
                               "\(host): body pattern outside the supported subset: \(pattern)")
            }
            // Strip and link patterns are best-effort (a few upstream
            // rules use axis steps the subset leaves out); nearly all
            // must compile.
            for pattern in rule.body + rule.strip + rule.singlePageLink + rule.nextPageLink {
                total += 1
                if !FTREngine.compile(pattern).isEmpty { compiled += 1 }
            }
        }
        XCTAssertGreaterThanOrEqual(Double(compiled) / Double(total), 0.9,
                                    "only \(compiled)/\(total) bundled patterns compile")
    }
}

/// Answers every request with a canned status and body, and records
/// what was sent, so hosted sign-in tests never touch the network.
final class FakeProviderProtocol: URLProtocol {
    static var status = 200
    static var body = Data()
    static var lastRequest: URLRequest?
    static var lastBody = Data()
    /// Routed fake provider (#7): answers by request and body, and
    /// every request is recorded so writes can be asserted exactly.
    static var handler: ((URLRequest, Data) -> (Int, Data))?
    static var recorded: [(request: URLRequest, body: Data)] = []
    /// Per-request answers and a request log for multi-call flows
    /// (#8); nil keeps the single canned status and body above.
    static var responder: ((URLRequest) -> (Int, Data))?
    static var requests: [(method: String, url: String, body: Data)] = []

    static func reset() {
        status = 200
        body = Data()
        lastRequest = nil
        lastBody = Data()
        handler = nil
        recorded = []
        responder = nil
        requests = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lastRequest = request
        Self.lastBody = Data()
        if let body = request.httpBody {
            Self.lastBody = body
        } else if let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            stream.close()
            Self.lastBody = data
        }
        Self.recorded.append((request, Self.lastBody))
        Self.requests.append((request.httpMethod ?? "", request.url?.absoluteString ?? "", Self.lastBody))
        let (status, body) = Self.handler?(request, Self.lastBody)
            ?? Self.responder?(request) ?? (Self.status, Self.body)
        let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                       httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Permanent-deletion tombstones (#9): direct permanent deletion and
/// purge from Deleted Articles keep a stripped, feed-scoped suppression
/// record, so refresh and hosted sync never resurrect an item still
/// present upstream, while soft-delete restore keeps working.
final class PermanentDeletionTombstoneTests: XCTestCase {
    private var savedDeleteBehavior: String?
    private var hadDeleteBehavior = false

    override func setUp() {
        super.setUp()
        hadDeleteBehavior = UserDefaults.standard.object(forKey: "deleteBehavior") != nil
        savedDeleteBehavior = UserDefaults.standard.string(forKey: "deleteBehavior")
    }

    override func tearDown() {
        if hadDeleteBehavior {
            UserDefaults.standard.set(savedDeleteBehavior, forKey: "deleteBehavior")
        } else {
            UserDefaults.standard.removeObject(forKey: "deleteBehavior")
        }
        super.tearDown()
    }

    @MainActor
    private func makeContainer() throws -> ModelContainer {
        try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                           DeletedArticle.self, FilterRule.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func entry(_ guid: String, link: String, title: String? = nil) -> ParsedEntry {
        ParsedEntry(guid: guid, title: title ?? "Article \(guid)", link: link,
                    contentHTML: "<p>Body \(guid)</p>", summaryHTML: "Summary \(guid)",
                    author: "Author \(guid)", dateRaw: "", date: nil,
                    mediaURL: "https://example.com/\(guid).mp3",
                    mediaType: "audio/mpeg", chapterURL: nil)
    }

    @MainActor
    private func makeFeed(_ id: String, in context: ModelContext) -> Feed {
        let feed = Feed(id: id, url: id, title: "Feed \(id)")
        context.insert(feed)
        return feed
    }

    @MainActor
    private func rows(in context: ModelContext) throws -> [DeletedArticle] {
        try context.fetch(FetchDescriptor<DeletedArticle>())
    }

    @MainActor
    func testDirectPermanentDeletionStaysOutOfRefresh() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = LibraryStore()
        let feed = makeFeed("https://a.example/feed", in: context)
        let entries = [entry("one", link: "https://a.example/one"),
                       entry("two", link: "https://a.example/two")]
        XCTAssertEqual(store.merge(entries: entries, into: feed, in: context).added, 2)
        try context.save()

        UserDefaults.standard.set("permanent", forKey: "deleteBehavior")
        let doomed = try XCTUnwrap(feed.articles.first { $0.id.hasSuffix(":one") })
        store.deleteArticle(doomed, in: context)

        let row = try XCTUnwrap(rows(in: context).first)
        XCTAssertEqual(try rows(in: context).count, 1)
        XCTAssertTrue(row.purged)
        XCTAssertEqual(row.feedID, feed.id)
        XCTAssertEqual(row.articleID, "\(feed.id):one")
        XCTAssertEqual(row.url, "https://a.example/one")
        // Permanently deleted keeps no article text or media.
        XCTAssertNil(row.title)
        XCTAssertNil(row.content)
        XCTAssertNil(row.summary)
        XCTAssertNil(row.author)
        XCTAssertNil(row.mediaURL)
        XCTAssertNil(row.mediaType)
        // Hidden from the recoverable bin (the view's own predicate).
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DeletedArticle>(
            predicate: #Predicate { $0.purged == false })), 0)

        // Same identifier upstream: not re-added, the survivor stays.
        XCTAssertEqual(store.merge(entries: entries, into: feed, in: context).added, 0)
        XCTAssertEqual(feed.articles.map(\.id), ["\(feed.id):two"])
        // Guid changed upstream, same link: still the deleted article.
        XCTAssertEqual(store.merge(entries: [entry("one-renamed", link: " https://a.example/one "),
                                             entries[1]],
                                   into: feed, in: context).added, 0)
        XCTAssertEqual(feed.articles.count, 1)
    }

    @MainActor
    func testPurgeFromBinKeepsTombstoneAndRefusesRestore() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = LibraryStore()
        let feed = makeFeed("https://b.example/feed", in: context)
        let entries = [entry("one", link: "https://b.example/one")]
        store.merge(entries: entries, into: feed, in: context)
        try context.save()

        UserDefaults.standard.set("deleted", forKey: "deleteBehavior")
        store.deleteArticle(try XCTUnwrap(feed.articles.first), in: context)
        let row = try XCTUnwrap(rows(in: context).first)
        XCTAssertFalse(row.purged)
        XCTAssertEqual(row.title, "Article one")

        store.purgeDeleted(row, in: context)
        XCTAssertEqual(try rows(in: context).count, 1, "purge keeps the suppression record")
        XCTAssertTrue(row.purged)
        XCTAssertNil(row.title)
        XCTAssertNil(row.content)

        store.restoreDeleted(row, in: context)
        XCTAssertTrue(feed.articles.isEmpty, "a purged row is never restorable")
        XCTAssertEqual(store.merge(entries: entries, into: feed, in: context).added, 0)
        XCTAssertTrue(feed.articles.isEmpty)
    }

    @MainActor
    func testSoftDeleteRestoreStillWorksWithoutDuplicates() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = LibraryStore()
        let feed = makeFeed("https://c.example/feed", in: context)
        let entries = [entry("one", link: "https://c.example/one")]
        store.merge(entries: entries, into: feed, in: context)
        try context.save()

        UserDefaults.standard.set("deleted", forKey: "deleteBehavior")
        store.deleteArticle(try XCTUnwrap(feed.articles.first), in: context)
        XCTAssertTrue(feed.articles.isEmpty)
        // The bin row also suppresses refresh until it is restored.
        XCTAssertEqual(store.merge(entries: entries, into: feed, in: context).added, 0)

        store.restoreDeleted(try XCTUnwrap(rows(in: context).first), in: context)
        XCTAssertEqual(feed.articles.map(\.title), ["Article one"])
        XCTAssertEqual(try rows(in: context).count, 0)
        XCTAssertEqual(store.merge(entries: entries, into: feed, in: context).added, 0)
        XCTAssertEqual(feed.articles.count, 1)

        // Deleting the restored article again reuses one row, freshly
        // snapshotted, never a second row under the same unique id.
        store.deleteArticle(try XCTUnwrap(feed.articles.first), in: context)
        XCTAssertEqual(try rows(in: context).count, 1)
        XCTAssertEqual(try rows(in: context).first?.title, "Article one")
    }

    @MainActor
    func testTombstoneIsScopedToItsFeed() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = LibraryStore()
        let first = makeFeed("https://d.example/feed", in: context)
        let second = makeFeed("https://e.example/feed", in: context)
        // Same guid and same link in both feeds: different articles.
        let entries = [entry("shared", link: "https://shared.example/story")]
        store.merge(entries: entries, into: first, in: context)
        try context.save()
        UserDefaults.standard.set("permanent", forKey: "deleteBehavior")
        store.deleteArticle(try XCTUnwrap(first.articles.first), in: context)

        XCTAssertEqual(store.merge(entries: entries, into: second, in: context).added, 1)
        XCTAssertEqual(second.articles.count, 1)
        XCTAssertEqual(store.merge(entries: entries, into: first, in: context).added, 0)
    }

    @MainActor
    func testLinklessAndSharedLinksNeverSuppressByLink() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = LibraryStore()
        let feed = makeFeed("https://f.example/feed", in: context)
        let front = "https://f.example/"
        store.merge(entries: [entry("linkless", link: ""),
                              entry("x", link: front),
                              entry("y", link: front)],
                    into: feed, in: context)
        try context.save()
        UserDefaults.standard.set("permanent", forKey: "deleteBehavior")
        store.deleteArticle(try XCTUnwrap(feed.articles.first { $0.id.hasSuffix(":linkless") }),
                            in: context)
        store.deleteArticle(try XCTUnwrap(feed.articles.first { $0.id.hasSuffix(":x") }),
                            in: context)

        // A new linkless article is not the deleted linkless one, and a
        // front-page link shared by several articles identifies none of
        // them. The deleted identifiers themselves still stay out.
        let added = store.merge(entries: [entry("linkless", link: ""),
                                          entry("linkless-new", link: ""),
                                          entry("x", link: front),
                                          entry("x-new", link: front),
                                          entry("y", link: front)],
                                into: feed, in: context).added
        XCTAssertEqual(added, 2)
        XCTAssertEqual(Set(feed.articles.map(\.id)),
                       ["\(feed.id):linkless-new", "\(feed.id):x-new", "\(feed.id):y"])
    }

    @MainActor
    func testLegacyBareGuidTombstoneStillMatches() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = LibraryStore()
        let feed = makeFeed("https://g.example/feed", in: context)
        context.insert(DeletedArticle(
            feedID: feed.id,
            article: Article(id: "legacy-guid", title: "Old", url: "", content: "")))
        try context.save()
        XCTAssertEqual(store.merge(entries: [entry("legacy-guid", link: "https://g.example/old"),
                                             entry("fresh", link: "https://g.example/fresh")],
                                   into: feed, in: context).added, 1)
    }

    @MainActor
    func testRemovingFeedClearsItsTombstones() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = LibraryStore()
        let feed = makeFeed("https://h.example/feed", in: context)
        let entries = [entry("one", link: "https://h.example/one")]
        store.merge(entries: entries, into: feed, in: context)
        try context.save()
        UserDefaults.standard.set("permanent", forKey: "deleteBehavior")
        store.deleteArticle(try XCTUnwrap(feed.articles.first), in: context)
        XCTAssertEqual(try rows(in: context).count, 1)

        let removed = await store.removeFeed(feed, in: context)
        XCTAssertTrue(removed)
        XCTAssertEqual(try rows(in: context).count, 0, "no orphaned tombstones")
        // Re-subscribing starts clean.
        let again = makeFeed("https://h.example/feed", in: context)
        XCTAssertEqual(store.merge(entries: entries, into: again, in: context).added, 1)
    }

    /// Relaunch: the tombstone is in the on-disk store, so a brand new
    /// container over the same file still keeps the article out.
    @MainActor
    func testTombstoneSurvivesRelaunch() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tombstone-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.store")
        let feedID = "https://i.example/feed"
        let entries = [entry("one", link: "https://i.example/one"),
                       entry("two", link: "https://i.example/two")]

        try withDiskContainer(url: url) { context in
            let store = LibraryStore()
            let feed = makeFeed(feedID, in: context)
            store.merge(entries: entries, into: feed, in: context)
            try context.save()
            UserDefaults.standard.set("permanent", forKey: "deleteBehavior")
            store.deleteArticle(try XCTUnwrap(feed.articles.first { $0.id.hasSuffix(":one") }),
                                in: context)
        }
        try withDiskContainer(url: url) { context in
            let feed = try XCTUnwrap(context.fetch(FetchDescriptor<Feed>()).first)
            XCTAssertEqual(feed.articles.map(\.id), ["\(feedID):two"])
            XCTAssertEqual(try rows(in: context).first?.purged, true)
            XCTAssertEqual(LibraryStore().merge(entries: entries, into: feed,
                                                in: context).added, 0)
            XCTAssertEqual(feed.articles.count, 1)
        }
    }

    @MainActor
    private func withDiskContainer(url: URL, _ body: (ModelContext) throws -> Void) throws {
        let container = try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                                           DeletedArticle.self, FilterRule.self,
                                           configurations: ModelConfiguration(url: url))
        try body(container.mainContext)
    }

    /// Hosted sync (#9): Miniflux used to ignore tombstones entirely.
    /// Fake responses only, no account and no network.
    @MainActor
    func testMinifluxSyncRespectsTombstones() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoutedFakeProviderProtocol.self]
        let hosted = HostedSync(session: URLSession(configuration: configuration))
        let config = HostedConfig(kind: .miniflux, baseURL: "https://rss.example.com",
                                  username: "", token: "t")
        RoutedFakeProviderProtocol.responses = [
            "/v1/feeds": Data(#"[{"id":7,"title":"Hosted","site_url":null,"feed_url":"https://h.example/feed","category":null}]"#.utf8),
        ]
        func entries(_ items: [(Int, String)]) {
            let body = items.map {
                #"{"id":\#($0.0),"feed_id":7,"title":"Entry \#($0.0)","url":"\#($0.1)","content":"<p>x</p>","published_at":null,"author":null,"status":"unread","starred":false,"enclosures":null}"#
            }.joined(separator: ",")
            RoutedFakeProviderProtocol.responses["/v1/entries"] =
                Data("{\"entries\":[\(body)]}".utf8)
        }

        entries([(70, "https://h.example/one"), (72, "https://h.example/two")])
        let firstSync = try await hosted.sync(config: config, in: context)
        XCTAssertEqual(firstSync, 2)
        let feed = try XCTUnwrap(context.fetch(FetchDescriptor<Feed>()).first)
        UserDefaults.standard.set("permanent", forKey: "deleteBehavior")
        LibraryStore().deleteArticle(
            try XCTUnwrap(feed.articles.first { $0.id == "miniflux:70" }), in: context)

        // Same server identifier again: stays out.
        let sameIDSync = try await hosted.sync(config: config, in: context)
        XCTAssertEqual(sameIDSync, 0)
        XCTAssertEqual(feed.articles.map(\.id), ["miniflux:72"])
        // Upstream guid change: a new server entry under the same link.
        entries([(71, "https://h.example/one"), (72, "https://h.example/two")])
        let changedIDSync = try await hosted.sync(config: config, in: context)
        XCTAssertEqual(changedIDSync, 0)
        XCTAssertEqual(feed.articles.map(\.id), ["miniflux:72"])
    }

    /// The merged Google Reader path (#7 + #9): a permanently deleted
    /// item is neither resurrected nor written back to the provider,
    /// a live item still reconciles the server's read/favorite state,
    /// and an upstream id change under the same link stays suppressed.
    @MainActor
    func testGReaderSyncRespectsTombstonesAndReconcilesLiveItems() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeProviderProtocol.self]
        let hosted = HostedSync(session: URLSession(configuration: configuration))
        let config = HostedConfig(kind: .theOldReader, baseURL: "https://theoldreader.com",
                                  username: "", token: "tok")
        var stream = #"{"items":[{"id":"item1","title":"A","canonical":[{"href":"https://x.example/one"}],"categories":[]},{"id":"item2","title":"B","canonical":[{"href":"https://x.example/two"}],"categories":[]}]}"#
        FakeProviderProtocol.reset()
        defer { FakeProviderProtocol.reset() }
        FakeProviderProtocol.handler = { request, _ in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/subscription/list") {
                return (200, Data(#"{"subscriptions":[{"id":"feed1","title":"F","url":"https://x.example/feed","categories":[]}]}"#.utf8))
            }
            return (200, Data(stream.utf8))
        }

        let firstSync = try await hosted.sync(config: config, in: context)
        XCTAssertEqual(firstSync, 2)
        let feed = try XCTUnwrap(context.fetch(FetchDescriptor<Feed>()).first)
        let doomed = try XCTUnwrap(feed.articles.first { $0.id == "greader:theOldReader:item1" })
        // A queued hosted change dies with the article row.
        doomed.pendingHostedRead = true
        try context.save()
        UserDefaults.standard.set("permanent", forKey: "deleteBehavior")
        LibraryStore().deleteArticle(doomed, in: context)

        // Same item again, and the live item read and starred on the
        // server: the deleted one stays out with no write sent for it,
        // the live one reconciles.
        stream = #"{"items":[{"id":"item1","title":"A","canonical":[{"href":"https://x.example/one"}],"categories":[]},{"id":"item2","title":"B","canonical":[{"href":"https://x.example/two"}],"categories":["user/-/state/com.google/read","user/-/state/com.google/starred"]}]}"#
        FakeProviderProtocol.recorded = []
        let secondSync = try await hosted.sync(config: config, in: context)
        XCTAssertEqual(secondSync, 0)
        XCTAssertEqual(feed.articles.map(\.id), ["greader:theOldReader:item2"])
        XCTAssertTrue(try XCTUnwrap(feed.articles.first).isRead)
        XCTAssertTrue(try XCTUnwrap(feed.articles.first).isFavorite)
        XCTAssertFalse(FakeProviderProtocol.recorded.contains {
            $0.request.url?.path.hasSuffix("/edit-tag") == true
        })

        // Upstream id change under the same link: still suppressed.
        stream = #"{"items":[{"id":"item9","title":"A","canonical":[{"href":"https://x.example/one"}],"categories":[]},{"id":"item2","title":"B","canonical":[{"href":"https://x.example/two"}],"categories":["user/-/state/com.google/read","user/-/state/com.google/starred"]}]}"#
        let thirdSync = try await hosted.sync(config: config, in: context)
        XCTAssertEqual(thirdSync, 0)
        XCTAssertEqual(feed.articles.map(\.id), ["greader:theOldReader:item2"])
    }
}

/// Answers by URL path, so one fake session can serve a whole provider
/// sync (feed list, then entries) without the network.
final class RoutedFakeProviderProtocol: URLProtocol {
    static var responses: [String: Data] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.url.flatMap { Self.responses[$0.path] } ?? Data("{}".utf8)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                       httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Hosted subscription management (#8) against fake providers: the
/// server is written first, failures leave the library exactly as it
/// was, and sync prunes only what a complete list proves is gone.
final class HostedSubscriptionTests: XCTestCase {
    @MainActor
    private func makeStore(_ config: HostedConfig?) -> (LibraryStore, ModelContainer, ModelContext) {
        // DeletedArticle registered (b5be342 merge resolution):
        // unsubscribe and sync-prune paths delete tombstones with
        // their feed, which this container must be able to store.
        let container = try! ModelContainer(for: Feed.self, Article.self, Chapter.self,
                                            DeletedArticle.self, FilterRule.self,
                                            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeProviderProtocol.self]
        FakeProviderProtocol.reset()
        let store = LibraryStore(session: URLSession(configuration: configuration),
                                 hostedConfig: { config })
        return (store, container, container.mainContext)
    }

    private var miniflux: HostedConfig {
        HostedConfig(kind: .miniflux, baseURL: "https://rss.example.com", username: "", token: "tok")
    }
    private var oldReader: HostedConfig {
        HostedConfig(kind: .theOldReader, baseURL: "", username: "", token: "tok")
    }

    func testSubscriptionFormAndFeedIDs() {
        let form = HostedSync.subscriptionEditForm(streamID: "feed/https://a.example/x", action: "edit",
                                                   title: "New", addCategory: "Tech", removeCategory: "Old")
        XCTAssertEqual(form, ["s": "feed/https://a.example/x", "ac": "edit", "t": "New",
                              "a": "user/-/label/Tech", "r": "user/-/label/Old"])
        // Uncategorized is no label at all, and a category is never the title.
        XCTAssertEqual(HostedSync.subscriptionEditForm(streamID: "feed/x", action: "subscribe",
                                                        addCategory: "Uncategorized"),
                       ["s": "feed/x", "ac": "subscribe"])
        XCTAssertEqual(HostedSync.minifluxID(feedID: "miniflux:42"), 42)
        XCTAssertNil(HostedSync.minifluxID(feedID: "greader:bazqux:feed/x"))
        XCTAssertEqual(HostedSync.gReaderStreamID(feedID: "greader:bazqux:feed/https://a.example/x", kind: .bazqux),
                       "feed/https://a.example/x")
        XCTAssertNil(HostedSync.gReaderStreamID(feedID: "greader:bazqux:feed/x", kind: .theOldReader))
    }

    @MainActor
    func testMinifluxAddSubscribesOnServerAndMirrors() async throws {
        let (store, container, context) = makeStore(miniflux)
        defer { _ = container; FakeProviderProtocol.responder = nil }
        FakeProviderProtocol.responder = { request in
            let path = request.url?.path ?? ""
            switch (request.httpMethod ?? "", path) {
            case ("GET", "/v1/categories"): return (200, Data(#"[{"id":3,"title":"Tech"}]"#.utf8))
            case ("POST", "/v1/feeds"): return (201, Data(#"{"feed_id":7}"#.utf8))
            case ("GET", "/v1/feeds/7"):
                return (200, Data(#"{"id":7,"title":"Server Title","feed_url":"https://a.example/feed","category":{"id":3,"title":"Tech"}}"#.utf8))
            case ("GET", "/v1/feeds/7/entries"):
                return (200, Data(#"{"entries":[{"id":70,"feed_id":7,"title":"One","url":"https://a.example/1","status":"unread","starred":false}]}"#.utf8))
            default: return (500, Data())
            }
        }
        let feed = try await store.addFeed(urlString: "https://a.example/feed", category: "Tech", in: context)
        XCTAssertEqual(feed.id, "miniflux:7")
        XCTAssertEqual(feed.title, "Server Title")
        XCTAssertEqual(feed.category, "Tech")
        XCTAssertEqual(feed.articles.map(\.id), ["miniflux:70"])
        let post = FakeProviderProtocol.requests.first { $0.method == "POST" }
        XCTAssertEqual(post?.url, "https://rss.example.com/v1/feeds")
        let body = try JSONSerialization.jsonObject(with: post?.body ?? Data()) as? [String: Any]
        XCTAssertEqual(body?["feed_url"] as? String, "https://a.example/feed")
        XCTAssertEqual(body?["category_id"] as? Int, 3)
    }

    @MainActor
    func testFailedHostedAddAddsNothing() async throws {
        let (store, container, context) = makeStore(miniflux)
        defer { _ = container; FakeProviderProtocol.responder = nil }
        FakeProviderProtocol.responder = { request in
            request.url?.path == "/v1/categories" ? (200, Data(#"[{"id":1,"title":"All"}]"#.utf8)) : (500, Data())
        }
        do {
            _ = try await store.addFeed(urlString: "https://a.example/feed", category: "All", in: context)
            XCTFail("a refused subscription must throw")
        } catch let error as HostedSubscriptionError {
            XCTAssertTrue((error.errorDescription ?? "").contains("Nothing was changed"))
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Feed>()), 0)
    }

    @MainActor
    func testGReaderAddIsVerifiedAgainstSubscriptionList() async throws {
        let (store, container, context) = makeStore(oldReader)
        defer { _ = container; FakeProviderProtocol.responder = nil }
        FakeProviderProtocol.responder = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/subscription/edit") { return (200, Data("OK".utf8)) }
            if path.hasSuffix("/subscription/list") {
                return (200, Data(#"{"subscriptions":[{"id":"feed/https://a.example/feed","title":"A","url":"https://a.example/feed","categories":[{"label":"Tech"}]}]}"#.utf8))
            }
            return (200, Data(#"{"items":[]}"#.utf8))
        }
        let feed = try await store.addFeed(urlString: "https://a.example/feed", category: "Tech", in: context)
        XCTAssertEqual(feed.id, "greader:theOldReader:feed/https://a.example/feed")
        XCTAssertEqual(feed.category, "Tech")
        let edit = FakeProviderProtocol.requests.first { $0.method == "POST" }
        XCTAssertEqual(edit?.url, "https://theoldreader.com/reader/api/0/subscription/edit")
        let sent = String(data: edit?.body ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(sent.contains("ac=subscribe"), sent)
        XCTAssertTrue(sent.contains("a=user%2F-%2Flabel%2FTech"), sent)
        XCTAssertFalse(sent.contains("t=Tech"), sent)

        // A bare OK the list does not back up adds nothing.
        FakeProviderProtocol.responder = { request in
            (request.url?.path ?? "").hasSuffix("/subscription/edit")
                ? (200, Data("OK".utf8)) : (200, Data(#"{"subscriptions":[]}"#.utf8))
        }
        do {
            _ = try await store.addFeed(urlString: "https://b.example/feed", in: context)
            XCTFail("an unproven subscription must throw")
        } catch is HostedSubscriptionError {}
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Feed>()), 1)
    }

    @MainActor
    func testUnsubscribeIsRemoteFirst() async throws {
        let (store, container, context) = makeStore(miniflux)
        defer { _ = container; FakeProviderProtocol.responder = nil }
        let feed = Feed(id: "miniflux:7", url: "https://a.example/feed", title: "A")
        context.insert(feed)
        let article = Article(id: "miniflux:70", title: "One", url: "https://a.example/1", content: "", feed: feed)
        feed.articles.append(article)
        context.insert(article)
        // A tombstone scoped to this feed: kept while the remote
        // unsubscribe is refused, removed with the feed on success
        // (b5be342 merge resolution).
        let deleted = Article(id: "miniflux:71", title: "Gone", url: "https://a.example/2", content: "", feed: feed)
        context.insert(DeletedArticle(feedID: feed.id, article: deleted))
        try context.save()

        FakeProviderProtocol.responder = { _ in (500, Data()) }
        let refused = await store.removeFeed(feed, in: context)
        XCTAssertFalse(refused)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Feed>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Article>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DeletedArticle>()), 1,
                       "a refused unsubscribe keeps the feed's tombstones")

        FakeProviderProtocol.responder = { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.path, "/v1/feeds/7")
            return (204, Data())
        }
        let removed = await store.removeFeed(feed, in: context)
        XCTAssertTrue(removed)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Feed>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DeletedArticle>()), 0,
                       "a confirmed unsubscribe removes tombstones with the feed")
    }

    @MainActor
    func testWrongAccountFeedIsNeverTouched() async throws {
        let (store, container, context) = makeStore(oldReader)
        defer { _ = container; FakeProviderProtocol.responder = nil }
        let feed = Feed(id: "miniflux:7", url: "https://a.example/feed", title: "A")
        context.insert(feed)
        try context.save()
        FakeProviderProtocol.responder = { _ in (200, Data()) }
        let removed = await store.removeFeed(feed, in: context)
        XCTAssertFalse(removed)
        do {
            try await store.updateFeed(feed, title: "B", category: "Tech", in: context)
            XCTFail("another account's feed must be refused")
        } catch is HostedSubscriptionError {}
        XCTAssertEqual(feed.title, "A")
        XCTAssertTrue(FakeProviderProtocol.requests.isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Feed>()), 1)
    }

    @MainActor
    func testGReaderEditPushesTitleAndLabelsAndFailureKeepsLocal() async throws {
        let (store, container, context) = makeStore(oldReader)
        defer { _ = container; FakeProviderProtocol.responder = nil }
        let feed = Feed(id: "greader:theOldReader:feed/https://a.example/feed",
                        url: "https://a.example/feed", title: "A", category: "Old")
        context.insert(feed)
        try context.save()

        FakeProviderProtocol.responder = { _ in (500, Data()) }
        do {
            try await store.updateFeed(feed, title: "B", category: "Tech", in: context)
            XCTFail("a refused edit must throw")
        } catch is HostedSubscriptionError {}
        XCTAssertEqual(feed.title, "A")
        XCTAssertEqual(feed.category, "Old")

        FakeProviderProtocol.requests = []
        FakeProviderProtocol.responder = { _ in (200, Data("OK".utf8)) }
        try await store.updateFeed(feed, title: "B", category: "Tech", in: context)
        XCTAssertEqual(feed.title, "B")
        XCTAssertEqual(feed.category, "Tech")
        XCTAssertFalse(feed.titleIsCustom)
        let sent = String(data: FakeProviderProtocol.requests.first?.body ?? Data(), encoding: .utf8) ?? ""
        for part in ["ac=edit", "t=B", "a=user%2F-%2Flabel%2FTech", "r=user%2F-%2Flabel%2FOld"] {
            XCTAssertTrue(sent.contains(part), sent)
        }
    }

    @MainActor
    func testSyncPrunesOnlyProvenServerRemovals() async throws {
        let (store, container, context) = makeStore(miniflux)
        defer { _ = container; FakeProviderProtocol.responder = nil }
        _ = store
        let kept = Feed(id: "miniflux:7", url: "https://a.example/feed", title: "Stale", category: "Old")
        let gone = Feed(id: "miniflux:99", url: "https://gone.example/feed", title: "Gone")
        let favorite = Feed(id: "miniflux:98", url: "https://fav.example/feed", title: "Fav")
        let local = Feed(id: "https://local.example/feed", url: "https://local.example/feed", title: "Local")
        let other = Feed(id: "greader:bazqux:feed/x", url: "", title: "Other")
        for feed in [kept, gone, favorite, local, other] { context.insert(feed) }
        let starred = Article(id: "miniflux:980", title: "Starred", url: "https://fav.example/1", content: "",
                              isFavorite: true, feed: favorite)
        favorite.articles.append(starred)
        context.insert(starred)
        try context.save()
        // Tombstones for the pruned feed and a kept feed: the
        // pruned feed's go with it, the kept feed's stay
        // (b5be342 merge resolution; needs DeletedArticle in
        // the subscription test container).
        let goneDeleted = Article(id: "miniflux:990", title: "Gone Del", url: "https://gone.example/1", content: "", feed: gone)
        context.insert(DeletedArticle(feedID: gone.id, article: goneDeleted))
        let keptDeleted = Article(id: "miniflux:70", title: "Kept Del", url: "https://a.example/1", content: "", feed: kept)
        context.insert(DeletedArticle(feedID: kept.id, article: keptDeleted))
        try context.save()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeProviderProtocol.self]
        let sync = HostedSync(session: URLSession(configuration: configuration))
        sync.quiet = true
        FakeProviderProtocol.responder = { request in
            (request.url?.path ?? "") == "/v1/feeds"
                ? (200, Data(#"[{"id":7,"title":"Server","feed_url":"https://a.example/feed","category":{"id":3,"title":"Tech"}}]"#.utf8))
                : (200, Data(#"{"entries":[]}"#.utf8))
        }
        _ = try await sync.sync(config: miniflux, in: context)
        let ids = Set(try context.fetch(FetchDescriptor<Feed>()).map(\.id))
        XCTAssertEqual(ids, ["miniflux:7", "miniflux:98", "https://local.example/feed", "greader:bazqux:feed/x"])
        XCTAssertEqual(kept.title, "Server")
        XCTAssertEqual(kept.category, "Tech")
        let tombstoneFeedIDs = Set(try context.fetch(FetchDescriptor<DeletedArticle>()).map(\.feedID))
        XCTAssertEqual(tombstoneFeedIDs, ["miniflux:7"],
                       "server-pruned feeds drop their tombstones; kept feeds keep theirs")

        // An empty list is not evidence the whole library went away.
        FakeProviderProtocol.responder = { request in
            (request.url?.path ?? "") == "/v1/feeds" ? (200, Data("[]".utf8)) : (200, Data(#"{"entries":[]}"#.utf8))
        }
        _ = try await sync.sync(config: miniflux, in: context)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Feed>()), 4)
    }
}

/// Mutable Miniflux server stand-in for category tests: categories
/// and feeds change as the client writes, so request order and
/// rollback writes are observable in the recorded requests.
private struct HostedCategoryMFCategory { var id: Int; var title: String }
private struct HostedCategoryMFFeed { var id: Int; var title: String; var url: String; var categoryID: Int }
private final class HostedCategoryMFState {
    var categories: [HostedCategoryMFCategory] = []
    var feeds: [HostedCategoryMFFeed] = []
    var failCategoryPUT: Set<Int> = []
    var failFeedPUT: Set<Int> = []
}

/// Mutable Google Reader server stand-in for category tests.
private struct HostedCategoryGRSub { var id: String; var title: String; var url: String; var labels: [String] }
private final class HostedCategoryGRState {
    var subs: [HostedCategoryGRSub] = []
    var ignoreRenames = false
    var ignoreDisables = false
}

/// Hosted category rename and delete against fake providers: the
/// provider is written and verified first, failures roll the
/// provider back and leave the local library unchanged, and a
/// Miniflux category is never deleted while a feed sits in it.
final class HostedCategoryTests: XCTestCase {
    @MainActor
    private func makeStore(_ config: HostedConfig?) -> (LibraryStore, ModelContainer, ModelContext) {
        let container = try! ModelContainer(for: Feed.self, Article.self, Chapter.self,
                                            DeletedArticle.self, FilterRule.self,
                                            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeProviderProtocol.self]
        FakeProviderProtocol.reset()
        let store = LibraryStore(session: URLSession(configuration: configuration),
                                 hostedConfig: { config })
        return (store, container, container.mainContext)
    }

    private var miniflux: HostedConfig {
        HostedConfig(kind: .miniflux, baseURL: "https://rss.example.com", username: "", token: "tok")
    }
    private var oldReader: HostedConfig {
        HostedConfig(kind: .theOldReader, baseURL: "", username: "", token: "tok")
    }
    private var bazQux: HostedConfig {
        HostedConfig(kind: .bazqux, baseURL: "", username: "", token: "tok")
    }
    private var inoreader: HostedConfig {
        HostedConfig(kind: .inoreader, baseURL: "", username: "", token: "tok")
    }

    @MainActor
    private func seedFeed(id: String, category: String, in context: ModelContext) -> Feed {
        let feed = Feed(id: id, url: id, title: "Feed \(id)", category: category)
        context.insert(feed)
        return feed
    }

    @MainActor
    private func seedArticle(id: String, feed: Feed, moved: String? = nil,
                             labels: [String] = [], in context: ModelContext) -> Article {
        let article = Article(id: id, title: "Article \(id)", url: "https://a.example/\(id)",
                              content: "", feed: feed)
        article.movedCategory = moved
        article.labels = labels
        feed.articles.append(article)
        context.insert(article)
        return article
    }

    private static func jsonData(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private static func jsonObject(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func recorded(method: String, pathPrefix: String) -> [(request: URLRequest, body: Data)] {
        FakeProviderProtocol.recorded.filter {
            $0.request.httpMethod == method && ($0.request.url?.path ?? "").hasPrefix(pathPrefix)
        }
    }

    private func recordedBodyStrings(method: String, pathPrefix: String) -> [String] {
        recorded(method: method, pathPrefix: pathPrefix)
            .map { String(data: $0.body, encoding: .utf8) ?? "" }
    }

    // MARK: Miniflux fake

    private static func mfFeedObject(_ state: HostedCategoryMFState,
                                     _ feed: HostedCategoryMFFeed) -> [String: Any] {
        let category = state.categories.first(where: { $0.id == feed.categoryID })
        return ["id": feed.id, "title": feed.title, "feed_url": feed.url,
                "category": ["id": feed.categoryID,
                             "title": category?.title ?? Category.uncategorized]]
    }

    private static func mfResponse(state: HostedCategoryMFState, request: URLRequest,
                                   body: Data) -> (Int, Data) {
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? ""
        let parts = path.split(separator: "/").map(String.init)
        let object = jsonObject(body)
        if method == "GET", path == "/v1/categories" {
            return (200, jsonData(state.categories.map { ["id": $0.id, "title": $0.title] }))
        }
        if method == "POST", path == "/v1/categories" {
            let id = (state.categories.map(\.id).max() ?? 0) + 1
            let title = object["title"] as? String ?? ""
            state.categories.append(HostedCategoryMFCategory(id: id, title: title))
            return (201, jsonData(["id": id, "title": title]))
        }
        if method == "GET", path == "/v1/feeds" {
            return (200, jsonData(state.feeds.map { mfFeedObject(state, $0) }))
        }
        if parts.count == 3, parts[0] == "v1", parts[1] == "categories", let id = Int(parts[2]) {
            if method == "PUT" {
                if state.failCategoryPUT.contains(id) { return (500, Data()) }
                guard let index = state.categories.firstIndex(where: { $0.id == id }) else { return (404, Data()) }
                let title = object["title"] as? String ?? ""
                state.categories[index].title = title
                return (200, jsonData(["id": id, "title": title]))
            }
            if method == "DELETE" {
                state.categories.removeAll { $0.id == id }
                return (204, Data())
            }
        }
        if parts.count == 3, parts[0] == "v1", parts[1] == "feeds", let id = Int(parts[2]),
           method == "PUT" {
            if state.failFeedPUT.contains(id) { return (500, Data()) }
            guard let index = state.feeds.firstIndex(where: { $0.id == id }),
                  let categoryID = object["category_id"] as? Int else { return (404, Data()) }
            state.feeds[index].categoryID = categoryID
            return (200, jsonData(mfFeedObject(state, state.feeds[index])))
        }
        return (404, Data())
    }

    private func installMinifluxFake(_ state: HostedCategoryMFState) {
        FakeProviderProtocol.handler = { [state] request, body in
            HostedCategoryTests.mfResponse(state: state, request: request, body: body)
        }
    }

    // MARK: Google Reader fake

    private static func formPairs(_ body: Data) -> [String: String] {
        let text = String(data: body, encoding: .utf8) ?? ""
        var pairs: [String: String] = [:]
        for part in text.split(separator: "&") {
            let fields = part.split(separator: "=", maxSplits: 1)
            guard fields.count == 2 else { continue }
            let key = String(fields[0]).removingPercentEncoding ?? String(fields[0])
            pairs[key] = String(fields[1]).removingPercentEncoding ?? String(fields[1])
        }
        return pairs
    }

    private static func grResponse(state: HostedCategoryGRState, request: URLRequest,
                                   body: Data) -> (Int, Data) {
        let path = request.url?.path ?? ""
        if path.hasSuffix("/subscription/list") {
            let subs = state.subs.map { sub -> [String: Any] in
                ["id": sub.id, "title": sub.title, "url": sub.url,
                 "categories": sub.labels.map { ["label": $0] }]
            }
            return (200, jsonData(["subscriptions": subs]))
        }
        let form = formPairs(body)
        if path.hasSuffix("/rename-tag") {
            if state.ignoreRenames { return (200, Data("OK".utf8)) }
            guard let source = form["s"], let dest = form["dest"] else { return (400, Data()) }
            let prefix = "user/-/label/"
            let oldLabel = source.hasPrefix(prefix) ? String(source.dropFirst(prefix.count)) : source
            let newLabel = dest.hasPrefix(prefix) ? String(dest.dropFirst(prefix.count)) : dest
            for index in state.subs.indices where state.subs[index].labels.contains(oldLabel) {
                state.subs[index].labels = state.subs[index].labels.map { $0 == oldLabel ? newLabel : $0 }
            }
            return (200, Data("OK".utf8))
        }
        if path.hasSuffix("/disable-tag") {
            if state.ignoreDisables { return (200, Data("OK".utf8)) }
            guard let source = form["s"] else { return (400, Data()) }
            let prefix = "user/-/label/"
            let label = source.hasPrefix(prefix) ? String(source.dropFirst(prefix.count)) : source
            for index in state.subs.indices {
                state.subs[index].labels.removeAll { $0 == label }
            }
            return (200, Data("OK".utf8))
        }
        if path.hasSuffix("/subscription/edit") {
            if let streamID = form["s"], let added = form["a"] {
                let prefix = "user/-/label/"
                let label = added.hasPrefix(prefix) ? String(added.dropFirst(prefix.count)) : added
                for index in state.subs.indices where state.subs[index].id == streamID
                    && !state.subs[index].labels.contains(label) {
                    state.subs[index].labels.append(label)
                }
            }
            return (200, Data("OK".utf8))
        }
        return (404, Data())
    }

    private func installGReaderFake(_ state: HostedCategoryGRState) {
        FakeProviderProtocol.handler = { [state] request, body in
            HostedCategoryTests.grResponse(state: state, request: request, body: body)
        }
    }

    @MainActor
    func testMinifluxRenameBranchRewritesServerAndLocal() async throws {
        let (store, container, context) = makeStore(miniflux)
        defer { _ = container; FakeProviderProtocol.reset() }
        let state = HostedCategoryMFState()
        state.categories = [
            HostedCategoryMFCategory(id: 1, title: "Tech"),
            HostedCategoryMFCategory(id: 2, title: "Tech / News"),
            HostedCategoryMFCategory(id: 3, title: "Tech / Empty"),
            HostedCategoryMFCategory(id: 9, title: "Uncategorized"),
        ]
        state.feeds = [
            HostedCategoryMFFeed(id: 10, title: "A", url: "https://a.example/feed", categoryID: 1),
            HostedCategoryMFFeed(id: 11, title: "B", url: "https://b.example/feed", categoryID: 2),
        ]
        installMinifluxFake(state)
        let top = seedFeed(id: "miniflux:10", category: "Tech", in: context)
        let nested = seedFeed(id: "miniflux:11", category: "Tech / News", in: context)
        let local = seedFeed(id: "https://local.example/feed", category: "Tech / News", in: context)
        let article = seedArticle(id: "miniflux:110", feed: nested, moved: "Tech",
                                  labels: ["Tech / News", "Other"], in: context)
        try context.save()

        try await store.renameCategory(from: "Tech", to: "Gadgets", in: context)

        XCTAssertEqual(top.category, "Gadgets")
        XCTAssertEqual(nested.category, "Gadgets / News")
        XCTAssertEqual(local.category, "Gadgets / News")
        XCTAssertEqual(article.movedCategory, "Gadgets")
        XCTAssertEqual(article.labels, ["Gadgets / News", "Other"])
        let puts = recorded(method: "PUT", pathPrefix: "/v1/categories/")
        XCTAssertEqual(puts.count, 3, "every server category in the branch, empty ones included")
        let titles = puts.map { Self.jsonObject($0.body)["title"] as? String }
        XCTAssertEqual(Set(titles.compactMap { $0 }),
                       ["Gadgets", "Gadgets / News", "Gadgets / Empty"])
        XCTAssertEqual(state.categories.map(\.title).sorted(),
                       ["Gadgets", "Gadgets / Empty", "Gadgets / News", "Uncategorized"])
    }

    @MainActor
    func testMinifluxRenameFailureOnSecondCategoryRollsBack() async throws {
        let (store, container, context) = makeStore(miniflux)
        defer { _ = container; FakeProviderProtocol.reset() }
        let state = HostedCategoryMFState()
        state.categories = [
            HostedCategoryMFCategory(id: 1, title: "Tech"),
            HostedCategoryMFCategory(id: 2, title: "Tech / News"),
            HostedCategoryMFCategory(id: 9, title: "Uncategorized"),
        ]
        state.feeds = [
            HostedCategoryMFFeed(id: 10, title: "A", url: "https://a.example/feed", categoryID: 1),
            HostedCategoryMFFeed(id: 11, title: "B", url: "https://b.example/feed", categoryID: 2),
        ]
        // Sorted by title, the second PUT is Tech / News (id 2).
        state.failCategoryPUT = [2]
        installMinifluxFake(state)
        let top = seedFeed(id: "miniflux:10", category: "Tech", in: context)
        let nested = seedFeed(id: "miniflux:11", category: "Tech / News", in: context)
        let article = seedArticle(id: "miniflux:110", feed: nested, moved: "Tech / News",
                                  labels: ["Tech"], in: context)
        try context.save()

        do {
            try await store.renameCategory(from: "Tech", to: "Gadgets", in: context)
            XCTFail("a refused rename must throw")
        } catch let error as HostedCategoryError {
            XCTAssertTrue((error.errorDescription ?? "").contains("nothing was changed on this device"),
                          error.errorDescription ?? "")
        }
        XCTAssertEqual(top.category, "Tech")
        XCTAssertEqual(nested.category, "Tech / News")
        XCTAssertEqual(article.movedCategory, "Tech / News")
        XCTAssertEqual(article.labels, ["Tech"])
        let puts = recorded(method: "PUT", pathPrefix: "/v1/categories/")
        XCTAssertEqual(puts.count, 3, "first rename, failed second, rollback of the first")
        XCTAssertEqual(puts.last?.request.url?.path, "/v1/categories/1")
        XCTAssertEqual(Self.jsonObject(puts.last?.body ?? Data())["title"] as? String, "Tech")
        XCTAssertEqual(state.categories.map(\.title).sorted(),
                       ["Tech", "Tech / News", "Uncategorized"])
    }

    @MainActor
    func testMinifluxDeleteMovesEveryFeedBeforeDeletingCategories() async throws {
        let (store, container, context) = makeStore(miniflux)
        defer { _ = container; FakeProviderProtocol.reset() }
        let state = HostedCategoryMFState()
        state.categories = [
            HostedCategoryMFCategory(id: 1, title: "Tech"),
            HostedCategoryMFCategory(id: 2, title: "Tech / News"),
            HostedCategoryMFCategory(id: 9, title: "Uncategorized"),
        ]
        state.feeds = [
            HostedCategoryMFFeed(id: 10, title: "A", url: "https://a.example/feed", categoryID: 1),
            HostedCategoryMFFeed(id: 11, title: "B", url: "https://b.example/feed", categoryID: 2),
            // On the server only: never mirrored on this device.
            HostedCategoryMFFeed(id: 12, title: "C", url: "https://c.example/feed", categoryID: 2),
            HostedCategoryMFFeed(id: 13, title: "D", url: "https://d.example/feed", categoryID: 9),
        ]
        installMinifluxFake(state)
        let top = seedFeed(id: "miniflux:10", category: "Tech", in: context)
        let nested = seedFeed(id: "miniflux:11", category: "Tech / News", in: context)
        let local = seedFeed(id: "https://local.example/feed", category: "Tech / News", in: context)
        let article = seedArticle(id: "miniflux:110", feed: nested, moved: "Tech / News",
                                  labels: ["Tech", "Other"], in: context)
        try context.save()

        try await store.deleteCategory("Tech", in: context)

        XCTAssertEqual(top.category, Category.uncategorized)
        XCTAssertEqual(nested.category, Category.uncategorized)
        XCTAssertEqual(local.category, Category.uncategorized)
        XCTAssertNil(article.movedCategory)
        XCTAssertEqual(article.labels, ["Other"])
        XCTAssertEqual(state.feeds.count, 4, "no feed was deleted on the server")
        XCTAssertTrue(state.feeds.allSatisfy { $0.categoryID == 9 })
        XCTAssertEqual(state.categories.map(\.title), ["Uncategorized"])
        // Request order: every feed move, then a verification feed
        // list, then category DELETEs. No DELETE before the moves.
        let requests = FakeProviderProtocol.recorded
        let moveIndexes = requests.indices.filter {
            requests[$0].request.httpMethod == "PUT"
                && (requests[$0].request.url?.path ?? "").hasPrefix("/v1/feeds/")
        }
        let deleteIndexes = requests.indices.filter {
            requests[$0].request.httpMethod == "DELETE"
        }
        XCTAssertEqual(moveIndexes.count, 3, "all server feeds in the branch, mirrored or not")
        XCTAssertEqual(deleteIndexes.count, 2)
        if let lastMove = moveIndexes.last, let firstDelete = deleteIndexes.first {
            XCTAssertLessThan(lastMove, firstDelete)
            let verification = requests[(lastMove + 1)..<firstDelete].contains {
                $0.request.httpMethod == "GET" && $0.request.url?.path == "/v1/feeds"
            }
            XCTAssertTrue(verification, "feeds were re-read after the moves and before any DELETE")
        }
        let moveBodies = recordedBodyStrings(method: "PUT", pathPrefix: "/v1/feeds/")
        XCTAssertTrue(moveBodies.allSatisfy { Self.jsonObject(Data($0.utf8))["category_id"] as? Int == 9 })
    }

    @MainActor
    func testMinifluxDeleteMoveFailureDeletesNothingAndRollsBack() async throws {
        let (store, container, context) = makeStore(miniflux)
        defer { _ = container; FakeProviderProtocol.reset() }
        let state = HostedCategoryMFState()
        state.categories = [
            HostedCategoryMFCategory(id: 1, title: "Tech"),
            HostedCategoryMFCategory(id: 2, title: "Tech / News"),
            HostedCategoryMFCategory(id: 9, title: "Uncategorized"),
        ]
        state.feeds = [
            HostedCategoryMFFeed(id: 10, title: "A", url: "https://a.example/feed", categoryID: 1),
            HostedCategoryMFFeed(id: 11, title: "B", url: "https://b.example/feed", categoryID: 2),
        ]
        state.failFeedPUT = [11]
        installMinifluxFake(state)
        let top = seedFeed(id: "miniflux:10", category: "Tech", in: context)
        let nested = seedFeed(id: "miniflux:11", category: "Tech / News", in: context)
        let article = seedArticle(id: "miniflux:110", feed: nested, moved: "Tech",
                                  labels: ["Tech / News"], in: context)
        try context.save()

        do {
            try await store.deleteCategory("Tech", in: context)
            XCTFail("a refused delete must throw")
        } catch let error as HostedCategoryError {
            XCTAssertTrue((error.errorDescription ?? "").contains("nothing was changed on this device"),
                          error.errorDescription ?? "")
        }
        XCTAssertEqual(top.category, "Tech")
        XCTAssertEqual(nested.category, "Tech / News")
        XCTAssertEqual(article.movedCategory, "Tech")
        XCTAssertEqual(article.labels, ["Tech / News"])
        XCTAssertTrue(recorded(method: "DELETE", pathPrefix: "/v1/categories/").isEmpty,
                      "no category DELETE after a failed move")
        let feedPuts = recorded(method: "PUT", pathPrefix: "/v1/feeds/")
        XCTAssertEqual(feedPuts.count, 3, "first move, failed move, rollback of the first")
        XCTAssertEqual(feedPuts.last?.request.url?.path, "/v1/feeds/10")
        XCTAssertEqual(Self.jsonObject(feedPuts.last?.body ?? Data())["category_id"] as? Int, 1)
        XCTAssertEqual(state.feeds.map(\.categoryID), [1, 2])
        XCTAssertEqual(state.categories.count, 3)
    }

    @MainActor
    func testOldReaderRenameTagUsesFullLabelsAndVerifies() async throws {
        let (store, container, context) = makeStore(oldReader)
        defer { _ = container; FakeProviderProtocol.reset() }
        let state = HostedCategoryGRState()
        state.subs = [
            HostedCategoryGRSub(id: "feed/https://a.example/feed", title: "A",
                                url: "https://a.example/feed", labels: ["Tech"]),
            HostedCategoryGRSub(id: "feed/https://b.example/feed", title: "B",
                                url: "https://b.example/feed", labels: ["Tech / News"]),
        ]
        installGReaderFake(state)
        let top = seedFeed(id: "greader:theOldReader:feed/https://a.example/feed",
                           category: "Tech", in: context)
        let nested = seedFeed(id: "greader:theOldReader:feed/https://b.example/feed",
                              category: "Tech / News", in: context)
        let article = seedArticle(id: "greader:theOldReader:item1", feed: top, moved: "Tech",
                                  labels: ["Tech / News"], in: context)
        try context.save()

        try await store.renameCategory(from: "Tech", to: "Gadgets", in: context)

        XCTAssertEqual(top.category, "Gadgets")
        XCTAssertEqual(nested.category, "Gadgets / News")
        XCTAssertEqual(article.movedCategory, "Gadgets")
        XCTAssertEqual(article.labels, ["Gadgets / News"])
        XCTAssertEqual(state.subs.map(\.labels), [["Gadgets"], ["Gadgets / News"]])
        let renames = recordedBodyStrings(method: "POST", pathPrefix: "/reader/api/0/rename-tag")
        XCTAssertEqual(renames.count, 2)
        XCTAssertTrue(renames[0].contains("s=user%2F-%2Flabel%2FTech"), renames[0])
        XCTAssertTrue(renames[0].contains("dest=user%2F-%2Flabel%2FGadgets"), renames[0])
        XCTAssertTrue(renames[1].contains("s=user%2F-%2Flabel%2FTech%20%2F%20News"), renames[1])
        XCTAssertTrue(renames[1].contains("dest=user%2F-%2Flabel%2FGadgets%20%2F%20News"), renames[1])
        // The subscription list was read before and after the writes.
        XCTAssertEqual(recorded(method: "GET", pathPrefix: "/reader/api/0/subscription/list").count, 2)
    }

    @MainActor
    func testBazQuxDisableTagKeepsFeedWithoutLabel() async throws {
        let (store, container, context) = makeStore(bazQux)
        defer { _ = container; FakeProviderProtocol.reset() }
        let state = HostedCategoryGRState()
        state.subs = [
            HostedCategoryGRSub(id: "feed/https://a.example/feed", title: "A",
                                url: "https://a.example/feed", labels: ["Tech"]),
        ]
        installGReaderFake(state)
        let feed = seedFeed(id: "greader:bazqux:feed/https://a.example/feed",
                            category: "Tech", in: context)
        let article = seedArticle(id: "greader:bazqux:item1", feed: feed, moved: "Tech",
                                  labels: ["Tech", "Other"], in: context)
        try context.save()

        try await store.deleteCategory("Tech", in: context)

        XCTAssertEqual(feed.category, Category.uncategorized)
        XCTAssertNil(article.movedCategory)
        XCTAssertEqual(article.labels, ["Other"])
        XCTAssertEqual(state.subs.count, 1, "the feed itself stays subscribed")
        XCTAssertEqual(state.subs.first?.labels, [])
        let disables = recordedBodyStrings(method: "POST", pathPrefix: "/reader/api/0/disable-tag")
        XCTAssertEqual(disables, ["s=user%2F-%2Flabel%2FTech"])
        XCTAssertTrue(recorded(method: "GET", pathPrefix: "/reader/api/0/subscription/list").count >= 2)
    }

    @MainActor
    func testInoreaderRenameUsesBareDestAndRefusesNestedDestination() async throws {
        let (store, container, context) = makeStore(inoreader)
        defer { _ = container; FakeProviderProtocol.reset() }
        let state = HostedCategoryGRState()
        state.subs = [
            HostedCategoryGRSub(id: "feed/https://a.example/feed", title: "A",
                                url: "https://a.example/feed", labels: ["Tech"]),
        ]
        installGReaderFake(state)
        let feed = seedFeed(id: "greader:inoreader:feed/https://a.example/feed",
                            category: "Tech", in: context)
        try context.save()

        // A nested destination is refused before any network use.
        do {
            try await store.renameCategory(from: "Tech", to: "New / Sub", in: context)
            XCTFail("a nested Inoreader destination must be refused")
        } catch is HostedCategoryError {}
        XCTAssertTrue(FakeProviderProtocol.recorded.isEmpty)
        XCTAssertEqual(feed.category, "Tech")

        try await store.renameCategory(from: "Tech", to: "Gadgets", in: context)
        XCTAssertEqual(feed.category, "Gadgets")
        XCTAssertEqual(state.subs.first?.labels, ["Gadgets"])
        let renames = recordedBodyStrings(method: "POST", pathPrefix: "/reader/api/0/rename-tag")
        XCTAssertEqual(renames.count, 1)
        XCTAssertTrue(renames[0].contains("s=user%2F-%2Flabel%2FTech"), renames[0])
        XCTAssertTrue(renames[0].contains("dest=Gadgets"), renames[0])
        XCTAssertFalse(renames[0].contains("dest=user"), renames[0])
    }

    @MainActor
    func testGReaderVerificationFailureRollsBackAndKeepsLocal() async throws {
        let (store, container, context) = makeStore(oldReader)
        defer { _ = container; FakeProviderProtocol.reset() }
        let state = HostedCategoryGRState()
        // The provider answers OK to rename-tag but never applies it.
        state.ignoreRenames = true
        state.subs = [
            HostedCategoryGRSub(id: "feed/https://a.example/feed", title: "A",
                                url: "https://a.example/feed", labels: ["Tech"]),
        ]
        installGReaderFake(state)
        let feed = seedFeed(id: "greader:theOldReader:feed/https://a.example/feed",
                            category: "Tech", in: context)
        let article = seedArticle(id: "greader:theOldReader:item1", feed: feed, moved: "Tech",
                                  labels: ["Tech"], in: context)
        try context.save()

        do {
            try await store.renameCategory(from: "Tech", to: "Gadgets", in: context)
            XCTFail("an unverified rename must throw")
        } catch let error as HostedCategoryError {
            XCTAssertTrue((error.errorDescription ?? "").contains("nothing was changed on this device"),
                          error.errorDescription ?? "")
        }
        XCTAssertEqual(feed.category, "Tech")
        XCTAssertEqual(article.movedCategory, "Tech")
        XCTAssertEqual(article.labels, ["Tech"])
        let renames = recordedBodyStrings(method: "POST", pathPrefix: "/reader/api/0/rename-tag")
        XCTAssertEqual(renames.count, 2, "the rename and its rollback rename back")
        XCTAssertTrue(renames[1].contains("s=user%2F-%2Flabel%2FGadgets"), renames[1])
        XCTAssertTrue(renames[1].contains("dest=user%2F-%2Flabel%2FTech"), renames[1])
    }

    @MainActor
    func testWrongAccountAndMissingAccountRefuseBeforeAnyChange() async throws {
        // Hosted feeds of another account in the branch: the local
        // feed in the same branch stays untouched too.
        let (store, container, context) = makeStore(oldReader)
        defer { _ = container; FakeProviderProtocol.reset() }
        let hosted = seedFeed(id: "miniflux:7", category: "Tech", in: context)
        let local = seedFeed(id: "https://local.example/feed", category: "Tech", in: context)
        let article = seedArticle(id: "miniflux:70", feed: hosted, moved: "Tech",
                                  labels: ["Tech"], in: context)
        try context.save()
        do {
            try await store.renameCategory(from: "Tech", to: "Gadgets", in: context)
            XCTFail("another account's category must be refused")
        } catch is HostedCategoryError {}
        do {
            try await store.deleteCategory("Tech", in: context)
            XCTFail("another account's category must be refused")
        } catch is HostedCategoryError {}
        XCTAssertTrue(FakeProviderProtocol.recorded.isEmpty)
        XCTAssertEqual(hosted.category, "Tech")
        XCTAssertEqual(local.category, "Tech")
        XCTAssertEqual(article.movedCategory, "Tech")
        XCTAssertEqual(article.labels, ["Tech"])

        // No account signed in at all, fresh store and container.
        let (signedOut, signedOutContainer, signedOutContext) = makeStore(nil)
        defer { _ = signedOutContainer }
        let orphan = seedFeed(id: "miniflux:7", category: "Tech", in: signedOutContext)
        try signedOutContext.save()
        do {
            try await signedOut.renameCategory(from: "Tech", to: "Gadgets", in: signedOutContext)
            XCTFail("a hosted category with no account must be refused")
        } catch is HostedCategoryError {}
        do {
            try await signedOut.deleteCategory("Tech", in: signedOutContext)
            XCTFail("a hosted category with no account must be refused")
        } catch is HostedCategoryError {}
        XCTAssertTrue(FakeProviderProtocol.recorded.isEmpty)
        XCTAssertEqual(orphan.category, "Tech")
    }

    @MainActor
    func testHostedUncategorizedRefusesRenameAndDelete() async throws {
        let (store, container, context) = makeStore(miniflux)
        defer { _ = container; FakeProviderProtocol.reset() }
        let state = HostedCategoryMFState()
        state.categories = [HostedCategoryMFCategory(id: 9, title: "Uncategorized")]
        state.feeds = [
            HostedCategoryMFFeed(id: 10, title: "A", url: "https://a.example/feed", categoryID: 9),
        ]
        installMinifluxFake(state)
        let feed = seedFeed(id: "miniflux:10", category: "Uncategorized", in: context)
        try context.save()
        do {
            try await store.renameCategory(from: "Uncategorized", to: "Inbox", in: context)
            XCTFail("hosted Uncategorized must not rename")
        } catch let error as HostedCategoryError {
            XCTAssertTrue((error.errorDescription ?? "").contains("Move its feeds"),
                          error.errorDescription ?? "")
        }
        do {
            try await store.deleteCategory("Uncategorized", in: context)
            XCTFail("hosted Uncategorized must not delete")
        } catch is HostedCategoryError {}
        XCTAssertTrue(FakeProviderProtocol.recorded.isEmpty)
        XCTAssertEqual(feed.category, "Uncategorized")
    }

    @MainActor
    func testLocalOnlyRenameDeleteAndUncategorizedStillWork() async throws {
        let (store, container, context) = makeStore(nil)
        defer { _ = container; FakeProviderProtocol.reset() }
        let feed = seedFeed(id: "https://local.example/feed", category: "Tech / News", in: context)
        let stray = seedFeed(id: "https://stray.example/feed", category: "Uncategorized", in: context)
        let article = seedArticle(id: "https://local.example/1", feed: feed, moved: "Tech",
                                  labels: ["Tech / News", "Other"], in: context)
        try context.save()

        try await store.renameCategory(from: "Tech", to: "Gadgets", in: context)
        XCTAssertEqual(feed.category, "Gadgets / News")
        XCTAssertEqual(article.movedCategory, "Gadgets")
        XCTAssertEqual(article.labels, ["Gadgets / News", "Other"])

        // Local-only Uncategorized renames and deletes as before.
        try await store.renameCategory(from: "Uncategorized", to: "Inbox", in: context)
        XCTAssertEqual(stray.category, "Inbox")
        try await store.deleteCategory("Inbox", in: context)
        XCTAssertEqual(stray.category, Category.uncategorized)

        try await store.deleteCategory("Gadgets", in: context)
        XCTAssertEqual(feed.category, Category.uncategorized)
        XCTAssertNil(article.movedCategory)
        XCTAssertEqual(article.labels, ["Other"])
        XCTAssertTrue(FakeProviderProtocol.recorded.isEmpty, "local branches never touch the network")
    }

    @MainActor
    func testStaleMinifluxMirrorRefusesBeforeAnyWrite() async throws {
        let (store, container, context) = makeStore(miniflux)
        defer { _ = container; FakeProviderProtocol.reset() }
        let state = HostedCategoryMFState()
        state.categories = [
            HostedCategoryMFCategory(id: 1, title: "Tech"),
            HostedCategoryMFCategory(id: 4, title: "Other"),
            HostedCategoryMFCategory(id: 9, title: "Uncategorized"),
        ]
        // The server holds the feed, but under a different category
        // than this device believes.
        state.feeds = [
            HostedCategoryMFFeed(id: 10, title: "A", url: "https://a.example/feed", categoryID: 4),
        ]
        installMinifluxFake(state)
        let feed = seedFeed(id: "miniflux:10", category: "Tech", in: context)
        try context.save()
        do {
            try await store.renameCategory(from: "Tech", to: "Gadgets", in: context)
            XCTFail("a stale mirror must be refused")
        } catch let error as HostedCategoryError {
            XCTAssertTrue((error.errorDescription ?? "").contains("Sync first"),
                          error.errorDescription ?? "")
        }
        do {
            try await store.deleteCategory("Tech", in: context)
            XCTFail("a stale mirror must be refused")
        } catch is HostedCategoryError {}
        XCTAssertEqual(feed.category, "Tech")
        XCTAssertTrue(FakeProviderProtocol.recorded.allSatisfy {
            $0.request.httpMethod == "GET"
        }, "preflight reads only, no writes")
    }
}
