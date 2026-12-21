// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftUI
import UIKit
import XCTest

/// Full-text audit regressions (tracking repo serrebi/BlindRSS issues
/// #60-#63). These mirror tools/offline-tests/main.swift, which runs the
/// same assertions with swiftc on machines without Xcode; the fixtures
/// live in tools/fixtures/. The reader's accessibility hierarchy is
/// checked below by hosting ReaderBlocksView (the view the reader
/// renders its body with) and walking the UIKit accessibility tree
/// SwiftUI produces; actual VoiceOver speech and gestures remain a
/// device check (issue #62).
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
    // MARK: Issue #62 - the reader's accessibility hierarchy
    //
    // ReaderBlocksView is what ArticleReaderView renders the article body
    // with. Hosted in a window, SwiftUI builds the same UIKit accessibility
    // elements VoiceOver navigates; these tests walk them. If the runner
    // cannot materialize them at all, the hierarchy tests skip (they are
    // never silently green) and the pure trait mapping test still runs.

    func testBlockAccessibilityTraitsMapping() {
        let blocks = HTMLText.articleBlocks(fromPage: structureHTML, url: "https://example.com/results")
        XCTAssertFalse(blocks.isEmpty)
        for block in blocks {
            XCTAssertEqual(block.accessibilityTraits.contains(.isHeader), block.isHeading, block.text)
        }
        XCTAssertEqual(ReaderBlock(isHeading: true, text: "Heading").accessibilityTraits, .isHeader)
        XCTAssertEqual(ReaderBlock(isHeading: false, text: "Paragraph.").accessibilityTraits, [])
    }

    @MainActor
    func testReaderHierarchyHeadingsParagraphsListsAndTables() throws {
        let blocks = HTMLText.articleBlocks(fromPage: structureHTML, url: "https://example.com/results")
        let nodes = try renderedReaderElements(blocks)
        // One element per block, in document order: nothing combined or
        // swallowed, nothing added.
        XCTAssertEqual(nodes.map(\.label), blocks.map(\.text))
        XCTAssertEqual(nodes.filter(\.isHeader).map(\.label), blocks.filter(\.isHeading).map(\.text))
        // The h2 is a heading for the Headings rotor.
        XCTAssertTrue(nodes.contains { $0.isHeader && $0.label == "Season results" })
        // The paragraph is its own plain element.
        let paragraph = try XCTUnwrap(nodes.first { $0.label.contains("The season ended on Sunday") })
        XCTAssertFalse(paragraph.isHeader)
        XCTAssertFalse(paragraph.label.contains("Season results"))
        // Each list item is its own element.
        let first = nodes.filter { $0.label.contains("First item of the season list") }
        let second = nodes.filter { $0.label.contains("Second item with a details link inside it") }
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 1)
        XCTAssertFalse(first[0].label.contains("Second item"))
        XCTAssertFalse(first[0].isHeader)
        // Table: the header row is a heading, each data row a plain
        // element keeping its cells together.
        let header = try XCTUnwrap(nodes.first { $0.label.contains("Team") && $0.label.contains("Points") })
        XCTAssertTrue(header.isHeader)
        let falcons = try XCTUnwrap(nodes.first { $0.label.contains("Falcons") })
        XCTAssertFalse(falcons.isHeader)
        XCTAssertTrue(falcons.label.contains("12") && falcons.label.contains("36"))
        XCTAssertFalse(falcons.label.contains("Bears"))
        let bears = try XCTUnwrap(nodes.first { $0.label.contains("Bears") })
        XCTAssertFalse(bears.isHeader)
        // Settings off: no link targets or image descriptions are read.
        XCTAssertFalse(nodes.contains { $0.label.contains("example.com/details") })
        XCTAssertFalse(nodes.contains { $0.label.contains("[Image:") })
    }

    @MainActor
    func testReaderHierarchyHonoursLinkImageAndBulletSettings() throws {
        UserDefaults.standard.set(true, forKey: "reader.links")
        UserDefaults.standard.set(true, forKey: "reader.altText")
        UserDefaults.standard.set(true, forKey: "reader.bullets")
        defer {
            UserDefaults.standard.set(false, forKey: "reader.links")
            UserDefaults.standard.set(false, forKey: "reader.altText")
            UserDefaults.standard.set(false, forKey: "reader.bullets")
        }
        let blocks = HTMLText.articleBlocks(fromPage: structureHTML, url: "https://example.com/results")
        let nodes = try renderedReaderElements(blocks)
        XCTAssertEqual(nodes.map(\.label), blocks.map(\.text))
        let link = try XCTUnwrap(nodes.first { $0.label.contains("(https://example.com/details)") })
        XCTAssertTrue(link.label.contains("Second item"))
        XCTAssertFalse(link.isHeader)
        let image = try XCTUnwrap(nodes.first { $0.label.contains("[Image: The trophy on display]") })
        XCTAssertTrue(image.label.contains("The winners received the trophy"))
        XCTAssertTrue(nodes.contains { $0.label.hasPrefix("• First item of the season list") })
        // Headings stay headings with the settings on.
        XCTAssertTrue(nodes.contains { $0.isHeader && $0.label == "Season results" })
    }

    @MainActor
    func testCachedFullTextIsStaleAfterReaderSettingsChange() {
        UserDefaults.standard.set(false, forKey: "reader.links")
        defer { UserDefaults.standard.set(false, forKey: "reader.links") }
        let cache = FullTextCache()
        cache.store([ReaderBlock(isHeading: false, text: "Second item with a details link inside it")], for: "a")
        XCTAssertEqual(cache.blocks(for: "a")?.count, 1)
        // Turning reader.links on makes the cached text stale: the
        // reader and the list fetch again instead of reading old text.
        UserDefaults.standard.set(true, forKey: "reader.links")
        XCTAssertNil(cache.blocks(for: "a"))
        XCTAssertNil(cache.spokenText(for: "a"))
        UserDefaults.standard.set(false, forKey: "reader.links")
        XCTAssertEqual(cache.spokenText(for: "a"), "Second item with a details link inside it")
    }

    // MARK: Issue #60 - the Android Authority fixture, into the reader

    @MainActor
    func testAndroidAuthorityFixtureReaderElements() throws {
        // tools/fixtures/android_authority_promo.html, read from the
        // checkout (the simulator reads host paths).
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("tools/fixtures/android_authority_promo.html")
        let html = try String(contentsOf: fixture, encoding: .utf8)
        // Both bodies the reader shows: the recovered full text, and the
        // feed text it shows first (and keeps when recovery fails).
        let sources: [(String, [ReaderBlock])] = [
            ("full text", HTMLText.articleBlocks(fromPage: html, url: aaURL)),
            ("feed text", HTMLText.blocks(fromPlainText: HTMLText.plainText(from: html))),
        ]
        for (name, blocks) in sources {
            let nodes = try renderedReaderElements(blocks)
            XCTAssertEqual(nodes.map(\.label), blocks.map(\.text), name)
            XCTAssertFalse(nodes.contains { $0.label.contains("want to miss the best") }, name)
            XCTAssertFalse(nodes.contains { $0.label.contains("latest exclusive reports") }, name)
            let lead = nodes.firstIndex { $0.label.contains("OnePlus is placing additional restrictions") }
            let last = nodes.firstIndex { $0.label.contains("Google Search is unrelated") }
            XCTAssertNotNil(lead, name)
            XCTAssertNotNil(last, name)
            if let lead, let last {
                // Two separate paragraph elements, in order.
                XCTAssertLessThan(lead, last, name)
                XCTAssertFalse(nodes[lead].label.contains("Google Search is unrelated"), name)
                XCTAssertFalse(nodes[lead].isHeader, name)
                XCTAssertFalse(nodes[last].isHeader, name)
            }
        }
    }
}

