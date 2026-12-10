// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import XCTest

/// #19 discovery source and locale logic, and #20 individual article
/// notification policy and pending-route logic. Pure decisions only:
/// no network, no notification centre delivery.
final class DiscoverNotifyTests: XCTestCase {

    // MARK: Locale normalization and resolution

    func testLocaleNormalization() {
        XCTAssertEqual(DiscoverLocale.normalizedCountry("ca"), "CA")
        XCTAssertEqual(DiscoverLocale.normalizedCountry(" CA "), "CA")
        XCTAssertNil(DiscoverLocale.normalizedCountry("CAN"))
        XCTAssertNil(DiscoverLocale.normalizedCountry(""))
        XCTAssertNil(DiscoverLocale.normalizedCountry("C1"))
        XCTAssertEqual(DiscoverLocale.normalizedLanguage("EN"), "en")
        XCTAssertEqual(DiscoverLocale.normalizedLanguage("pt-BR"), "pt")
        XCTAssertNil(DiscoverLocale.normalizedLanguage("e"))
        XCTAssertNil(DiscoverLocale.normalizedLanguage("english"))
    }

    func testLocaleResolveFallsBackToDevice() {
        let device = DiscoverLocale(country: "GB", language: "en")
        XCTAssertEqual(DiscoverLocale.resolve(storedCountry: "", storedLanguage: "", device: device), device)
        XCTAssertEqual(DiscoverLocale.resolve(storedCountry: "fr-be", storedLanguage: "de", device: device),
                       DiscoverLocale(country: "GB", language: "de"))
        XCTAssertEqual(DiscoverLocale.resolve(storedCountry: "ca", storedLanguage: "fr", device: device),
                       DiscoverLocale(country: "CA", language: "fr"))
    }

    // MARK: Query construction

    func testApplePodcastsURLCarriesCountry() {
        let locale = DiscoverLocale(country: "CA", language: "fr")
        let url = DiscoverQuery.applePodcastsURL(term: "space talk", locale: locale)
        XCTAssertNotNil(url)
        let items = Dictionary(uniqueKeysWithValues: (url?.queryComponents() ?? []).map { ($0.name, $0.value) })
        XCTAssertEqual(url?.host, "itunes.apple.com")
        XCTAssertEqual(items["country"], "CA")
        XCTAssertEqual(items["lang"], "fr_ca")
        XCTAssertEqual(items["entity"], "podcast")
        XCTAssertEqual(items["term"], "space talk")
    }

    func testGoogleNewsURLCarriesLocale() {
        let locale = DiscoverLocale(country: "DE", language: "de")
        let url = DiscoverQuery.googleNewsURL(term: "Klima", locale: locale)
        let items = Dictionary(uniqueKeysWithValues: (url?.queryComponents() ?? []).map { ($0.name, $0.value) })
        XCTAssertEqual(url?.host, "news.google.com")
        XCTAssertEqual(items["hl"], "de-DE")
        XCTAssertEqual(items["gl"], "DE")
        XCTAssertEqual(items["ceid"], "DE:de")
        XCTAssertEqual(items["q"], "Klima")
        // The constructed directory result uses the same locale.
        let results = DirectorySearch.constructedNewsResults(term: "Klima", locale: locale)
        XCTAssertTrue(results[0].url.contains("hl=de-DE"))
        XCTAssertTrue(results[0].url.contains("gl=DE"))
        XCTAssertTrue(results[0].url.contains("ceid=DE%3Ade") || results[0].url.contains("ceid=DE:de"))
        XCTAssertFalse(results[1].url.contains("gl="))
    }

    // MARK: Source selection

    func testSourceSelectionGroups() {
        XCTAssertEqual(DiscoverSource.all.nameSources(),
                       DiscoverSource.podcastSources + DiscoverSource.rssSources)
        XCTAssertEqual(DiscoverSource.allPodcasts.nameSources(), DiscoverSource.podcastSources)
        XCTAssertEqual(DiscoverSource.allRSS.nameSources(), DiscoverSource.rssSources)
        XCTAssertEqual(DiscoverSource.gpodder.nameSources(), [.gpodder])
        XCTAssertEqual(DiscoverSource.feedsearch.nameSources(), [])
        XCTAssertEqual(DiscoverSource.websiteScan.nameSources(), [])
        XCTAssertEqual(DiscoverSource.all.urlSources(), [.feedsearch, .websiteScan])
        XCTAssertEqual(DiscoverSource.feedsearch.urlSources(), [.feedsearch])
        XCTAssertEqual(DiscoverSource.gpodder.urlSources(), [.feedsearch, .websiteScan])
    }

