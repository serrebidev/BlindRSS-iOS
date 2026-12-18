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

// MARK: - Notify about an article title only once (Python PR #160)

/// Desktop Python PR #160 parity: the opt-in notify-once setting,
/// its title fingerprints, the persisted history, and the
/// pre-feature behaviour when it is off.
final class NotifyOnceTests: XCTestCase {
    private func candidate(_ id: String, title: String = "Story",
                           feed: String = "Daily News") -> ArticleNotificationCandidate {
        ArticleNotificationCandidate(articleID: id, title: title, feedTitle: feed,
                                     isUnread: true, feedNotificationsEnabled: true,
                                     suppressedByRule: false, suppressedByTombstone: false)
    }

    private func keptIDs(_ candidates: [ArticleNotificationCandidate],
                         notifyOnce: Bool, history: [String] = []) -> [String] {
        ArticleNotificationPolicy.deduplicated(candidates, notifyOnce: notifyOnce,
                                               history: history).kept.map(\.articleID)
    }

    func testSameTitleFromTwoFeedsNotifiesOnce() {
        let batch = [
            candidate("feed-a:1", title: "Same Story", feed: "Feed A"),
            candidate("feed-b:9", title: "Same Story", feed: "Feed B"),
            candidate("feed-a:2", title: "Other Story", feed: "Feed A"),
        ]
        let decision = ArticleNotificationPolicy.deduplicated(
            batch, notifyOnce: true, history: [])
        XCTAssertEqual(decision.kept.map(\.articleID), ["feed-a:1", "feed-a:2"])
        XCTAssertEqual(decision.silencedCount, 1)
    }

    func testTitleComparisonIgnoresCaseAndWhitespace() {
        let batch = [
            candidate("a", title: "  The   Big Story "),
            candidate("b", title: "the big story"),
            candidate("c", title: "THE\nBIG\tSTORY"),
        ]
        XCTAssertEqual(keptIDs(batch, notifyOnce: true), ["a"])
        // The fingerprint itself: sha256("title:the big story")[:16].
        XCTAssertEqual(ArticleNotificationPolicy.fingerprint(title: "  The   Big Story ", id: "a"),
                       "dd637bb589a7cb5a")
        XCTAssertEqual(ArticleNotificationPolicy.fingerprint(title: "Same Story", id: "x"),
                       "0ac9276972d565eb")
    }

    func testUntitledFallsBackToID() {
        // sha256("id:feed-1:guid-9")[:16]; the id is trimmed first.
        XCTAssertEqual(ArticleNotificationPolicy.fingerprint(title: "", id: " feed-1:guid-9 "),
                       "bdfbd8d803924fd5")
        XCTAssertEqual(ArticleNotificationPolicy.fingerprint(title: "   ", id: "feed-1:guid-9"),
                       "bdfbd8d803924fd5")
        let batch = [
            candidate("feed-a:1", title: ""),
            candidate("feed-a:1", title: ""),
            candidate("feed-b:1", title: ""),
        ]
        XCTAssertEqual(keptIDs(batch, notifyOnce: true), ["feed-a:1", "feed-b:1"])
    }

    func testNeitherTitleNorIDIsNeverSilenced() {
        XCTAssertNil(ArticleNotificationPolicy.fingerprint(title: "", id: ""))
        XCTAssertNil(ArticleNotificationPolicy.fingerprint(title: "  ", id: " "))
        let batch = [candidate("", title: ""), candidate("", title: "")]
        let decision = ArticleNotificationPolicy.deduplicated(
            batch, notifyOnce: true, history: [])
        XCTAssertEqual(decision.kept.count, 2)
        XCTAssertEqual(decision.silencedCount, 0)
    }

    func testOffIsIDKeyedAndIgnoresTitlesAndHistory() {
        let batch = [
            candidate("feed-a:1", title: "Same Story"),
            candidate("feed-b:9", title: "Same Story"),
            candidate("feed-a:1", title: "Different Story"),
        ]
        // Same title, different ids: both notify. Same id again in
        // one batch: deduplicated. A seeded history changes nothing.
        let history = [ArticleNotificationPolicy.fingerprint(title: "Same Story", id: "x")!]
        XCTAssertEqual(keptIDs(batch, notifyOnce: false, history: history),
                       ["feed-a:1", "feed-b:9"])
    }

