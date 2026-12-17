// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import XCTest

/// Duplicate-title collapse (desktop Python PR #159 parity): an
/// opt-in, display-time filter that collapses rows sharing a
/// normalized title down to the newest copy. Mirrors the Python
/// test cases in tests/test_duplicate_title_collapse.py, run
/// against the pure values form so no SwiftData context is
/// needed. Dates are seconds since a fixed reference; nil is an
/// undated article, treated as the oldest.
final class TitleCollapseTests: XCTestCase {

    private func values(id: String, title: String, read: Bool = false,
                        date: TimeInterval? = nil) -> ArticleSortValues {
        ArticleSortValues(id: id, title: title, feedTitle: "", author: "",
                          isRead: read, date: date.map { Date(timeIntervalSince1970: $0) })
    }

    private func collapsedIDs(_ items: [ArticleSortValues]) -> [String] {
        ArticleTitleCollapse.collapsed(items).map(\.id)
    }

    func testKeepsNewestOfADuplicateGroup() {
        let out = collapsedIDs([
            values(id: "old", title: "Same Story", date: 100),
            values(id: "new", title: "Same Story", date: 300),
            values(id: "mid", title: "Same Story", date: 200),
        ])
        XCTAssertEqual(out, ["new"])
    }

    func testPreservesInputOrderOfSurvivors() {
        let out = collapsedIDs([
            values(id: "b1", title: "Beta", date: 100),
            values(id: "a1", title: "Alpha", date: 100),
            values(id: "b2", title: "Beta", date: 200),
            values(id: "c1", title: "Gamma", date: 100),
        ])
        XCTAssertEqual(out, ["a1", "b2", "c1"])
    }

    func testTitleComparisonIgnoresCaseAndWhitespace() {
        let out = collapsedIDs([
            values(id: "a", title: "  The   Big Story ", date: 100),
            values(id: "b", title: "the big story", date: 200),
            values(id: "c", title: "THE BIG STORY", date: 300),
        ])
        XCTAssertEqual(out, ["c"])
        XCTAssertEqual(ArticleTitleCollapse.titleKey("  The   Big Story "), "the big story")
        XCTAssertEqual(ArticleTitleCollapse.titleKey(""), "")
        XCTAssertEqual(ArticleTitleCollapse.titleKey("   "), "")
    }

    func testUntitledArticlesAreNeverGrouped() {
        let out = collapsedIDs([
            values(id: "a", title: "", date: 100),
            values(id: "b", title: "", date: 300),
            values(id: "c", title: "   ", date: 200),
        ])
        XCTAssertEqual(out, ["a", "b", "c"])
    }

    func testDistinctTitlesAreUntouched() {
        let out = collapsedIDs([
            values(id: "a", title: "One", date: 100),
            values(id: "b", title: "Two", date: 200),
            values(id: "c", title: "Three", date: 300),
        ])
        XCTAssertEqual(out, ["a", "b", "c"])
    }

    func testEqualTimestampsBreakTheTieStably() {
        let forward = collapsedIDs([
            values(id: "a", title: "Same", date: 100),
            values(id: "b", title: "Same", date: 100),
        ])
        let reverse = collapsedIDs([
            values(id: "b", title: "Same", date: 100),
            values(id: "a", title: "Same", date: 100),
        ])
        XCTAssertEqual(forward, ["b"])
        XCTAssertEqual(reverse, ["b"])
    }

    func testReadStateDoesNotDecideTheSurvivor() {
        let out = collapsedIDs([
            values(id: "old", title: "Same", date: 100),
            values(id: "new", title: "Same", read: true, date: 300),
        ])
        XCTAssertEqual(out, ["new"])
    }

    func testMissingTimestampIsTreatedAsOldest() {
        let out = collapsedIDs([
            values(id: "nodate", title: "Same"),
            values(id: "dated", title: "Same", date: 100),
        ])
        XCTAssertEqual(out, ["dated"])
        let bothUndated = collapsedIDs([
            values(id: "a", title: "Same"),
            values(id: "b", title: "Same"),
        ])
        XCTAssertEqual(bothUndated, ["b"])
    }

    func testEmptyAndSingleItemLists() {
        XCTAssertEqual(collapsedIDs([]), [])
        XCTAssertEqual(collapsedIDs([values(id: "a", title: "One")]), ["a"])
    }

    func testStorageKeyIsStable() {
        // The UserDefaults key the Settings toggle and the article
        // list both read; renaming it would silently reset the
        // setting to off for existing users.
        XCTAssertEqual(ArticleTitleCollapse.storageKey, "collapseDuplicateTitles")
    }
}