    func testOnlyAppleAndGoogleNewsSupportLocale() {
        let supported = DiscoverSource.allCases.filter { $0.supportsLocale }
        XCTAssertEqual(supported, [.applePodcasts, .googleNews])
        XCTAssertTrue(DiscoverSource.all.selectionSupportsLocale)
        XCTAssertTrue(DiscoverSource.allPodcasts.selectionSupportsLocale)
        XCTAssertTrue(DiscoverSource.allRSS.selectionSupportsLocale)
        XCTAssertFalse(DiscoverSource.gpodder.selectionSupportsLocale)
        XCTAssertFalse(DiscoverSource.feedsearch.selectionSupportsLocale)
    }

    // MARK: Per-source failure aggregation

    func testAggregateKeepsSuccessesAndLabelsFailures() {
        let feed = PodcastService.FeedResult(title: "Pod A", url: "https://a.example/feed.xml",
                                             website: nil, source: "gPodder")
        let entries: [(DiscoverSource, Result<SourcePayload, SourceFailure>)] = [
            (.gpodder, .success(.feeds([feed]))),
            (.fyyd, .failure(SourceFailure(source: .fyyd, message: "The network is unreachable"))),
            (.podverse, .success(.feeds([]))),
        ]
        let outcome = DiscoverySearch.aggregate(entries)
        XCTAssertEqual(outcome.feeds.map(\.url), ["https://a.example/feed.xml"])
        XCTAssertEqual(outcome.feeds.first?.source, "gPodder")
        XCTAssertEqual(outcome.failures.count, 1)
        XCTAssertEqual(outcome.failures.first?.source, .fyyd)
        XCTAssertEqual(outcome.failures.first?.message, "The network is unreachable")
    }

    func testAggregateDedupesByURLAndFillsSource() {
        let unlabelled = PodcastService.FeedResult(title: "Shared", url: "https://s.example/rss",
                                                   website: nil, source: "")
        let labelled = PodcastService.FeedResult(title: "Shared copy", url: "https://s.example/rss",
                                                 website: nil, source: "fyyd")
        let podcast = PodcastService.SearchResult(collectionId: 9, collectionName: "Show",
                                                  artistName: "Host", feedUrl: "https://p.example/rss")
        let outcome = DiscoverySearch.aggregate([
            (.gpodder, .success(.feeds([unlabelled]))),
            (.fyyd, .success(.feeds([labelled]))),
            (.applePodcasts, .success(.podcasts([podcast]))),
        ])
        XCTAssertEqual(outcome.feeds.count, 1)
        XCTAssertEqual(outcome.feeds.first?.source, "gPodder")
        XCTAssertEqual(outcome.podcasts.count, 1)
        XCTAssertEqual(outcome.resultCount, 2)
    }
}

private extension URL {
    func queryComponents() -> [(name: String, value: String)] {
        URLComponents(url: self, resolvingAgainstBaseURL: false)?.queryItems?
            .map { ($0.name, $0.value ?? "") } ?? []
    }
}

// MARK: - Individual article notifications (#20)

final class ArticleNotificationTests: XCTestCase {
    private func candidate(_ id: String, title: String = "Story",
                           feed: String = "Daily News", unread: Bool = true,
                           feedEnabled: Bool = true, ruleSuppressed: Bool = false,
                           tombstone: Bool = false) -> ArticleNotificationCandidate {
        ArticleNotificationCandidate(articleID: id, title: title, feedTitle: feed,
                                     isUnread: unread, feedNotificationsEnabled: feedEnabled,
                                     suppressedByRule: ruleSuppressed,
                                     suppressedByTombstone: tombstone)
    }

