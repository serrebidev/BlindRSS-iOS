import Foundation

// Offline assertions for the BlindRSS full-text audit fixes (issues
// #60-#63). Mirrors BlindRSSTests/FullTextAuditTests.swift. Each check
// prints PASS/FAIL; the process exits non-zero if any check fails.

var failures = 0
func check(_ name: String, _ condition: Bool, _ detail: String = "") {
    if condition { print("PASS \(name)") } else { print("FAIL \(name) \(detail)"); failures += 1 }
}
func fixture(_ name: String) -> String {
    let dir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "tools/fixtures"
    let path = "\(dir)/\(name)"
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
        print("FAIL fixture \(name) could not be read"); failures += 1; return ""
    }
    return text
}
func joined(_ blocks: [ReaderBlock]) -> String { blocks.map(\.text).joined(separator: "\n") }

// MARK: Issue #60 - Android Authority promo

let aaURL = "https://www.androidauthority.com/oneplus-bootloader-unlocking-restriction-coloros-16-3587810/"
let aaHTML = fixture("android_authority_promo.html")

func checkPromoClean(_ name: String, _ body: String) {
    check("\(name): heading gone", !body.contains("want to miss the best"), body)
    check("\(name): body gone", !body.contains("latest exclusive reports"), body)
    check("\(name): lead kept", body.contains("OnePlus is placing additional restrictions"), body)
    check("\(name): ordinary Google Search kept", body.contains("Google Search is unrelated"), body)
}
checkPromoClean("60 articleBlocks", joined(HTMLText.articleBlocks(fromPage: aaHTML, url: aaURL)))
checkPromoClean("60 plainText", HTMLText.plainText(from: aaHTML))
checkPromoClean("60 plainText blocks", joined(HTMLText.blocks(fromPlainText: HTMLText.plainText(from: aaHTML))))
check("60 chart alt kept with alt setting", {
    UserDefaults.standard.set(true, forKey: "reader.altText")
    defer { UserDefaults.standard.set(false, forKey: "reader.altText") }
    return HTMLText.plainText(from: aaHTML).contains("OnePlus comparison chart")
}())
let proxyText = """
OnePlus is placing additional restrictions.

Don’t want to miss the best from Android Authority?
- Set us as a preferred source in Google Search to support us and make sure you never miss our latest exclusive reports, expert analysis, and much more.

Google Search is unrelated.
"""
checkPromoClean("60 proxy text", HTMLText.stripAndroidAuthorityPromoText(proxyText, url: aaURL))
check("60 text strip is host-scoped",
      HTMLText.stripAndroidAuthorityPromoText(proxyText, url: "https://example.com/story") == proxyText)
check("60 lone heading kept",
      HTMLText.plainText(from: "<p>Don’t want to miss the best from Android Authority?</p>").contains("want to miss the best"))


// MARK: Issue #61 - candidate selection by completeness, not length

let ferryFeed = "The harbour ferry will return to full service next month, the transit authority confirmed on Monday."
let partialBlocks = HTMLText.articleBlocks(fromPage: fixture("miniflux_partial.html"), url: "https://example.com/ferry")
let fullBlocks = HTMLText.articleBlocks(fromPage: fixture("publisher_full.html"), url: "https://example.com/ferry")
let partialLength = partialBlocks.reduce(0) { $0 + $1.text.count }
let fullLength = fullBlocks.reduce(0) { $0 + $1.text.count }
check("61 fixture: partial candidate is the longer one", partialLength > fullLength,
      "partial=\(partialLength) full=\(fullLength)")
check("61 shorter complete publisher beats longer partial Miniflux",
      HTMLText.candidateScore(fullBlocks, feedText: ferryFeed) > HTMLText.candidateScore(partialBlocks, feedText: ferryFeed),
      "full=\(HTMLText.candidateScore(fullBlocks, feedText: ferryFeed)) partial=\(HTMLText.candidateScore(partialBlocks, feedText: ferryFeed))")
