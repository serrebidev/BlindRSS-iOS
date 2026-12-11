// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation
import SwiftData
import XCTest

// Inoreader OAuth (#6) and hosted Load Older paging (#7) against the
// fake provider session shared with FeedParserTests. No real
// account, network, or web session is touched: authorization URLs,
// redirect answers, token exchanges, refreshes, and both paging
// dialects are answered by FakeProviderProtocol handlers and the
// exact requests are asserted from its recording.
private final class CallCounter {
    private var count = 0
    func increment() { count += 1 }
    var value: Int { count }
}

final class HostedOAuthPagingTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FakeProviderProtocol.reset()
        UserDefaults.standard.removeObject(forKey: "hosted.paging.v1")
        HostedConfig.clearOAuthTokens()
        InoreaderCredentialStore.clear()
    }

    override func tearDown() {
        FakeProviderProtocol.reset()
        UserDefaults.standard.removeObject(forKey: "hosted.paging.v1")
        HostedConfig.clearOAuthTokens()
        InoreaderCredentialStore.clear()
        super.tearDown()
    }

    @MainActor
    private func fakeHostedSync() -> HostedSync {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeProviderProtocol.self]
        return HostedSync(session: URLSession(configuration: configuration))
    }

    @MainActor
    private func makeContainer() throws -> ModelContainer {
        try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                           DeletedArticle.self, FilterRule.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func queryItems(_ url: URL?) -> [String: String] {
        guard let components = url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        else { return [:] }
        return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        })
    }

    // MARK: Authorization URL and redirect answer

    func testAuthorizationURLCarriesAppStateAndRedirect() {
        let url = InoreaderOAuth.authorizationURL(appID: "myapp", state: "state-1")
        XCTAssertEqual(url?.absoluteString.hasPrefix("https://www.inoreader.com/oauth2/auth?"), true)
        let items = queryItems(url)
        XCTAssertEqual(items["client_id"], "myapp")
        XCTAssertEqual(items["redirect_uri"], "blindrss://inoreader/oauth")
        XCTAssertEqual(items["response_type"], "code")
        XCTAssertEqual(items["scope"], "read write")
        XCTAssertEqual(items["state"], "state-1")
    }

    func testParseRedirectAcceptsMatchingStateOnly() {
        let good = URL(string: "blindrss://inoreader/oauth?code=abc&state=s1")!
        guard case .success(let code) = InoreaderOAuth.parseRedirect(good, expectedState: "s1") else {
            XCTFail("matching state must yield the code")
            return
        }
        XCTAssertEqual(code, "abc")

        guard case .failure(let wrongState) = InoreaderOAuth.parseRedirect(good, expectedState: "other")
        else { XCTFail("mismatched state must be refused"); return }
        XCTAssertEqual(wrongState, .invalidState("Inoreader"))

        let denied = URL(string: "blindrss://inoreader/oauth?error=access_denied&state=s1")!
        guard case .failure(.denied(_, "access_denied")) = InoreaderOAuth.parseRedirect(denied, expectedState: "s1")
        else { XCTFail("provider refusal must surface"); return }

        let foreign = URL(string: "blindrss://elsewhere/oauth?code=abc&state=s1")!
        guard case .failure(.denied(_, _)) = InoreaderOAuth.parseRedirect(foreign, expectedState: "s1")
        else { XCTFail("foreign redirect must be refused"); return }
    }

    func testTokenResponseAndErrorParsing() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let data = Data(#"{"access_token":"a1","refresh_token":"r1","expires_in":3600}"#.utf8)
        let tokens = InoreaderOAuth.parseTokenResponse(data, now: now)
        XCTAssertEqual(tokens?.accessToken, "a1")
        XCTAssertEqual(tokens?.refreshToken, "r1")
        XCTAssertEqual(tokens?.expiresAt, now.addingTimeInterval(3600))
        XCTAssertNil(InoreaderOAuth.parseTokenResponse(Data(#"{"error":"invalid_grant"}"#.utf8), now: now))
        XCTAssertEqual(InoreaderOAuth.tokenError(Data(#"{"error":"invalid_grant"}"#.utf8)), "invalid_grant")
        XCTAssertNil(InoreaderOAuth.tokenError(data))
    }

    // MARK: Code exchange and refresh over the fake session

    @MainActor
    func testCodeExchangePostsAuthorizationCodeForm() async throws {
        FakeProviderProtocol.handler = { _, _ in
            (200, Data(#"{"access_token":"ax","refresh_token":"rx","expires_in":1800}"#.utf8))
        }
        let tokens = try await fakeHostedSync().exchangeInoreaderCode(
            code: "code-9", appID: "appid", appKey: "appkey")
        XCTAssertEqual(tokens.accessToken, "ax")
        XCTAssertEqual(tokens.refreshToken, "rx")
        let body = String(data: FakeProviderProtocol.lastBody, encoding: .utf8) ?? ""
        XCTAssertTrue(body.contains("grant_type=authorization_code"))
        XCTAssertTrue(body.contains("code=code-9"))
        XCTAssertTrue(body.contains("client_id=appid"))
        XCTAssertTrue(body.contains("client_secret=appkey"))
        XCTAssertTrue(body.contains("redirect_uri=blindrss%3A%2F%2Finoreader%2Foauth"))
        XCTAssertEqual(FakeProviderProtocol.lastRequest?.url?.absoluteString,
                       "https://www.inoreader.com/oauth2/token")
    }

    @MainActor
    func testRefreshPostsRefreshTokenForm() async throws {
        FakeProviderProtocol.handler = { _, _ in
            (200, Data(#"{"access_token":"a2","expires_in":3600}"#.utf8))
        }
        let tokens = try await fakeHostedSync().refreshInoreaderTokens(
            appID: "appid", appKey: "appkey", refreshToken: "rtok")
        XCTAssertEqual(tokens.accessToken, "a2")
        XCTAssertNil(tokens.refreshToken)
        let body = String(data: FakeProviderProtocol.lastBody, encoding: .utf8) ?? ""
        XCTAssertTrue(body.contains("grant_type=refresh_token"))
        XCTAssertTrue(body.contains("refresh_token=rtok"))
    }

    // MARK: Refresh inside the request path

    private func oauthConfig(token: String, expiresAt: Date? = nil) -> HostedConfig {
        HostedConfig(kind: .inoreader, baseURL: "https://www.inoreader.com", username: "",
                     token: token, inoreaderAppID: "appid", inoreaderAppKey: "appkey",
                     inoreaderRefreshToken: "rtok", inoreaderTokenExpiresAt: expiresAt)
    }

    private func gReaderHandlers(tokenCalls: CallCounter) {
        FakeProviderProtocol.handler = { request, _ in
            let path = request.url?.path ?? ""
            if path == "/oauth2/token" {
                tokenCalls.increment()
                return (200, Data(#"{"access_token":"newtok","refresh_token":"rtok2","expires_in":3600}"#.utf8))
            }
            if path == "/reader/api/0/subscription/list" {
                if request.value(forHTTPHeaderField: "Authorization") != "Bearer newtok" {
                    return (401, Data())
                }
                return (200, Data(#"{"subscriptions":[{"id":"feed/https://x.example/feed","title":"F","url":"https://x.example/feed","categories":[]}]}"#.utf8))
            }
            if path.contains("/stream/contents/") {
                return (200, Data(#"{"items":[]}"#.utf8))
            }
            return (404, Data())
        }
    }

    @MainActor
    func test401RefreshesOnceAndRetriesWithBearerAndAppHeaders() async throws {
        let container = try makeContainer()
        let tokenCalls = CallCounter()
        gReaderHandlers(tokenCalls: tokenCalls)
        let config = oauthConfig(token: "oldtok")
        _ = try await fakeHostedSync().sync(config: config, in: container.mainContext)
        XCTAssertEqual(tokenCalls.value, 1)
        let listRequests = FakeProviderProtocol.recorded.map { $0.request }
            .filter { $0.url?.path == "/reader/api/0/subscription/list" }
        XCTAssertEqual(listRequests.count, 2)
        XCTAssertEqual(listRequests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer oldtok")
        XCTAssertEqual(listRequests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer newtok")
        XCTAssertEqual(listRequests.last?.value(forHTTPHeaderField: "AppId"), "appid")
        XCTAssertEqual(listRequests.last?.value(forHTTPHeaderField: "AppKey"), "appkey")
        // The rotated tokens are stored for the next sync. The CI
        // test host is built CODE_SIGNING_ALLOWED=NO, and an
        // unsigned host has no Keychain access (SecItemAdd answers
        // errSecMissingEntitlement), so storage is asserted only
        // where a probe write proves the Keychain usable; the
        // refresh and retry above are asserted either way.
        if HostedTokenStore.write("keychain-probe", account: "keychainProbe") {
            HostedTokenStore.clear(account: "keychainProbe")
            XCTAssertEqual(HostedTokenStore.read(), "newtok")
            XCTAssertEqual(InoreaderCredentialStore.refreshToken, "rtok2")
        }
    }

    @MainActor
    func testSecond401DoesNotRefreshAgain() async throws {
        let container = try makeContainer()
        let tokenCalls = CallCounter()
        FakeProviderProtocol.handler = { request, _ in
            if request.url?.path == "/oauth2/token" {
                tokenCalls.increment()
                return (200, Data(#"{"access_token":"newtok","expires_in":3600}"#.utf8))
            }
            return (401, Data())
        }
        do {
            _ = try await fakeHostedSync().sync(config: oauthConfig(token: "oldtok"),
                                                  in: container.mainContext)
            XCTFail("a persistent 401 must throw")
        } catch let error as LibraryError {
            guard case .httpStatus(401) = error else { XCTFail("expected HTTP 401, got \(error)"); return }
        }
        XCTAssertEqual(tokenCalls.value, 1)
        let apiCalls = FakeProviderProtocol.recorded.filter {
            $0.request.url?.path != "/oauth2/token"
        }
        XCTAssertEqual(apiCalls.count, 2, "first attempt plus exactly one retry")
    }

    @MainActor
    func testExpiredTokenRefreshesBeforeFirstRequest() async throws {
        let container = try makeContainer()
        let tokenCalls = CallCounter()
        gReaderHandlers(tokenCalls: tokenCalls)
        let config = oauthConfig(token: "oldtok", expiresAt: Date(timeIntervalSince1970: 1_000))
        _ = try await fakeHostedSync().sync(config: config, in: container.mainContext)
        XCTAssertEqual(tokenCalls.value, 1)
        XCTAssertEqual(FakeProviderProtocol.recorded.first?.request.url?.path, "/oauth2/token")
        let listRequests = FakeProviderProtocol.recorded.map { $0.request }
            .filter { $0.url?.path == "/reader/api/0/subscription/list" }
        XCTAssertEqual(listRequests.count, 1, "no doomed first attempt with the expired token")
        XCTAssertEqual(listRequests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer newtok")
    }

    @MainActor
    func testInvalidGrantSignsOutAndMakesNoApiCall() async throws {
        let container = try makeContainer()
        FakeProviderProtocol.handler = { request, _ in
            if request.url?.path == "/oauth2/token" {
                return (400, Data(#"{"error":"invalid_grant"}"#.utf8))
            }
            return (200, Data(#"{"subscriptions":[]}"#.utf8))
        }
        // Stored account tokens exist so the sign-out has something to clear.
        _ = HostedTokenStore.write("storedtok")
        _ = InoreaderCredentialStore.writeRefreshToken("rtok")
        let config = oauthConfig(token: "oldtok", expiresAt: Date(timeIntervalSince1970: 1_000))
        do {
            _ = try await fakeHostedSync().sync(config: config, in: container.mainContext)
            XCTFail("invalid_grant must throw")
        } catch let error as HostedLoginError {
            guard case .invalidGrant(_) = error else { XCTFail("expected invalidGrant, got \(error)"); return }
        }
        XCTAssertEqual(FakeProviderProtocol.recorded.count, 1, "only the token endpoint was called")
        XCTAssertNil(HostedTokenStore.read())
        XCTAssertEqual(InoreaderCredentialStore.refreshToken, "")
    }

    // MARK: Miniflux paging

    private func mfEntryJSON(_ id: Int, status: String = "unread", starred: Bool = false) -> String {
        #"{"id":\#(id),"feed_id":1,"title":"T\#(id)","url":"https://x.example/\#(id)","content":"","published_at":"2026-12-10T00:00:00Z","author":"","status":"\#(status)","starred":\#(starred),"enclosures":[]}"#
    }

    @MainActor
    private func makeMinifluxFeed(_ context: ModelContext, ids: [Int]) -> Feed {
        let feed = Feed(id: "miniflux:1", url: "https://x.example/feed", title: "F")
        context.insert(feed)
        for id in ids {
            let article = Article(id: "miniflux:\(id)", title: "T\(id)",
                                  url: "https://x.example/\(id)", content: "", feed: feed)
            feed.articles.append(article)
            context.insert(article)
        }
        return feed
    }

    @MainActor
    func testMinifluxLoadOlderPagesByOffsetUntilExhausted() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let feed = makeMinifluxFeed(context, ids: [1, 2, 3])
        try context.save()
        var seenOffset: String?
        FakeProviderProtocol.handler = { request, _ in
            seenOffset = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "offset" })?.value
            let page = #"{"entries":[\#(self.mfEntryJSON(4)),\#(self.mfEntryJSON(5))]}"#
            return (200, Data(page.utf8))
        }
        let config = HostedConfig(kind: .miniflux, baseURL: "https://rss.example.com",
                                  username: "", token: "tok")
        let result = try await fakeHostedSync().loadOlder(config: config, feed: feed, in: context)
        XCTAssertEqual(seenOffset, "3", "seeded after the three articles already held")
        XCTAssertEqual(result.added, 2)
        XCTAssertEqual(result.fetched, 2)
        XCTAssertFalse(result.hasMore)
        XCTAssertEqual(Set(feed.articles.map(\.id)),
                       ["miniflux:1", "miniflux:2", "miniflux:3", "miniflux:4", "miniflux:5"])
        let state = HostedPagingStore.state(forKey: HostedPagingStore.feedKey(kind: .miniflux, feedID: feed.id))
        XCTAssertEqual(state.offset, 5)
        XCTAssertTrue(state.exhausted)

        let callsBefore = FakeProviderProtocol.recorded.count
        let again = try await fakeHostedSync().loadOlder(config: config, feed: feed, in: context)
        XCTAssertEqual(again.added, 0)
        XCTAssertFalse(again.hasMore)
        XCTAssertEqual(FakeProviderProtocol.recorded.count, callsBefore, "exhausted state makes no request")
    }

    @MainActor
    func testMinifluxLoadOlderDedupesAndPreservesPendingRead() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let feed = makeMinifluxFeed(context, ids: [1, 2, 3, 4])
        let four = try XCTUnwrap(feed.articles.first(where: { $0.id == "miniflux:4" }))
        four.isRead = true
        four.pendingHostedRead = true
        try context.save()
        FakeProviderProtocol.handler = { _, _ in
            // Overlap page: 4 again (server unread, starred) plus new 5.
            let page = #"{"entries":[\#(self.mfEntryJSON(4, status: "unread", starred: true)),\#(self.mfEntryJSON(5, starred: true))]}"#
            return (200, Data(page.utf8))
        }
        let config = HostedConfig(kind: .miniflux, baseURL: "https://rss.example.com",
                                  username: "", token: "tok")
        let result = try await fakeHostedSync().loadOlder(config: config, feed: feed, in: context)
        XCTAssertEqual(result.added, 1)
        XCTAssertTrue(four.isRead, "a pending local read is never overwritten by paging")
        XCTAssertEqual(four.pendingHostedRead, true)
        XCTAssertTrue(four.isFavorite, "an unpending favorite takes the server value")
        XCTAssertEqual(feed.articles.filter { $0.id == "miniflux:4" }.count, 1)
    }

    @MainActor
    func testMinifluxLoadOlderRespectsTombstones() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let feed = makeMinifluxFeed(context, ids: [1])
        let deleted = Article(id: "miniflux:6", title: "Gone", url: "https://x.example/6", content: "", feed: feed)
        context.insert(DeletedArticle(feedID: feed.id, article: deleted))
        try context.save()
        FakeProviderProtocol.handler = { _, _ in
            let page = #"{"entries":[\#(self.mfEntryJSON(6)),\#(self.mfEntryJSON(7))]}"#
            return (200, Data(page.utf8))
        }
        let config = HostedConfig(kind: .miniflux, baseURL: "https://rss.example.com",
                                  username: "", token: "tok")
        let result = try await fakeHostedSync().loadOlder(config: config, feed: feed, in: context)
        XCTAssertEqual(result.added, 1)
        XCTAssertFalse(feed.articles.contains(where: { $0.id == "miniflux:6" }))
        XCTAssertTrue(feed.articles.contains(where: { $0.id == "miniflux:7" }))
    }

    // MARK: Google Reader paging

    private func grItemJSON(_ id: String, read: Bool = false, starred: Bool = false) -> String {
        var cats: [String] = []
        if read { cats.append("user/-/state/com.google/read") }
        if starred { cats.append("user/-/state/com.google/starred") }
        let joined = cats.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"id":"\#(id)","title":"Item \#(id)","published":1700000000,"canonical":[{"href":"https://x.example/\#(id)"}],"categories":[\#(joined)]}"#
    }

    @MainActor
    func testGReaderLoadOlderFollowsContinuationToEnd() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let feedID = "greader:inoreader:feed/https://x.example/feed"
        let feed = Feed(id: feedID, url: "https://x.example/feed", title: "F")
        context.insert(feed)
        let existing = Article(id: "greader:inoreader:1", title: "Item 1",
                               url: "https://x.example/1", content: "",
                               isRead: true, isFavorite: true, feed: feed)
        existing.pendingHostedFavorite = true
        existing.pendingHostedRead = true
        feed.articles.append(existing)
        context.insert(existing)
        try context.save()
        let key = HostedPagingStore.feedKey(kind: .inoreader, feedID: feedID)
        HostedPagingStore.save(HostedPagingState(offset: 0, continuation: "abc",
                                                 exhausted: false, seeded: true), forKey: key)
        var continuationsSent: [String] = []
        FakeProviderProtocol.handler = { request, _ in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let token = items.first(where: { $0.name == "c" })?.value ?? ""
            continuationsSent.append(token)
            if token == "abc" {
                // Duplicate 1 (server favorite now false, but the
                // local favorite is pending) plus new 2.
                let page = #"{"items":[\#(self.grItemJSON("1")),\#(self.grItemJSON("2", read: true))],"continuation":"def"}"#
                return (200, Data(page.utf8))
            }
            let page = #"{"items":[\#(self.grItemJSON("3"))]}"#
            return (200, Data(page.utf8))
        }
        let config = HostedConfig(kind: .inoreader, baseURL: "https://www.inoreader.com",
                                  username: "", token: "tok")
        let first = try await fakeHostedSync().loadOlder(config: config, feed: feed, in: context)
        XCTAssertEqual(first.added, 1)
        XCTAssertEqual(first.fetched, 2)
        XCTAssertTrue(first.hasMore)
        XCTAssertTrue(existing.isFavorite, "pending favorite preserved across paging")
        XCTAssertTrue(existing.isRead, "pending read value kept its local state")

        let second = try await fakeHostedSync().loadOlder(config: config, feed: feed, in: context)
        XCTAssertEqual(second.added, 1)
        XCTAssertFalse(second.hasMore)
        XCTAssertEqual(continuationsSent, ["abc", "def"])
        XCTAssertEqual(Set(feed.articles.map(\.id)),
                       ["greader:inoreader:1", "greader:inoreader:2", "greader:inoreader:3"])
        let two = try XCTUnwrap(feed.articles.first(where: { $0.id == "greader:inoreader:2" }))
        XCTAssertTrue(two.isRead, "new page articles carry the server read state")
        let state = HostedPagingStore.state(forKey: key)
        XCTAssertTrue(state.exhausted)
        XCTAssertNil(state.continuation)
    }

    @MainActor
    func testGReaderLoadOlderRespectsTombstones() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let feedID = "greader:bazqux:feed/https://x.example/feed"
        let feed = Feed(id: feedID, url: "https://x.example/feed", title: "F")
        context.insert(feed)
        let deleted = Article(id: "greader:bazqux:9", title: "Gone",
                              url: "https://x.example/9", content: "", feed: feed)
        context.insert(DeletedArticle(feedID: feedID, article: deleted))
        try context.save()
        FakeProviderProtocol.handler = { _, _ in
            let page = #"{"items":[\#(self.grItemJSON("9")),\#(self.grItemJSON("10"))]}"#
            return (200, Data(page.utf8))
        }
        let config = HostedConfig(kind: .bazqux, baseURL: "https://bazqux.com",
                                  username: "", token: "tok")
        let result = try await fakeHostedSync().loadOlder(config: config, feed: feed, in: context)
        XCTAssertEqual(result.added, 1)
        XCTAssertFalse(feed.articles.contains(where: { $0.id == "greader:bazqux:9" }))
        XCTAssertTrue(feed.articles.contains(where: { $0.id == "greader:bazqux:10" }))
    }

    @MainActor
    func testGReaderSyncSeedsFeedContinuation() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        FakeProviderProtocol.handler = { request, _ in
            let path = request.url?.path ?? ""
            if path == "/reader/api/0/subscription/list" {
                return (200, Data(#"{"subscriptions":[{"id":"feed/https://x.example/feed","title":"F","url":"https://x.example/feed","categories":[]}]}"#.utf8))
            }
            let page = #"{"items":[\#(self.grItemJSON("1"))],"continuation":"xyz"}"#
            return (200, Data(page.utf8))
        }
        let config = HostedConfig(kind: .theOldReader, baseURL: "https://theoldreader.com",
                                  username: "", token: "tok")
        _ = try await fakeHostedSync().sync(config: config, in: context, pushChanges: false)
        let feedID = "greader:theOldReader:feed/https://x.example/feed"
        let state = HostedPagingStore.state(
            forKey: HostedPagingStore.feedKey(kind: .theOldReader, feedID: feedID))
        XCTAssertTrue(state.seeded)
        XCTAssertEqual(state.continuation, "xyz")
        XCTAssertFalse(state.exhausted)
    }

    // MARK: Audit 3298 findings 1-4

    /// Finding 1: filtered Miniflux views seed at 0, never at the
    /// count of ALL held articles (which exhausted them at once).
    @MainActor
    func testMinifluxFilteredViewsSeedAtZero() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        _ = makeMinifluxFeed(context, ids: [1, 2, 3, 4, 5])
        try context.save()
        var offsets: [String: String] = [:]
        FakeProviderProtocol.handler = { request, _ in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let offset = items.first(where: { $0.name == "offset" })?.value ?? ""
            if items.contains(where: { $0.name == "starred" }) {
                offsets["favorites"] = offset
            } else if let status = items.first(where: { $0.name == "status" })?.value {
                offsets[status] = offset
            } else {
                offsets["all"] = offset
            }
            let page = #"{"entries":[\#(self.mfEntryJSON(9))]}"#
            return (200, Data(page.utf8))
        }
        let config = HostedConfig(kind: .miniflux, baseURL: "https://rss.example.com",
                                  username: "", token: "tok")
        for view in ["favorites", "unread", "read"] {
            let result = try await fakeHostedSync().loadOlder(config: config, feed: nil, view: view, in: context)
            XCTAssertEqual(result.fetched, 1)
        }
        XCTAssertEqual(offsets["favorites"], "0")
        XCTAssertEqual(offsets["unread"], "0")
        XCTAssertEqual(offsets["read"], "0")
        // Each filtered view advanced only by its own page.
        for view in ["favorites", "unread", "read"] {
            let state = HostedPagingStore.state(
                forKey: HostedPagingStore.viewKey(kind: .miniflux, view: view))
            XCTAssertEqual(state.offset, 1, view)
            XCTAssertTrue(state.seeded, view)
        }
    }

    /// Finding 2 (Miniflux): a sync never pulls the saved "all"
    /// offset back over progress the user already paged to.
    func testMinifluxSyncSeedPreservesDeeperOffset() {
        let unseeded = HostedSync.minifluxSyncSeed(existing: HostedPagingState(),
                                                   fetched: 2000, maxEntries: 2000)
        XCTAssertEqual(unseeded.offset, 2000)
        XCTAssertFalse(unseeded.exhausted)
        XCTAssertTrue(unseeded.seeded)

        let deep = HostedPagingState(offset: 2500, continuation: nil, exhausted: false, seeded: true)
        let preserved = HostedSync.minifluxSyncSeed(existing: deep, fetched: 2000, maxEntries: 2000)
        XCTAssertEqual(preserved.offset, 2500, "deeper paging progress survives a sync")
        XCTAssertFalse(preserved.exhausted)

        let shallow = HostedSync.minifluxSyncSeed(
            existing: HostedPagingState(offset: 100, continuation: nil, exhausted: false, seeded: true),
            fetched: 2000, maxEntries: 2000)
        XCTAssertEqual(shallow.offset, 2000, "a sync that reached further still advances the seed")

        let done = HostedSync.minifluxSyncSeed(existing: deep, fetched: 50, maxEntries: 2000)
        XCTAssertTrue(done.exhausted, "a sync that reached the server end exhausts even a deeper offset")
        XCTAssertEqual(done.offset, 2500)
    }

    /// Finding 2 (Google Reader): sync does not overwrite a feed
    /// continuation the user already paged past the first page.
    @MainActor
    func testGReaderSyncPreservesDeeperContinuation() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let feedID = "greader:theOldReader:feed/https://x.example/feed"
        let feed = Feed(id: feedID, url: "https://x.example/feed", title: "F")
        context.insert(feed)
        try context.save()
        let key = HostedPagingStore.feedKey(kind: .theOldReader, feedID: feedID)
        HostedPagingStore.save(HostedPagingState(offset: 0, continuation: "deep-token",
                                                 exhausted: false, seeded: true), forKey: key)
        FakeProviderProtocol.handler = { request, _ in
            let path = request.url?.path ?? ""
            if path == "/reader/api/0/subscription/list" {
                return (200, Data(#"{"subscriptions":[{"id":"feed/https://x.example/feed","title":"F","url":"https://x.example/feed","categories":[]}]}"#.utf8))
            }
            let page = #"{"items":[\#(self.grItemJSON("1"))],"continuation":"first-page-token"}"#
            return (200, Data(page.utf8))
        }
        let config = HostedConfig(kind: .theOldReader, baseURL: "https://theoldreader.com",
                                  username: "", token: "tok")
        _ = try await fakeHostedSync().sync(config: config, in: context, pushChanges: false)
        let state = HostedPagingStore.state(forKey: key)
        XCTAssertEqual(state.continuation, "deep-token", "sync must not restart paging from page one")
        XCTAssertFalse(state.exhausted)
    }

    /// Finding 4: special characters in a continuation token are
    /// strictly percent-encoded, and a provider repeating the same
    /// non-empty continuation ends the stream instead of looping.
    func testStrictQueryValueEscapesSeparators() {
        XCTAssertEqual(HostedSync.strictQueryValue("a&b=c+d%"), "a%26b%3Dc%2Bd%25")
        XCTAssertEqual(HostedSync.strictQueryValue("plain-._~1"), "plain-._~1")
    }

    @MainActor
    func testGReaderRepeatedContinuationEndsStream() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let feedID = "greader:inoreader:feed/https://x.example/feed"
        let feed = Feed(id: feedID, url: "https://x.example/feed", title: "F")
        context.insert(feed)
        try context.save()
        let key = HostedPagingStore.feedKey(kind: .inoreader, feedID: feedID)
        let token = "a&b=c+d"
        HostedPagingStore.save(HostedPagingState(offset: 0, continuation: token,
                                                 exhausted: false, seeded: true), forKey: key)
        FakeProviderProtocol.handler = { request, _ in
            let page = #"{"items":[\#(self.grItemJSON("2"))],"continuation":"a&b=c+d"}"#
            return (200, Data(page.utf8))
        }
        let config = HostedConfig(kind: .inoreader, baseURL: "https://www.inoreader.com",
                                  username: "", token: "tok")
        let result = try await fakeHostedSync().loadOlder(config: config, feed: feed, in: context)
        XCTAssertEqual(result.added, 1, "the repeated page's items still land")
        XCTAssertFalse(result.hasMore, "an unchanged continuation is exhausted, not a loop")
        let requestURL = try XCTUnwrap(FakeProviderProtocol.recorded.last?.request.url)
        XCTAssertTrue(requestURL.absoluteString.contains("c=a%26b%3Dc%2Bd"),
                      "token must travel strictly encoded: \(requestURL.absoluteString)")
        let decoded = URLComponents(url: requestURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "c" })?.value
        XCTAssertEqual(decoded, token)
        let state = HostedPagingStore.state(forKey: key)
        XCTAssertTrue(state.exhausted)
        let callsBefore = FakeProviderProtocol.recorded.count
        let again = try await fakeHostedSync().loadOlder(config: config, feed: feed, in: context)
        XCTAssertEqual(again.fetched, 0)
        XCTAssertEqual(FakeProviderProtocol.recorded.count, callsBefore, "exhausted state makes no request")
    }
}
