// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftData
import XCTest

/// Issue #14 (persisted article sorting) and issue #13 (target
/// language automatic translation): the pure sorting order, its
/// persistence decoding, the translation cache key and eviction,
/// and the never-blank display decision. No view types involved.
final class ReaderPrefsTests: XCTestCase {

    // MARK: Sorting helpers

    private func values(id: String, title: String, feed: String = "", author: String = "",
                        read: Bool = false, date: Date? = nil) -> ArticleSortValues {
        ArticleSortValues(id: id, title: title, feedTitle: feed, author: author,
                          isRead: read, date: date)
    }

    private func sortedIDs(_ items: [ArticleSortValues], _ preference: ArticleSortPreference) -> [String] {
        ArticleSorting.sorted(items, preference: preference).map(\.id)
    }

    private let day = Date(timeIntervalSince1970: 86_400)

    // MARK: Sorting: every field, both directions

    func testDateDescendingIsTheDefaultNewestFirst() {
        let items = [values(id: "old", title: "B", date: day),
                     values(id: "new", title: "A", date: day + 100),
                     values(id: "mid", title: "C", date: day + 50)]
        XCTAssertEqual(sortedIDs(items, .defaultPreference), ["new", "mid", "old"])
        XCTAssertEqual(ArticleSortPreference.defaultPreference.spokenLabel, "Sorted by date, descending.")
    }

    func testDateAscending() {
        let items = [values(id: "new", title: "A", date: day + 100),
                     values(id: "old", title: "B", date: day)]
        XCTAssertEqual(sortedIDs(items, ArticleSortPreference(field: .date, direction: .ascending)),
                       ["old", "new"])
    }

    func testTitleBothDirections() {
        let items = [values(id: "1", title: "banana"),
                     values(id: "2", title: "Apple"),
                     values(id: "3", title: "cherry")]
        XCTAssertEqual(sortedIDs(items, ArticleSortPreference(field: .title, direction: .ascending)),
                       ["2", "1", "3"])
        XCTAssertEqual(sortedIDs(items, ArticleSortPreference(field: .title, direction: .descending)),
                       ["3", "1", "2"])
    }

    func testFeedBothDirections() {
        let items = [values(id: "1", title: "A", feed: "Zeta"),
                     values(id: "2", title: "B", feed: "alpha"),
                     values(id: "3", title: "C", feed: "")]
        XCTAssertEqual(sortedIDs(items, ArticleSortPreference(field: .feed, direction: .ascending)),
                       ["3", "2", "1"])
        XCTAssertEqual(sortedIDs(items, ArticleSortPreference(field: .feed, direction: .descending)),
                       ["1", "2", "3"])
    }

    func testAuthorBothDirections() {
        let items = [values(id: "1", title: "A", author: "Smith"),
                     values(id: "2", title: "B", author: "adams"),
                     values(id: "3", title: "C", author: "")]
        XCTAssertEqual(sortedIDs(items, ArticleSortPreference(field: .author, direction: .ascending)),
                       ["3", "2", "1"])
        XCTAssertEqual(sortedIDs(items, ArticleSortPreference(field: .author, direction: .descending)),
                       ["1", "2", "3"])
    }

    func testStatusAscendingPutsUnreadFirst() {
        let items = [values(id: "r", title: "A", read: true),
                     values(id: "u", title: "B", read: false)]
        XCTAssertEqual(sortedIDs(items, ArticleSortPreference(field: .status, direction: .ascending)),
                       ["u", "r"])
        XCTAssertEqual(sortedIDs(items, ArticleSortPreference(field: .status, direction: .descending)),
                       ["r", "u"])
    }

    func testNilDatesSortAsOldest() {
        let items = [values(id: "none", title: "A", date: nil),
                     values(id: "dated", title: "B", date: day)]
        XCTAssertEqual(sortedIDs(items, .defaultPreference), ["dated", "none"])
        XCTAssertEqual(sortedIDs(items, ArticleSortPreference(field: .date, direction: .ascending)),
                       ["none", "dated"])
    }

    // MARK: Sorting: deterministic tie-break

    func testEqualPrimaryValuesBreakByDateThenTitleThenID() {
        // Same author: newest date first, then title A to Z, then id.
        let items = [values(id: "b", title: "Same", author: "Jo", date: day),
                     values(id: "a", title: "Same", author: "Jo", date: day),
                     values(id: "c", title: "Alpha", author: "Jo", date: day),
                     values(id: "d", title: "Zulu", author: "Jo", date: day + 100)]
        XCTAssertEqual(sortedIDs(items, ArticleSortPreference(field: .author, direction: .ascending)),
                       ["d", "c", "a", "b"])
    }