/// One accessibility element as VoiceOver meets it.
private struct ReaderAccessibilityNode {
    let label: String
    let isHeader: Bool
}

/// Hosts the reader body (ReaderBlocksView in the reader's VStack) in a
/// window and returns the accessibility elements SwiftUI builds for it,
/// in VoiceOver order. Throws XCTSkip when the runner builds none at all.
@MainActor
private func renderedReaderElements(_ blocks: [ReaderBlock]) throws -> [ReaderAccessibilityNode] {
    let host = UIHostingController(rootView: VStack(alignment: .leading, spacing: 16) {
        ReaderBlocksView(blocks: blocks)
    }
    .padding()
    .frame(maxWidth: .infinity, alignment: .leading))
    let window: UIWindow
    if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
        window = UIWindow(windowScene: scene)
    } else {
        window = UIWindow(frame: .zero)
    }
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 4000)
    window.rootViewController = host
    window.makeKeyAndVisible()
    host.view.frame = window.bounds
    host.beginAppearanceTransition(true, animated: false)
    host.endAppearanceTransition()
    defer {
        window.isHidden = true
        window.rootViewController = nil
    }
    var nodes: [ReaderAccessibilityNode] = []
    // Layout is synchronous; the bounded run-loop turns only cover a
    // hosting view that defers its first render to the next pass.
    UIAccessibility.post(notification: .layoutChanged, argument: nil)
    for _ in 0..<40 {
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        nodes = []
        var seen = Set<ObjectIdentifier>()
        collectAccessibilityElements(host.view, into: &nodes, seen: &seen, depth: 0)
        if !nodes.isEmpty { break }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    if nodes.isEmpty, !blocks.isEmpty {
        throw XCTSkip("SwiftUI built no accessibility elements on this runner; hierarchy is device-only here.")
    }
    return nodes
}

