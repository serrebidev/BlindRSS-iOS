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

print(failures == 0 ? "ALL PASS" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
