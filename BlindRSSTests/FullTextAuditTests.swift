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

    // MARK: Issue #62 - structure and reader settings
    //
    // VoiceOver heading/paragraph navigation over these blocks is
    // device-only and remains to be verified on hardware (no Xcode on
    // the build Mac); these tests pin the block structure the reader
    // navigates. The full fixture pair is asserted by the offline
    // harness against tools/fixtures/structure.html.

    private let structureHTML = """
        <article><h2>Season results</h2>
        <p>The season ended on Sunday with a final round of matches at the community arena in town.</p>
        <ul><li>First item of the season list</li>
        <li>Second item with a <a href="https://example.com/details">details link</a> inside it</li></ul>
        <table><thead><tr><th>Team</th><th>Wins</th><th>Points</th></tr></thead>
        <tbody><tr><td>Falcons</td><td>12</td><td>36</td></tr>
        <tr><td>Bears</td><td>9</td><td>27</td></tr></tbody></table>
        <p>The winners received the trophy at the ceremony. <img alt="The trophy on display" src="/trophy.png"></p></article>
        """

    func testTableRowsAndHeadersSurviveFullText() {
        let blocks = HTMLText.articleBlocks(fromPage: structureHTML, url: "https://example.com/results")
        XCTAssertTrue(blocks.contains { $0.isHeading && $0.text.contains("Team") && $0.text.contains("Points") })
        XCTAssertTrue(blocks.contains { $0.text.contains("Falcons") && $0.text.contains("12") && $0.text.contains("36") })
        XCTAssertTrue(blocks.contains { $0.text.contains("Bears") && $0.text.contains("27") })
        XCTAssertTrue(blocks.contains { $0.isHeading && $0.text.contains("Season results") })
    }

    func testFullTextHonoursLinkAndImageSettings() {
        let off = HTMLText.articleBlocks(fromPage: structureHTML, url: "https://example.com/results")
            .map(\.text).joined(separator: "\n")
        XCTAssertFalse(off.contains("example.com/details"))
        XCTAssertFalse(off.contains("trophy on display"))
        UserDefaults.standard.set(true, forKey: "reader.links")
        UserDefaults.standard.set(true, forKey: "reader.altText")
        defer {
            UserDefaults.standard.set(false, forKey: "reader.links")
            UserDefaults.standard.set(false, forKey: "reader.altText")
        }
        let on = HTMLText.articleBlocks(fromPage: structureHTML, url: "https://example.com/results")
            .map(\.text).joined(separator: "\n")
        XCTAssertTrue(on.contains("(https://example.com/details)"))
        XCTAssertTrue(on.contains("[Image: The trophy on display]"))
    }

    // MARK: Issue #63 - WAF gates, deadline, recovery URL protection

    func testAWSWAFChallengesAreGated() {
        let jsChallenge = """
            <script>AwsWafIntegration.getToken();</script>
            <div id="challenge-container">Please wait while we verify you are not a robot.</div>
            """
        let captcha = """
            <script src="https://b.captcha.awswaf.com/b/captcha.js"></script>
            <script>window.gokuProps = {};</script>
            <div class="challenge-container">Type the characters you see in the image to continue.</div>
            """
        XCTAssertTrue(FetchFallbacks.looksGated(jsChallenge))
        XCTAssertTrue(FetchFallbacks.looksGated(captcha))
        XCTAssertFalse(FetchFallbacks.looksGated(
            "<article><p>Amazon announced new AWS WAF rules on Tuesday for customers.</p></article>"))
    }

    func testRecoveryURLProtection() {
        XCTAssertEqual(RecoveryPolicy.sanitizedURL("https://example.com/story?utm=1&token=x#top"),
                       "https://example.com/story")
        XCTAssertNil(RecoveryPolicy.sanitizedURL("https://192.168.1.10/story?x=1"))
        XCTAssertNil(RecoveryPolicy.sanitizedURL("http://localhost/story"))
        XCTAssertNil(RecoveryPolicy.sanitizedURL("https://printer.local/story"))
        // Embedded credentials are the reader's, not a recovery service's.
        XCTAssertEqual(RecoveryPolicy.sanitizedURL("https://reader:hunter2@example.com:8443/story?x=1#top"),
                       "https://example.com:8443/story")
        XCTAssertEqual(RecoveryPolicy.sanitizedURL("https://reader@example.com/story"),
                       "https://example.com/story")
        XCTAssertNotNil(RecoveryPolicy.sanitizedURL("https://example.com./story"))
        // A trailing dot is the same host, and a single label or an
        // address spelling is never a public name.
        for bad in ["http://localhost./story", "https://printer.local./story",
                    "http://app.localhost/story", "http://nas/story",
                    "http://nas./story", "https://1.2.3.999/story",
                    "https://2130706433/story"] {
            XCTAssertNil(RecoveryPolicy.sanitizedURL(bad), bad)
        }
    }

    func testLargeChallengePageIsStillGated() {
        let padding = "<script>" + String(repeating: "var x = 1; ", count: 8_000) + "</script>"
        let challenge = "<html><head>" + padding + "</head><body>"
            + "<script>AwsWafIntegration.getToken();</script>"
            + "<div id=\"challenge-container\">Please wait while we verify you are not a robot.</div>"
            + "</body></html>"
        XCTAssertGreaterThan(challenge.utf8.count, 60_000)
        XCTAssertTrue(FetchFallbacks.looksGated(challenge))
        // The same security machinery on a page with a real story to
        // read is not a gate.
        let story = String(repeating: "<p>The council voted on Tuesday to rebuild the harbour "
                           + "wall after the winter storms, and work begins in the spring.</p>\n",
                           count: 40)
        let article = "<html><head>" + padding + "<script>AwsWafIntegration.getToken();</script>"
            + "</head><body><article>" + story + "</article></body></html>"
        XCTAssertGreaterThan(article.utf8.count, 60_000)
        XCTAssertFalse(FetchFallbacks.looksGated(article))
    }

    func testSharedDeadline() {
        XCTAssertTrue(FullTextDeadline(limit: 5, start: Date(timeIntervalSinceNow: -10)).isExpired)
        XCTAssertFalse(FullTextDeadline(limit: 90).isExpired)
        XCTAssertLessThanOrEqual(FullTextDeadline.paginationLimit, 5)
    }

    // When recovery is unavailable or fails, fetchFullText throws and the
    // reader keeps showing the feed body (ArticleReaderView bodyBlocks
    // falls back to the feed blocks; FullTextCache.prefetch caches the
    // feed text on notLonger). That preservation is a wiring property of
    // Downloads/ArticleReaderView and is covered by the offline harness
    // policy checks plus code review, not by a network test here.

    func testLonePromoHeadingIsKept() {
        XCTAssertTrue(HTMLText.plainText(from: "<p>Don’t want to miss the best from Android Authority?</p>")
            .contains("want to miss the best"))
    }
}