    func testSeededHistorySilencesAlreadyNotifiedTitles() {
        let history = [ArticleNotificationPolicy.fingerprint(title: "Same Story", id: "old")!]
        let batch = [
            candidate("feed-a:1", title: "same story"),
            candidate("feed-a:2", title: "Fresh Story"),
        ]
        XCTAssertEqual(keptIDs(batch, notifyOnce: true, history: history), ["feed-a:2"])
    }

    func testHistoryAppendIsSortedDedupedAndCapped() {
        let existing = ["0000000000000001", "0000000000000002"]
        let updated = ArticleNotificationPolicy.updatedHistory(
            existing, adding: ["ffffffffffffffff", "0000000000000002",
                               "aaaaaaaaaaaaaaaa", "ffffffffffffffff"])
        XCTAssertEqual(updated, ["0000000000000001", "0000000000000002",
                                 "aaaaaaaaaaaaaaaa", "ffffffffffffffff"])
        // Cap: 2000 kept, oldest pruned first.
        let full = (0..<2000).map { String(format: "%016x", $0) }
        let pruned = ArticleNotificationPolicy.updatedHistory(
            full, adding: ["ffffffffffffffff"])
        XCTAssertEqual(pruned.count, 2000)
        XCTAssertEqual(pruned.first, String(format: "%016x", 1))
        XCTAssertEqual(pruned.last, "ffffffffffffffff")
        XCTAssertEqual(ArticleNotificationPolicy.onceHistoryLimit, 2000)
    }

    func testCorruptHistoryIsTolerated() {
        XCTAssertEqual(ArticleNotificationPolicy.sanitizedHistory(
            ["garbage", "", "0AC9276972D565EB", "0ac9276972d565eb", "123"]),
            ["0ac9276972d565eb"])
        let suite = "NotifyOnceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // Not an array at all, then an array of mixed junk.
        defaults.set("nonsense", forKey: ArticleNotificationPolicy.onceHistoryKey)
        XCTAssertEqual(ArticleNotificationPolicy.loadHistory(defaults: defaults), [])
        defaults.set(["0ac9276972d565eb", 42, "junk"],
                     forKey: ArticleNotificationPolicy.onceHistoryKey)
        XCTAssertEqual(ArticleNotificationPolicy.loadHistory(defaults: defaults),
                       ["0ac9276972d565eb"])
        // Recording over corrupt history still works.
        ArticleNotificationPolicy.recordHistory(
            fingerprints: ["aaaaaaaaaaaaaaaa"], defaults: defaults)
        XCTAssertEqual(ArticleNotificationPolicy.loadHistory(defaults: defaults),
                       ["0ac9276972d565eb", "aaaaaaaaaaaaaaaa"])
    }

    func testDefaultOffAndStableKeys() {
        let suite = "NotifyOnceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(ArticleNotifier.notifyOnceEnabled(defaults: defaults))
        XCTAssertEqual(ArticleNotificationPolicy.onceKey, "notifyNewArticlesOnce")
        XCTAssertEqual(ArticleNotificationPolicy.onceHistoryKey,
                       "notifyNewArticlesOnceHistory")
        XCTAssertEqual(ArticleNotificationPolicy.loadHistory(defaults: defaults), [])
    }

    func testCountBasisExcludesMutedAndRuleSuppressed() {
        var muted = candidate("a")
        muted.feedNotificationsEnabled = false
        var suppressed = candidate("b")
        suppressed.suppressedByRule = true
        var read = candidate("c")
        read.isUnread = false
        XCTAssertFalse(ArticleNotificationPolicy.countsTowardNotification(muted))
        XCTAssertFalse(ArticleNotificationPolicy.countsTowardNotification(suppressed))
        // Read on arrival still counts, matching merge's count.
        XCTAssertTrue(ArticleNotificationPolicy.countsTowardNotification(read))
        XCTAssertFalse(ArticleNotificationPolicy.eligible(read))
    }
}