check("61 bestCandidate picks the publisher candidate",
      HTMLText.bestCandidate([partialBlocks, fullBlocks], feedText: ferryFeed) == fullBlocks)
check("61 publisher candidate keeps the closing paragraph",
      joined(fullBlocks).contains("second vessel joins the route in August"))

let shortBlocks = HTMLText.articleBlocks(fromPage: fixture("short_story.html"), url: "https://example.com/bridge")
let shortLength = shortBlocks.reduce(0) { $0 + $1.text.count }
check("61 fixture: short story is under 200 chars", shortLength < 200 && shortLength >= 40, "len=\(shortLength)")
check("61 complete short story is acceptable",
      HTMLText.isCompleteCandidate(shortBlocks, feedText: "The council voted on Tuesday night."))
check("61 truncated teaser is not complete",
      !HTMLText.isCompleteCandidate([ReaderBlock(isHeading: false, text: "The council voted on Tuesday night and the bridge will")],
                                    feedText: "The council voted on Tuesday night."))

let jsonldBlocks = HTMLText.articleBlocks(fromPage: fixture("jsonld_only.html"), url: "https://example.com/library")
check("61 JSON-LD-only story is extracted", joined(jsonldBlocks).contains("main library reopens on Saturday"), joined(jsonldBlocks))
check("61 JSON-LD-only story is complete despite <200 chars",
      HTMLText.isCompleteCandidate(jsonldBlocks, feedText: "The main library reopens on Saturday."))
check("61 JSON-LD candidate beats the script-shell page clutter",
      HTMLText.candidateScore(jsonldBlocks, feedText: "") > 0)


// MARK: Issue #62 - structure and reader settings

let structureHTML = fixture("structure.html")
let structureBlocks = HTMLText.articleBlocks(fromPage: structureHTML, url: "https://example.com/results")
let structureText = joined(structureBlocks)
check("62 heading preserved as heading",
      structureBlocks.contains { $0.isHeading && $0.text.contains("Season results") }, structureText)
check("62 list items preserved",
      structureText.contains("First item of the season list") && structureText.contains("Second item with a details link inside it"), structureText)
check("62 table header row preserved as heading",
      structureBlocks.contains { $0.isHeading && $0.text.contains("Team") && $0.text.contains("Wins") && $0.text.contains("Points") }, structureText)
check("62 table row keeps cells together",
      structureBlocks.contains { $0.text.contains("Falcons") && $0.text.contains("12") && $0.text.contains("36") }, structureText)
check("62 second table row preserved",
      structureBlocks.contains { $0.text.contains("Bears") && $0.text.contains("27") }, structureText)
check("62 link target hidden when setting off",
      !structureText.contains("example.com/details"), structureText)
check("62 image description hidden when setting off",
      !structureText.contains("trophy on display"), structureText)

UserDefaults.standard.set(true, forKey: "reader.links")
UserDefaults.standard.set(true, forKey: "reader.altText")
let styledBlocks = HTMLText.articleBlocks(fromPage: structureHTML, url: "https://example.com/results")
let styledText = joined(styledBlocks)
check("62 link target shown when setting on",
      styledText.contains("(https://example.com/details)"), styledText)
check("62 image description shown when setting on",
      styledText.contains("[Image: The trophy on display]"), styledText)
UserDefaults.standard.set(false, forKey: "reader.links")
UserDefaults.standard.set(false, forKey: "reader.altText")

// The feed path applies the same two settings (pre-existing behaviour the
// full-text path now matches).
UserDefaults.standard.set(true, forKey: "reader.links")
UserDefaults.standard.set(true, forKey: "reader.altText")
let feedText = HTMLText.plainText(from: "<p>See <a href=\"https://example.com/details\">details</a>.</p><p><img alt=\"The trophy on display\" src=\"/t.png\"></p>")
check("62 feed path settings match", feedText.contains("(https://example.com/details)") && feedText.contains("[Image: The trophy on display]"), feedText)
UserDefaults.standard.set(false, forKey: "reader.links")
UserDefaults.standard.set(false, forKey: "reader.altText")