@MainActor
private func collectAccessibilityElements(_ object: NSObject, into nodes: inout [ReaderAccessibilityNode],
                                          seen: inout Set<ObjectIdentifier>, depth: Int) {
    guard depth < 64, seen.insert(ObjectIdentifier(object)).inserted else { return }
    if object.isAccessibilityElement {
        nodes.append(ReaderAccessibilityNode(label: object.accessibilityLabel ?? "",
                                             isHeader: object.accessibilityTraits.contains(.header)))
        return
    }
    // SwiftUI hangs its elements off the hosting view, but a container
    // can also list children that yield nothing; only stop at a source
    // that actually produced elements, otherwise keep walking the
    // view hierarchy (the first runner attempt returned empty here).
    let before = nodes.count
    if let elements = object.accessibilityElements {
        for case let child as NSObject in elements {
            collectAccessibilityElements(child, into: &nodes, seen: &seen, depth: depth + 1)
        }
        if nodes.count > before { return }
    }
    let count = object.accessibilityElementCount()
    if count > 0, count != NSNotFound {
        for index in 0..<count {
            if let child = object.accessibilityElement(at: index) as? NSObject {
                collectAccessibilityElements(child, into: &nodes, seen: &seen, depth: depth + 1)
            }
        }
        if nodes.count > before { return }
    }
    if let view = object as? UIView {
        for subview in view.subviews where !subview.isHidden {
            collectAccessibilityElements(subview, into: &nodes, seen: &seen, depth: depth + 1)
        }
    }
}


extension FullTextAuditTests {
    func testNPRPodcastFurniturePreservesReportingAndLinks() {
        let html = """
        <p>Reporting before.<br><a href="https://example.org/book">Our book</a><br>
        <em>- Our weekly longform </em><a href="/newsletter">Planet Money newsletter</a></p>
        <p><strong>Follow:</strong><br>- Instagram<br>- TikTok<br>- YouTube<br>- Facebook</p>
        <p>Merch:</p><ul><li>NPR Shop</li></ul>
        <p>See pcm.adswizz.com for information about our collection and use of personal data for sponsorship and to manage your podcast sponsorship preferences.<br>NPR Privacy Policy</p>
        <p>Production credits after.</p>
        """
        let clean = HTMLText.stripNPRBoilerplate(html, url: "https://www.npr.org/nx-s1-6084341")
        XCTAssertTrue(clean.contains("https://example.org/book"))
        XCTAssertTrue(clean.contains("Reporting before.") && clean.contains("Production credits after."))
        for junk in ["newsletter", "Follow:", "Merch:", "Privacy Policy", "adswizz"] {
            XCTAssertFalse(clean.contains(junk), junk)
        }
        XCTAssertEqual(HTMLText.stripNPRBoilerplate(html, url: "https://example.org/story"), html)
    }

    func testThisAmericanLifeBoilerplate() {
        // Episode 904's show notes, shaped exactly as the podcast feed ships
        // them: a subscription pitch as the second paragraph and a
        // transcripts/privacy sign-off as the last one.
        let html = """
        <p>The chaos, or the magic, that can come from a single word.</p>
        <p><p>Become a <a href="https://thisamericanlife.supercast.com/?&utm_source=rss">This American Life Partner</a> to listen ad-free and receive regular bonus episodes. A subscription also <a href="https://thisamericanlife.supercast.com/gifts/new">makes a great holiday gift!</a></p></p>
        <p>(00:00:00) Prologue: Guest host Tobin Low talks to producer Valerie Kipnis.</p>
        <p>(00:06:49) Act One: Sabrina Wu was their grandmother's imperfect translator.</p>
        <p>Transcripts are available at <a href="https://www.thisamericanlife.org/904/transcript">thisamericanlife.org</a> / This American Life <a href='https://www.thisamericanlife.org/page/privacy-policy'>privacy policy</a>.  / Learn more about <a href='https://podcastchoices.com/adchoices'>sponsor message choices</a>.</p>
        """
        let url = "https://www.thisamericanlife.org/904/theres-a-word-for-that"
        let clean = HTMLText.stripNPRBoilerplate(html, url: url)
        for junk in ["Become a This American Life Partner", "listen ad-free",
                     "holiday gift", "Transcripts are available", "privacy policy",
                     "sponsor message choices"] {
            XCTAssertFalse(clean.contains(junk), junk)
        }
        XCTAssertTrue(clean.contains("The chaos, or the magic"))
        XCTAssertTrue(clean.contains("Prologue: Guest host Tobin Low"))
        XCTAssertTrue(clean.contains("Act One: Sabrina Wu"))
        // The pitch without its seasonal tail goes too.
        let noTail = """
        <p>Episode intro.</p>
        <p>Become a <a href="https://thisamericanlife.supercast.com/">This American Life Partner</a> to listen ad-free and receive regular bonus episodes.</p>
        <p>Act One: reporting.</p>
        """
        let cleanNoTail = HTMLText.stripNPRBoilerplate(noTail, url: url)
        XCTAssertFalse(cleanNoTail.contains("This American Life Partner"))
        XCTAssertTrue(cleanNoTail.contains("Act One: reporting."))
        // Other hosts keep the same words: they can be real prose elsewhere.
        XCTAssertEqual(HTMLText.stripNPRBoilerplate(html, url: "https://example.org/story"), html)
    }

