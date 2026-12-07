import Foundation

// Minimal stand-ins for the site-rule types HTMLText.swift references, so
// the pure extraction logic can be compiled and exercised offline with
// swiftc (no Xcode on the build Mac). The app builds against the real
// SiteRulesFTR.swift; behaviour differs only in that no fivefilters rules
// are loaded here, which the fixtures do not depend on.
struct FTRRule {
    var body: [String] = []
    var strip: [String] = []
    var stripIDOrClass: [String] = []
    var singlePageLink: [String] = []
    var nextPageLink: [String] = []
}

enum FTRRuleStore {
    static func rules(for host: String) -> FTRRule? { nil }
    static func refreshIfStale() {}
}