    func testEligibilityRespectsMutingRulesTombstonesAndReadState() {
        XCTAssertTrue(ArticleNotificationPolicy.eligible(candidate("a")))
        XCTAssertFalse(ArticleNotificationPolicy.eligible(candidate("b", feedEnabled: false)))
        XCTAssertFalse(ArticleNotificationPolicy.eligible(candidate("c", ruleSuppressed: true)))
        XCTAssertFalse(ArticleNotificationPolicy.eligible(candidate("d", tombstone: true)))
        XCTAssertFalse(ArticleNotificationPolicy.eligible(candidate("e", unread: false)))
        XCTAssertFalse(ArticleNotificationPolicy.eligible(candidate("")))
        let filtered = ArticleNotificationPolicy.filterEligible([
            candidate("keep"),
            candidate("muted", feedEnabled: false),
            candidate("quiet", ruleSuppressed: true),
        ])
        XCTAssertEqual(filtered.map(\.articleID), ["keep"])
    }

    func testCapUnlimitedWhenZero() {
        let items = (0..<5).map { candidate("id-\($0)") }
        let decision = ArticleNotificationPolicy.decide(eligible: items, cap: 0, showSummary: true)
        XCTAssertEqual(decision.toNotify.count, 5)
        XCTAssertEqual(decision.overflowCount, 0)
        XCTAssertFalse(decision.showSummary)
    }

    func testCapSplitsOverflowAndSummary() {
        let items = (0..<5).map { candidate("id-\($0)") }
        let withSummary = ArticleNotificationPolicy.decide(eligible: items, cap: 3, showSummary: true)
        XCTAssertEqual(withSummary.toNotify.map(\.articleID), ["id-0", "id-1", "id-2"])
        XCTAssertEqual(withSummary.overflowCount, 2)
        XCTAssertTrue(withSummary.showSummary)
        XCTAssertEqual(ArticleNotificationPolicy.summaryBody(overflowCount: 2),
                       "2 more new article notifications were suppressed by your notification cap.")
        let withoutSummary = ArticleNotificationPolicy.decide(eligible: items, cap: 3, showSummary: false)
        XCTAssertEqual(withoutSummary.toNotify.count, 3)
        XCTAssertEqual(withoutSummary.overflowCount, 2)
        XCTAssertFalse(withoutSummary.showSummary)
    }

    func testCapExactFitHasNoOverflow() {
        let items = (0..<3).map { candidate("id-\($0)") }
        let decision = ArticleNotificationPolicy.decide(eligible: items, cap: 3, showSummary: true)
        XCTAssertEqual(decision.toNotify.count, 3)
        XCTAssertEqual(decision.overflowCount, 0)
        XCTAssertFalse(decision.showSummary)
        // A negative cap behaves as unlimited, never as a crash or zero.
        XCTAssertEqual(ArticleNotificationPolicy.decide(eligible: items, cap: -2, showSummary: true).toNotify.count, 3)
    }

    func testContentCarriesTitleFeedNameAndArticleID() {
        let content = ArticleNotificationPolicy.content(
            for: candidate("feed-1:guid-9", title: "Big Story", feed: "Daily News"))
        XCTAssertEqual(content.title, "Big Story")
        XCTAssertEqual(content.body, "Daily News")
        XCTAssertEqual(content.userInfo["articleID"] as? String, "feed-1:guid-9")
        XCTAssertEqual(content.threadIdentifier, "Daily News")
        let untitled = ArticleNotificationPolicy.content(for: candidate("x", title: "", feed: ""))
        XCTAssertEqual(untitled.title, "New article")
    }

    func testPendingRouterStashConsumeAndResolve() {
        let suite = "DiscoverNotifyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(PendingArticleRouter.consume(defaults: defaults))
        PendingArticleRouter.stash(articleID: "  ", defaults: defaults)
        XCTAssertNil(PendingArticleRouter.peek(defaults: defaults))
        PendingArticleRouter.stash(articleID: "article-42", defaults: defaults)
        XCTAssertEqual(PendingArticleRouter.peek(defaults: defaults), "article-42")
        XCTAssertEqual(PendingArticleRouter.resolve(pendingID: "article-42",
                                                    availableIDs: ["article-42", "other"]), "article-42")
        XCTAssertNil(PendingArticleRouter.resolve(pendingID: "article-42", availableIDs: ["other"]))
        XCTAssertNil(PendingArticleRouter.resolve(pendingID: nil, availableIDs: ["article-42"]))
        XCTAssertEqual(PendingArticleRouter.consume(defaults: defaults), "article-42")
        XCTAssertNil(PendingArticleRouter.consume(defaults: defaults))
    }
}