    func testEqualDatesBreakByTitleThenID() {
        let items = [values(id: "2", title: "beta", date: day),
                     values(id: "1", title: "alpha", date: day),
                     values(id: "3", title: "alpha", date: day)]
        XCTAssertEqual(sortedIDs(items, .defaultPreference), ["1", "3", "2"])
    }

    func testSortIsTotalAndStableRegardlessOfInputOrder() {
        let items = [values(id: "1", title: "One", feed: "F", date: day),
                     values(id: "2", title: "Two", feed: "F", date: day),
                     values(id: "3", title: "Three", feed: "F", date: day + 5)]
        let preference = ArticleSortPreference(field: .feed, direction: .ascending)
        XCTAssertEqual(sortedIDs(items, preference), sortedIDs(Array(items.reversed()), preference))
    }

    func testArticleSortingAppliesToArticles() {
        let feed = Feed(id: "feed-1", url: "https://x.example/feed", title: "Daily")
        let older = Article(id: "a1", title: "Older", url: "", content: "", date: day, feed: feed)
        let newer = Article(id: "a2", title: "Newer", url: "", content: "", date: day + 10, feed: feed)
        let sorted = ArticleSorting.sorted([older, newer], preference: .defaultPreference)
        XCTAssertEqual(sorted.map(\.id), ["a2", "a1"])
        XCTAssertEqual(newer.sortValues.feedTitle, "Daily")
    }

    // MARK: Sorting: the article path reads lazily (issue #25)

    /// The article sort now reads only the primary field up front and
    /// lifts full values only for articles tied on it. That staged
    /// order must be identical to the values sort on the same data,
    /// for every field and direction, however the ties fall.
    func testArticleSortingMatchesValuesSortOnTiedData() {
        let feeds = [Feed(id: "f1", url: "https://x.example/1", title: "Zeta"),
                     Feed(id: "f2", url: "https://x.example/2", title: "alpha"),
                     Feed(id: "f3", url: "https://x.example/3", title: "")]
        // Heavy ties on every field: three dates (one nil), three
        // titles, two authors, both read states, repeated feeds.
        var articles: [Article] = []
        for index in 0..<60 {
            let date: Date? = index % 5 == 4 ? nil : day + TimeInterval((index % 3) * 100)
            articles.append(Article(id: "a\(index)",
                                    title: ["Same", "alpha", "Beta"][index % 3],
                                    url: "", content: "",
                                    date: date,
                                    author: ["Jo", "adams"][index % 2],
                                    isRead: index % 2 == 0,
                                    feed: feeds[index % 3]))
        }
        let valueCopies = articles.map(\.sortValues)
        for field in ArticleSortField.allCases {
            for direction in ArticleSortDirection.allCases {
                let preference = ArticleSortPreference(field: field, direction: direction)
                XCTAssertEqual(ArticleSorting.sorted(articles, preference: preference).map(\.id),
                               ArticleSorting.sorted(valueCopies, preference: preference).map(\.id),
                               "article sort diverged from values sort for \(field) \(direction)")
                XCTAssertEqual(ArticleSorting.sorted(Array(articles.reversed()), preference: preference).map(\.id),
                               ArticleSorting.sorted(valueCopies, preference: preference).map(\.id),
                               "article sort is input-order dependent for \(field) \(direction)")
            }
        }
    }

    /// The reported shape (issue #25): a large Miniflux unread backlog
    /// under the default date sort, where almost every date is unique
    /// and no tie-break field should be needed to order the list.
    func testArticleSortingScalesToALargeBacklog() {
        var articles: [Article] = []
        for index in 0..<3000 {
            articles.append(Article(id: "miniflux:\(index)", title: "Story \(index)",
                                    url: "", content: "",
                                    date: day + TimeInterval(index), isRead: false))
        }
        let shuffled = Array(articles.reversed())
        let sorted = ArticleSorting.sorted(shuffled, preference: .defaultPreference)
        XCTAssertEqual(sorted.count, 3000)
        XCTAssertEqual(sorted.first?.id, "miniflux:2999")
        XCTAssertEqual(sorted.last?.id, "miniflux:0")
        XCTAssertEqual(sorted.map(\.id),
                       ArticleSorting.sorted(shuffled.map(\.sortValues),
                                             preference: .defaultPreference).map(\.id))
    }