// MARK: Issue #63 - WAF gates, deadline, recovery URL protection

check("63 AWS WAF JavaScript challenge is gated",
      FetchFallbacks.looksGated(fixture("aws_waf_js_challenge.html")))
check("63 AWS WAF CAPTCHA challenge is gated",
      FetchFallbacks.looksGated(fixture("aws_waf_captcha.html")))
check("63 article about AWS WAF is not gated",
      !FetchFallbacks.looksGated("<html><body><article><p>Amazon announced new AWS WAF rules on Tuesday. The managed rule groups now block more automated traffic, the company said in a detailed post for customers.</p></article></body></html>"))
check("63 challenge copy cannot be a candidate",
      HTMLText.articleBlocks(fromPage: fixture("aws_waf_captcha.html"), url: "https://example.com/story")
        .allSatisfy { !$0.text.contains("Type the characters") })

check("63 recovery URL strips query and fragment",
      RecoveryPolicy.sanitizedURL("https://example.com/story?utm_source=feed&token=secret#top") == "https://example.com/story")
check("63 recovery URL keeps public path and port",
      RecoveryPolicy.sanitizedURL("https://example.com:8443/a/b?x=1") == "https://example.com:8443/a/b")
for bad in ["https://192.168.1.10/story?x=1", "https://10.0.0.5/story", "https://172.16.3.4/story",
            "https://127.0.0.1/story", "https://169.254.1.1/story", "http://localhost/story?x=1",
            "https://printer.local/story", "file:///etc/passwd", "https://[::1]/story",
            "http://localhost./story", "https://printer.local./story", "http://app.localhost/story",
            "http://nas/story", "http://nas./story", "https://1.2.3.999/story",
            "https://2130706433/story"] {
    check("63 recovery refuses non-public \(bad)", RecoveryPolicy.sanitizedURL(bad) == nil)
}
check("63 recovery URL strips embedded credentials",
      RecoveryPolicy.sanitizedURL("https://reader:hunter2@example.com:8443/story?x=1#top") == "https://example.com:8443/story")
check("63 recovery URL strips a lone user",
      RecoveryPolicy.sanitizedURL("https://reader@example.com/story") == "https://example.com/story")
check("63 recovery keeps a public trailing-dot host",
      RecoveryPolicy.sanitizedURL("https://example.com./story") != nil)
let gatePadding = "<script>" + String(repeating: "var x = 1; ", count: 8_000) + "</script>"
let largeChallenge = "<html><head>" + gatePadding + "</head><body>"
    + "<script>AwsWafIntegration.getToken();</script>"
    + "<div id=\"challenge-container\">Please wait while we verify you are not a robot.</div>"
    + "</body></html>"
check("63 large challenge page is over the old size bar", largeChallenge.utf8.count > 60_000)
check("63 large challenge page is still gated", FetchFallbacks.looksGated(largeChallenge))
let largeStory = String(repeating: "<p>The council voted on Tuesday to rebuild the harbour "
                        + "wall after the winter storms, and work begins in the spring.</p>\n", count: 40)
let largeArticle = "<html><head>" + gatePadding + "<script>AwsWafIntegration.getToken();</script>"
    + "</head><body><article>" + largeStory + "</article></body></html>"
check("63 large article with a security script is not gated", !FetchFallbacks.looksGated(largeArticle))
check("63 deadline expires", FullTextDeadline(limit: 5, start: Date(timeIntervalSinceNow: -10)).isExpired)
check("63 deadline has time left", !FullTextDeadline(limit: 90).isExpired)
check("63 deadline remaining is bounded", FullTextDeadline(limit: 5, start: Date(timeIntervalSinceNow: -10)).remaining() == 0)
check("63 pagination is bounded", FullTextDeadline.paginationLimit >= 1 && FullTextDeadline.paginationLimit <= 5)

print(failures == 0 ? "ALL PASS" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