    func testNPRShortWaveAndIndicatorFurniture() {
        let shortWave = """
        <p>Two scientists take us through science fiction.</p>
        <p><em>Interested in more science in pop culture? Email us your question at </em><a href="mailto:shortwave@npr.org"><em>shortwave@npr.org</em></a><em>.</em></p>
        <p><em>Support public media with NPR+ and enjoy perks for over 25 podcasts like this one. This show's perks include sponsor-free listening. Learn more at </em><a href="http://plus.npr.org"><em>plus.npr.org</em></a><em>.</em></p>
        <p><em>Listen to Short Wave on </em><a href="https://n.pr/3HOQKeK"><em>Spotify</em></a><em> and </em><a href="https://n.pr/3WA9vqh"><em>Apple Podcasts</em></a><em>.</em></p>
        <p>This episode was produced by Rachel Carlson.</p>
        """
        let cleanSW = HTMLText.stripNPRBoilerplate(shortWave, url: "https://www.npr.org/2026/12/18/nx-s1-6080216/dune")
        XCTAssertTrue(cleanSW.contains("Two scientists") && cleanSW.contains("produced by Rachel Carlson"))
        for junk in ["Interested in more", "shortwave@npr.org", "Support public media", "Listen to Short Wave", "Spotify"] {
            XCTAssertFalse(cleanSW.contains(junk), junk)
        }

        let indicator = """
        <p>Indicators of the week reporting.<br><br>Fact checking by Leyla Doss<br><br>
        <strong>Connect with The Indicator from Planet Money</strong> <br>
        -<a href="https://npr.org/indicatornewsletter">The Indicator newsletter</a> - a weekly roundup of news, ideas and staff picks <br>
        -<a href="https://www.instagram.com/planetmoney/">Instagram</a>, <a href="https://www.tiktok.com/@planetmoney">TikTok</a> and <a href="https://www.youtube.com/playlist">YouTube</a> <br>
        -Find the <a href="https://lnk.to/book">Planet Money book</a> <br>
        -Find the <a href="https://shopnpr.org/game">Planet Money game, Sell Me A Sasquatch</a>, and other merch at the <a href="https://shopnpr.org/search">NPR Shop</a>!<br><br>
        Support public media by <a href="https://plus.npr.org/planetmoney">subscribing to NPR+</a> and enjoy perks for over 25 podcasts like this one. This show's perks include sponsor-free listening. Learn more at <a href="http://plus.npr.org">plus.npr.org</a>.</p>
        """
        let cleanInd = HTMLText.stripNPRBoilerplate(indicator, url: "https://www.npr.org/2026/12/18/nx-s1-6083959/holiday")
        XCTAssertTrue(cleanInd.contains("Indicators of the week") && cleanInd.contains("Fact checking by Leyla Doss"))
        for junk in ["Connect with The Indicator", "Indicator newsletter", "Sell Me A Sasquatch", "Support public media", "sponsor-free"] {
            XCTAssertFalse(cleanInd.contains(junk), junk)
        }
    }

    func testHiddenBrainSkipLinkLinesAreDropped() {
        let text = "Skip to content\nSkip to footer\nThe story of modern American life is a story of stuff.\nHe taped a Skip to content sign to the door."
        let cleaned = HTMLText.stripSkipLinkLines(text)
        XCTAssertTrue(cleaned.contains("The story of modern American life"))
        XCTAssertTrue(cleaned.contains("He taped a Skip to content sign to the door."))
        XCTAssertFalse(cleaned.components(separatedBy: "\n").contains("Skip to content"))
        XCTAssertFalse(cleaned.components(separatedBy: "\n").contains("Skip to footer"))
        XCTAssertTrue(HTMLText.isClutterBlock("Skip to content"))
        XCTAssertTrue(HTMLText.isClutterBlock("Skip to footer"))
    }
}