    // MARK: Feed list summary

    @MainActor
    func testLibrarySummaryCountsAndCategories() async throws {
        let container = try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let feed = Feed(id: "f1", url: "https://x.example/feed", title: "Daily")
        let quiet = Feed(id: "f2", url: "https://y.example/feed", title: "Quiet")
        context.insert(feed)
        context.insert(quiet)
        for index in 0..<5 {
            let article = Article(id: "a\(index)", title: "T", url: "", content: "",
                                  isRead: index >= 3, isFavorite: index == 4)
            context.insert(article)
            article.feed = feed
            if index == 0 { article.movedCategory = "Moved" }
            if index == 4 { article.labels = ["Label A", "Label B"] }
        }
        try context.save()

        let summary = await LibrarySummary.load(from: container)
        XCTAssertEqual(summary.unread, 3)
        XCTAssertEqual(summary.favorites, 1)
        XCTAssertEqual(summary.unreadByFeed[feed.persistentModelID], 3)
        XCTAssertNil(summary.unreadByFeed[quiet.persistentModelID])
        XCTAssertEqual(summary.articleCategories, ["Moved", "Label A", "Label B"])
    }

    /// Feeds and articles deleted while the scan runs must not trap it.
    @MainActor
    func testLibrarySummarySurvivesConcurrentDeletes() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "summary-\(UUID().uuidString).store")
        let container = try ModelContainer(for: Feed.self, Article.self, Chapter.self,
                                           configurations: ModelConfiguration(url: url))
        let context = container.mainContext
        var feeds: [Feed] = []
        for index in 0..<40 {
            let feed = Feed(id: "f\(index)", url: "https://x.example/\(index)", title: "F")
            context.insert(feed)
            feeds.append(feed)
            for item in 0..<100 {
                let article = Article(id: "\(index)-\(item)", title: "T", url: "", content: "body")
                context.insert(article)
                article.feed = feed
            }
        }
        try context.save()

        let scans = Task.detached {
            for _ in 0..<40 { _ = await LibrarySummary.load(from: container) }
        }
        for feed in feeds {
            context.delete(feed)
            try context.save()
            try await Task.sleep(for: .milliseconds(20))
        }
        await scans.value
        let summary = await LibrarySummary.load(from: container)
        XCTAssertEqual(summary.unread, 0)
    }

    // MARK: Sorting: persistence decoding

    func testPreferenceDefaultsWhenNothingStored() {
        let suite = UserDefaults(suiteName: "ReaderPrefsTests.\(UUID().uuidString)")!
        XCTAssertEqual(ArticleSortPreference.load(from: suite), .defaultPreference)
    }

    func testPreferenceRoundTripsThroughUserDefaults() {
        let suite = UserDefaults(suiteName: "ReaderPrefsTests.\(UUID().uuidString)")!
        ArticleSortPreference(field: .title, direction: .ascending).save(to: suite)
        XCTAssertEqual(ArticleSortPreference.load(from: suite),
                       ArticleSortPreference(field: .title, direction: .ascending))
    }

    func testPreferenceDecodingFallsBackOnGarbage() {
        XCTAssertEqual(ArticleSortPreference(storedField: "bogus", storedDirection: "sideways"),
                       .defaultPreference)
        XCTAssertEqual(ArticleSortPreference(storedField: nil, storedDirection: nil), .defaultPreference)
        XCTAssertEqual(ArticleSortPreference.decode(nil), .defaultPreference)
        XCTAssertEqual(ArticleSortPreference.decode(Data("not json".utf8)), .defaultPreference)
        XCTAssertEqual(ArticleSortPreference.decode(Data("{}".utf8)), .defaultPreference)
    }

    func testPreferenceJSONRoundTrip() throws {
        let preference = ArticleSortPreference(field: .author, direction: .ascending)
        let data = try XCTUnwrap(preference.encoded())
        XCTAssertEqual(ArticleSortPreference.decode(data), preference)
    }

    func testEveryFieldAndDirectionHasSpokenLabels() {
        for field in ArticleSortField.allCases {
            XCTAssertFalse(field.title.isEmpty, "\(field) needs a spoken title")
            let spoken = ArticleSortPreference(field: field, direction: .ascending).spokenLabel
            XCTAssertTrue(spoken.hasSuffix(", ascending."), spoken)
        }
        for direction in ArticleSortDirection.allCases {
            XCTAssertFalse(direction.title.isEmpty)
        }
    }

    // MARK: Translation target language

    func testTargetCodeNormalization() {
        XCTAssertEqual(TranslationTarget.normalizedCode(" ES "), "es")
        XCTAssertEqual(TranslationTarget.normalizedCode("pt-br"), "pt-BR")
        XCTAssertEqual(TranslationTarget.normalizedCode("zh-CN"), "zh-CN")
        XCTAssertNil(TranslationTarget.normalizedCode(""))
        XCTAssertNil(TranslationTarget.normalizedCode(nil))
        XCTAssertNil(TranslationTarget.normalizedCode("e"))
        XCTAssertNil(TranslationTarget.normalizedCode("english-language"))
        XCTAssertNil(TranslationTarget.normalizedCode("en--US"))
        XCTAssertNil(TranslationTarget.normalizedCode("en US"))
    }

    func testTargetResolutionFallsBackToDeviceThenEnglish() {
        XCTAssertEqual(TranslationTarget.resolvedCode(stored: "fr", deviceLanguageCode: "de"), "fr")
        XCTAssertEqual(TranslationTarget.resolvedCode(stored: "garbage code!", deviceLanguageCode: "de"), "de")
        XCTAssertEqual(TranslationTarget.resolvedCode(stored: nil, deviceLanguageCode: "de"), "de")
        XCTAssertEqual(TranslationTarget.resolvedCode(stored: nil, deviceLanguageCode: nil), "en")
        XCTAssertEqual(TranslationTarget.defaultCode(deviceLanguageCode: "es"), "es")
        XCTAssertEqual(TranslationTarget.defaultCode(deviceLanguageCode: "xx"), "en")
    }

    func testPickerOptionsIncludeDeviceAndStoredLanguages() {
        let options = TranslationTarget.options(stored: "tlh", deviceLanguageCode: "cy",
                                                in: Locale(identifier: "en_US"))
        XCTAssertTrue(options.contains("es"))
        XCTAssertTrue(options.contains("cy"), "device language must be pickable: \(options)")
        XCTAssertTrue(options.contains("tlh"), "stored language must stay pickable: \(options)")
        XCTAssertEqual(Set(options).count, options.count, "no duplicate codes")
    }

    func testLocalizedLanguageNames() {
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(TranslationTarget.localizedName(forCode: "en", in: english), "English")
        XCTAssertEqual(TranslationTarget.localizedName(forCode: "es", in: english), "Spanish")
        XCTAssertEqual(TranslationTarget.localizedName(forCode: "fr", in: english), "French")
        XCTAssertFalse(TranslationTarget.localizedName(forCode: "qq", in: english).isEmpty)
    }

    func testAlreadyInTargetComparesBaseLanguages() {
        XCTAssertTrue(TranslationTarget.isAlreadyInTarget(detectedCode: "en", target: "en"))
        XCTAssertTrue(TranslationTarget.isAlreadyInTarget(detectedCode: "zh-Hans", target: "zh-CN"))
        XCTAssertFalse(TranslationTarget.isAlreadyInTarget(detectedCode: "es", target: "en"))
        XCTAssertFalse(TranslationTarget.isAlreadyInTarget(detectedCode: nil, target: "en"))
    }

    // MARK: Translation decision and failure fallback

    func testShouldTranslateDecision() {
        func decide(auto: Bool = true, showing: Bool = false, done: Bool = false,
                    translating: Bool = false, content: Bool = true, same: Bool = false) -> Bool {
            ArticleTranslationDecision.shouldTranslate(autoTranslateEnabled: auto,
                                                       alreadyShowing: showing,
                                                       alreadyTranslated: done,
                                                       isTranslating: translating,
                                                       hasContent: content,
                                                       alreadyInTarget: same)
        }
        XCTAssertTrue(decide())
        XCTAssertFalse(decide(auto: false), "opt-in off means no automatic translation")
        XCTAssertFalse(decide(showing: true))
        XCTAssertFalse(decide(done: true))
        XCTAssertFalse(decide(translating: true))
        XCTAssertFalse(decide(content: false))
        XCTAssertFalse(decide(same: true), "already in the target language: stay original")
    }

    func testDisplayFallsBackToOriginalAndNeverBlank() {
        let original = ["Hello.", "World."]
        XCTAssertEqual(ArticleTranslationDecision.displayTexts(original: original, translated: nil, showTranslation: true), original)
        XCTAssertEqual(ArticleTranslationDecision.displayTexts(original: original, translated: [], showTranslation: true), original)
        XCTAssertEqual(ArticleTranslationDecision.displayTexts(original: original, translated: ["Hola."], showTranslation: false), original)
        XCTAssertEqual(ArticleTranslationDecision.displayTexts(original: original, translated: ["Hola.", "Mundo."], showTranslation: true), ["Hola.", "Mundo."])
    }

    func testFailureAndSuccessMessagesNameTheLanguage() {
        XCTAssertEqual(ArticleTranslationDecision.failureMessage(targetName: "Spanish"),
                       "Translation into Spanish failed. Showing the original article.")
        XCTAssertEqual(ArticleTranslationDecision.successMessage(targetName: "Spanish"),
                       "Showing the translation into Spanish.")
        XCTAssertTrue(ArticleTranslationDecision.alreadyInTargetMessage(targetName: "English").contains("already in English"))
    }

    // MARK: Translation cache

    private func suiteDefaults() -> UserDefaults {
        UserDefaults(suiteName: "ReaderPrefsTests.\(UUID().uuidString)")!
    }

    func testCacheKeyDependsOnContentAndTargetOnly() {
        let key = TranslationCache.cacheKey(content: "Hello world.", target: "es")
        XCTAssertEqual(key, TranslationCache.cacheKey(content: "Hello world.", target: "ES"))
        XCTAssertNotEqual(key, TranslationCache.cacheKey(content: "Hello world!", target: "es"))
        XCTAssertNotEqual(key, TranslationCache.cacheKey(content: "Hello world.", target: "fr"))
        XCTAssertEqual(TranslationCache.contentHash("Hello world.").count, 64)
        XCTAssertFalse(key.contains("Hello"))
    }

    func testCacheHitMissAndInvalidation() {
        let cache = TranslationCache(defaults: suiteDefaults(), maxEntries: 10)
        XCTAssertNil(cache.translatedBlocks(forContent: "Hello.", target: "es"))
        cache.store(translated: ["Hola."], forContent: "Hello.", target: "es")
        XCTAssertEqual(cache.translatedBlocks(forContent: "Hello.", target: "es"), ["Hola."])
        // Changed content or a different target is never a hit.
        XCTAssertNil(cache.translatedBlocks(forContent: "Hello again.", target: "es"))
        XCTAssertNil(cache.translatedBlocks(forContent: "Hello.", target: "fr"))
        // Empty results are never stored.
        cache.store(translated: [], forContent: "Empty.", target: "es")
        XCTAssertNil(cache.translatedBlocks(forContent: "Empty.", target: "es"))
    }

    func testCacheEvictsLeastRecentlyUsedBeyondTheCap() {
        let cache = TranslationCache(defaults: suiteDefaults(), maxEntries: 3)
        cache.store(translated: ["1"], forContent: "one", target: "es")
        cache.store(translated: ["2"], forContent: "two", target: "es")
        cache.store(translated: ["3"], forContent: "three", target: "es")
        // Touching "one" makes "two" the least recently used.
        XCTAssertEqual(cache.translatedBlocks(forContent: "one", target: "es"), ["1"])
        cache.store(translated: ["4"], forContent: "four", target: "es")
        XCTAssertEqual(cache.entryCount, 3)
        XCTAssertNil(cache.translatedBlocks(forContent: "two", target: "es"))
        XCTAssertEqual(cache.translatedBlocks(forContent: "one", target: "es"), ["1"])
        XCTAssertEqual(cache.translatedBlocks(forContent: "four", target: "es"), ["4"])
    }

    func testCachePersistsAcrossInstances() {
        let defaults = suiteDefaults()
        TranslationCache(defaults: defaults, maxEntries: 10)
            .store(translated: ["Bonjour."], forContent: "Hello.", target: "fr")
        let reloaded = TranslationCache(defaults: defaults, maxEntries: 10)
        XCTAssertEqual(reloaded.translatedBlocks(forContent: "Hello.", target: "fr"), ["Bonjour."])
        reloaded.removeAll()
        XCTAssertEqual(TranslationCache(defaults: defaults, maxEntries: 10).entryCount, 0)
    }
}
