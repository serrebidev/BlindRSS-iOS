// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import XCTest

/// Full-text audit regressions (tracking repo serrebi/BlindRSS issues
/// #60-#63). These mirror tools/offline-tests/main.swift, which runs the
/// same assertions with swiftc on machines without Xcode; the fixtures
/// live in tools/fixtures/. VoiceOver navigation itself is device-only
/// and is NOT covered here (see issue #62).
final class FullTextAuditTests: XCTestCase {
    private let aaURL = "https://www.androidauthority.com/oneplus-bootloader-unlocking-restriction-coloros-16-3587810/"
    private let aaHTML = """
        <article><p>OnePlus is placing additional restrictions on bootloader unlocking. \
        Applicants must request permission to unlock a device, and OnePlus limits how \
        often they can send a request.</p>\
        <div class="e_Hb e_bD"><div class="e_Hb e_hc">\
        <img alt="OnePlus comparison chart" src="/comparison.png">\
        <p><strong>Don’t want to miss the best from <em>Android Authority</em>?</strong></p>\
        <ul><li>Set us as a <strong><a href="/x/">p</a><a href="/x/">referred</a>\
        <a href="/x/">&nbsp;source in Google Search</a></strong> to support us and make sure \
        you never miss our latest exclusive reports, expert analysis, and much more.</li></ul></div></div>\
        <p>The rule applies to users in China with ColorOS 16. OnePlus also says unlocking \
        does not void the warranty if users can restore the original firmware. \
        Google Search is unrelated to these new rules.</p></article>
        """

    private func assertPromoClean(_ body: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(body.contains("want to miss the best"), file: file, line: line)
        XCTAssertFalse(body.contains("latest exclusive reports"), file: file, line: line)
        XCTAssertTrue(body.contains("OnePlus is placing additional restrictions"), file: file, line: line)
        XCTAssertTrue(body.contains("Google Search is unrelated"), file: file, line: line)
    }

    func testPromoRemovedFromArticleBlocks() {
        assertPromoClean(HTMLText.articleBlocks(fromPage: aaHTML, url: aaURL).map(\.text).joined(separator: "\n"))
    }

    func testPromoRemovedFromPlainText() {
        assertPromoClean(HTMLText.plainText(from: aaHTML))
    }

    func testPromoRemovedFromProxyTextHostScoped() {
        let text = "OnePlus is placing additional restrictions.\nDon’t want to miss the best from Android Authority?\n- Set us as a preferred source in Google Search to support us and make sure you never miss our latest exclusive reports, expert analysis, and much more.\nGoogle Search is unrelated."
        assertPromoClean(HTMLText.stripAndroidAuthorityPromoText(text, url: aaURL))
        XCTAssertEqual(HTMLText.stripAndroidAuthorityPromoText(text, url: "https://example.com/story"), text)
    }

    // MARK: Issue #61 - candidate selection

    func testCompleteShortStoryIsAccepted() {
        let blocks = HTMLText.articleBlocks(fromPage: """
            <article><p>The council voted on Tuesday night. The old bridge will reopen in June, ending two years of detours for drivers across the river.</p></article>
            """, url: "https://example.com/bridge")
        XCTAssertLessThan(blocks.reduce(0) { $0 + $1.text.count }, 200)
        XCTAssertTrue(HTMLText.isCompleteCandidate(blocks, feedText: "The council voted on Tuesday night."))
    }

    func testLongPartialMinifluxDoesNotBeatCompletePublisher() {
        // The fixture pair lives in tools/fixtures (miniflux_partial.html /
        // publisher_full.html) and is asserted end-to-end by the offline
        // harness; here the scoring rule itself is pinned with blocks.
        let feed = "The harbour ferry will return to full service next month."
        let partial = [
            ReaderBlock(isHeading: false, text: String(repeating: "The harbour ferry will return to full service next month, the authority said. ", count: 8)),
            ReaderBlock(isHeading: false, text: "Credit: Example News staff photo."),
            ReaderBlock(isHeading: false, text: "Read more: Everything you need to know about the summer ferry schedule."),
            ReaderBlock(isHeading: false, text: "and the waiting crowd"),
        ]
        let complete = [
            ReaderBlock(isHeading: false, text: "The harbour ferry will return to full service next month, the transit authority confirmed on Monday."),
            ReaderBlock(isHeading: false, text: "The authority said a second vessel joins the route in August."),
        ]
        XCTAssertGreaterThan(HTMLText.candidateScore(complete, feedText: feed),
                             HTMLText.candidateScore(partial, feedText: feed))
        XCTAssertEqual(HTMLText.bestCandidate([partial, complete], feedText: feed), complete)
    }

    func testJSONLDOnlyStoryIsExtracted() {
        let html = """
            <html><head><script type="application/ld+json">{"@type":"NewsArticle","articleBody":"The main library reopens on Saturday after a year of repairs. Staff said every floor is accessible again, and the reading room has doubled in size for visitors."}</script></head>
            <body><div><p>Menu</p><p>Search the site</p></div></body></html>
            """
        let blocks = HTMLText.articleBlocks(fromPage: html, url: "https://example.com/library")
        XCTAssertTrue(blocks.map(\.text).joined(separator: " ").contains("main library reopens on Saturday"))
        XCTAssertTrue(HTMLText.isCompleteCandidate(blocks, feedText: "The main library reopens on Saturday."))
    }

    func testLonePromoHeadingIsKept() {
        XCTAssertTrue(HTMLText.plainText(from: "<p>Don’t want to miss the best from Android Authority?</p>")
            .contains("want to miss the best"))
    }
}
