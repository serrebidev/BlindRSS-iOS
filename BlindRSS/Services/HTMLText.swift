// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation

/// Plain-text rendering of feed HTML, the iOS counterpart of desktop
/// core.utils.html_to_text. VoiceOver reads the reader as text, so block
/// elements become line breaks and markup never reaches the user.
enum HTMLText {
    // Reader presentation (desktop Settings: Reading; all off by
    // default there, matching desktop render_presentation defaults).
    static var presentationBullets: Bool { UserDefaults.standard.bool(forKey: "reader.bullets") }
    static var presentationQuotes: Bool { UserDefaults.standard.bool(forKey: "reader.quotes") }
    static var presentationLinks: Bool { UserDefaults.standard.bool(forKey: "reader.links") }
    static var presentationAltText: Bool { UserDefaults.standard.bool(forKey: "reader.altText") }

    /// Rewrites <a href>text</a> as "text (URL)" so links stay usable
    /// once tags are stripped (desktop presentation links toggle).
    static func rewritingLinkTargets(_ html: String) -> String {
        let pattern = "<a[^>]*href=\"(https?://[^\"]+)\"[^>]*>(.*?)</a>"
        guard let regex = try? NSRegularExpression(pattern: pattern,
                                                   options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return html }
        var result = html
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).reversed() {
            guard let urlRange = Range(match.range(at: 1), in: html),
                  let textRange = Range(match.range(at: 2), in: html),
                  let whole = Range(match.range, in: result) else { continue }
            let url = String(html[urlRange])
            let inner = String(html[textRange])
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let replacement = inner.isEmpty ? url : "\(inner) (\(url))"
            result.replaceSubrange(whole, with: replacement)
        }
        return result
    }

    /// Rewrites <img alt="..."> as "[Image: ...]" (desktop alt-text toggle).
    static func rewritingImageAltText(_ html: String) -> String {
        html.replacingOccurrences(of: "<img[^>]*alt=\"([^\"]+)\"[^>]*>",
                                  with: "[Image: $1]", options: [.regularExpression, .caseInsensitive])
    }

    static func plainText(from html: String?) -> String {
        guard var text = html, !text.isEmpty else { return "" }
        // Drop script/style bodies entirely. <video>/<audio> inner content is
        // the fallback for players without media support: WordPress puts a
        // bare <a href=x.mp4>x.mp4</a> there, read as a URL line mid-article
        // (Windows Latest report, 2026-11-30).
        for tag in ["script", "style", "video", "audio"] {
            while let open = text.range(of: "<\(tag)", options: .caseInsensitive),
                  let close = text.range(of: "</\(tag)>", options: .caseInsensitive, range: open.upperBound..<text.endIndex) {
                text.removeSubrange(open.lowerBound..<close.upperBound)
            }
        }
        // Presentation rewrites run before tags are stripped.
        if presentationAltText { text = rewritingImageAltText(text) }
        if presentationLinks { text = rewritingLinkTargets(text) }
        if presentationBullets {
            text = text.replacingOccurrences(of: "<li( [^>]*)?>", with: "\n• ",
                                             options: [.regularExpression, .caseInsensitive])
        }
        if presentationQuotes {
            text = text.replacingOccurrences(of: "<blockquote( [^>]*)?>", with: "\nQuote: ",
                                             options: [.regularExpression, .caseInsensitive])
            text = text.replacingOccurrences(of: "</blockquote>", with: "\nEnd of quote.\n",
                                             options: .caseInsensitive)
        }
        let blockBreaks = ["</p>", "<br>", "<br/>", "<br />", "</li>", "</h1>", "</h2>",
                           "</h3>", "</h4>", "</h5>", "</h6>", "</div>", "</tr>", "</blockquote>"]
        for br in blockBreaks {
            text = text.replacingOccurrences(of: br, with: "\n", options: .caseInsensitive)
        }
        // Strip remaining tags.
        var out = ""
        var inTag = false
        for ch in text {
            if ch == "<" { inTag = true }
            else if ch == ">" { inTag = false }
            else if !inTag { out.append(ch) }
        }
        out = decodeEntities(out)
        // Collapse runs of blank lines and trailing spaces per line.
        let lines = out.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var collapsed: [String] = []
        var lastBlank = true
        for line in lines {
            if line.isEmpty {
                if !lastBlank { collapsed.append("") }
                lastBlank = true
            } else {
                collapsed.append(line)
                lastBlank = false
            }
        }
        return collapsed.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func preview(from html: String?, maxChars: Int = 320) -> String {
        let text = plainText(from: html).replacingOccurrences(of: "\n", with: " ")
        guard text.count > maxChars else { return text }
        return String(text.prefix(maxChars)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "rsquo": "\u{2019}", "lsquo": "\u{2018}", "rdquo": "\u{201D}", "ldquo": "\u{201C}",
        "mdash": "\u{2014}", "ndash": "\u{2013}", "hellip": "\u{2026}", "bull": "\u{2022}",
        "middot": "\u{00B7}", "copy": "\u{00A9}", "reg": "\u{00AE}", "trade": "\u{2122}",
        "deg": "\u{00B0}", "times": "\u{00D7}", "eacute": "\u{00E9}", "laquo": "\u{00AB}",
        "raquo": "\u{00BB}", "euro": "\u{20AC}", "pound": "\u{00A3}", "shy": "",
    ]

    /// One pass, so "&amp;lt;" stays "&lt;" instead of becoming "<".
    /// Numeric entities (&#8217; and &#x2019;) are decoded too: web pages
    /// use them for most punctuation, and VoiceOver read them out raw.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            if let semi = after.prefix(10).firstIndex(of: ";") {
                let name = after[..<semi]
                var decoded: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    decoded = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else if name.hasPrefix("#") {
                    decoded = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else {
                    decoded = namedEntities[String(name)]
                }
                if let decoded {
                    out += decoded
                    rest = after[after.index(after: semi)...]
                    continue
                }
            }
            out += "&"
            rest = after
        }
        return out + rest
    }
}

/// One paragraph or heading in the reader. Each is its own VoiceOver stop,
/// so a long article can be moved through by paragraph and headings show
/// up in the Headings rotor.
struct ReaderBlock: Hashable {
    var isHeading: Bool
    var text: String
}

extension HTMLText {
    /// Feed text as reader paragraphs: one block per line of plainText.
    static func blocks(fromPlainText text: String) -> [ReaderBlock] {
        text.split(separator: "\n").map { ReaderBlock(isHeading: false, text: String($0)) }
    }

    // MARK: Video pages

    /// The video a news video page plays (an Arc XP stream list, JSON-LD
    /// contentUrl, og:video, or a video tag all spell it out as a plain
    /// .mp4 or .m3u8 address). Such pages carry a caption, not an
    /// article, so their spoken soundtrack is the full text. The smallest
    /// MP4 wins: quickest to transcribe and downloadable; HLS is the
    /// fallback.
    static func pageVideoURL(fromPage html: String) -> URL? {
        let unescaped = html.replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "\\u002F", with: "/")
            .replacingOccurrences(of: "&amp;", with: "&")
        guard let regex = try? NSRegularExpression(
            pattern: "https?://[^\"'\\s<>\\\\]+?\\.(?:mp4|m3u8)(?:\\?[^\"'\\s<>\\\\]*)?",
            options: .caseInsensitive) else { return nil }
        var seen = Set<String>()
        var mp4: [(height: Int, url: URL)] = []
        var hls: [URL] = []
        for match in regex.matches(in: unescaped, range: NSRange(unescaped.startIndex..., in: unescaped)) {
            guard let range = Range(match.range, in: unescaped) else { continue }
            let address = String(unescaped[range])
            guard seen.insert(address).inserted, let url = URL(string: address) else { continue }
            if url.pathExtension.lowercased() == "mp4" {
                mp4.append((videoHeight(in: address) ?? Int.max, url))
            } else {
                hls.append(url)
            }
        }
        return mp4.min { $0.height < $1.height }?.url ?? hls.first
    }

    /// "640x360" or "_360p" in a stream address, as a frame height.
    private static func videoHeight(in address: String) -> Int? {
        for pattern in ["\\d{3,4}x(\\d{3,4})", "[_\\-/](\\d{3,4})p\\b"] {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: address, range: NSRange(address.startIndex..., in: address)),
               let range = Range(match.range(at: 1), in: address) {
                return Int(address[range])
            }
        }
        return nil
    }

    /// The page's declared language (`<html lang="en-CA">`), for speech
    /// recognition of its video.
    static func pageLanguage(fromPage html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "<html[^>]*\\blang\\s*=\\s*[\"']?([A-Za-z]{2,3}(?:-[A-Za-z0-9]+)*)",
                                                   options: .caseInsensitive),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else { return nil }
        return String(html[range])
    }

    /// Speech recognition phrases joined into reader paragraphs of about
    /// `target` characters, each ending where a sentence does.
    static func paragraphs(fromPhrases phrases: [String], target: Int = 400) -> [ReaderBlock] {
        var result: [ReaderBlock] = []
        var current = ""
        for phrase in phrases {
            let piece = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
            if piece.isEmpty { continue }
            current = current.isEmpty ? piece : current + " " + piece
            if current.count >= target, let last = current.last, ".!?".contains(last) {
                result.append(ReaderBlock(isHeading: false, text: current))
                current = ""
            }
        }
        if !current.isEmpty { result.append(ReaderBlock(isHeading: false, text: current)) }
        return result
    }

    /// Readability-style extraction of the article in a web page. Scores
    /// containers by real paragraph text, penalizes link-heavy boilerplate,
    /// then emits the winning container plus its qualifying siblings in
    /// order. Stripping every tag of the whole page, as before, read out
    /// menus, footers, and cookie banners.
    static func articleBlocks(fromPage html: String, url: String = "") -> [ReaderBlock] {
        let host = URL(string: url)?.host?.lowercased() ?? ""
        let root = DOMNode.parse(html, prune: SiteRules.pruner(host: host))
        if SiteRules.matches(host, "theregister.com") || SiteRules.matches(host, "theregister.co.uk"),
           let story = SiteRules.registerBlocks(root) {
            return story
        }
        return SiteRules.cleaned(scoredBlocks(root), host: host)
    }

    private static func scoredBlocks(_ root: DOMNode) -> [ReaderBlock] {
        var candidates: [DOMNode] = []
        root.collect(into: &candidates) { ["article", "main", "div", "section"].contains($0.tag) }
        var best: DOMNode?
        var bestScore = 0.0
        for node in candidates where node.paragraphScore > 0 {
            var score = node.paragraphScore * (1 - Double(node.linkLength) / Double(max(1, node.textLength)))
            if node.attributes.range(of: "article|entry|post|story|content|main|text|body", options: .regularExpression) != nil { score *= 1.5 }
            if node.attributes.range(of: Self.junkPattern, options: .regularExpression) != nil { score *= 0.25 }
            if score > bestScore { bestScore = score; best = node }
        }
        var blocks: [ReaderBlock] = []
        if let winner = best, let parent = winner.parent, parent !== root {
            // Readability appends qualifying siblings of the top candidate:
            // news bodies are routinely split across sibling containers
            // (a standfirst block, body sections in separate wrappers,
            // related boxes in between), so reading only the winning
            // container silently drops the rest of the article.
            for case .node(let sibling) in parent.children {
                if sibling === winner {
                    sibling.emitBlocks(into: &blocks, isRoot: true)
                } else if siblingQualifies(sibling, winnerScore: bestScore) {
                    sibling.emitBlocks(into: &blocks)
                }
            }
            if blocks.isEmpty { winner.emitBlocks(into: &blocks, isRoot: true) }
        } else {
            (best ?? root).emitBlocks(into: &blocks, isRoot: true)
        }
        // The winning container hid the text: fall back to every decent paragraph.
        if blocks.reduce(0, { $0 + $1.text.count }) < 200 {
            var paragraphs: [DOMNode] = []
            root.collect(into: &paragraphs) { $0.tag == "p" }
            blocks = paragraphs.map(\.text).filter { $0.count >= 80 }
                .flatMap { $0.split(separator: "\n") }.map { ReaderBlock(isHeading: false, text: String($0)) }
        }
        return blocks
    }

    /// Whether a sibling of the winning container carries article text
    /// worth appending. Mirrors Readability's sibling rules: a real share
    /// of the winner's paragraph score, or a long low-link stretch of
    /// prose (a standfirst often scores as a single paragraph). A
    /// junk-classed sibling needs a far stronger case, so promo and
    /// related boxes stay out.
    fileprivate static func siblingQualifies(_ node: DOMNode, winnerScore: Double) -> Bool {
        let junkClassed = node.attributes.range(of: Self.junkPattern, options: .regularExpression) != nil
        if node.paragraphScore >= max(40, winnerScore * (junkClassed ? 0.75 : 0.2)) { return true }
        if junkClassed { return false }
        return node.textLength >= 120
            && Double(node.linkLength) / Double(max(1, node.textLength)) < 0.3
    }

    fileprivate static let junkPattern = "nav|menu|sidebar|footer|header|promo|related|comment|share|social|advert|cookie|popup|newsletter|subscribe"
    /// Skipped inside the chosen article. Narrower than junkPattern: a
    /// content wrapper classed "has-sidebar" must still be read.
    fileprivate static let inlineJunkPattern = "related|comment|share|social|advert|promo|cookie|popup|newsletter|subscribe"
}

/// Desktop site rules (core/article_extractor.py, core/utils.py
/// strip_css_quizzes): page furniture that scoring cannot tell from prose.
private enum SiteRules {
    static func matches(_ host: String, _ domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    private static let skyLabel = "^\\s*more\\s+from\\s+sky\\s+news(?:\\s+entertainment)?\\s*"
    /// The inline widget flattened to one line: label, colon, headlines.
    private static let skyFlat = skyLabel + "[:\\u2013\\u2014-]\\s*\\S"
    /// The trailing related-stories heading on a line of its own.
    private static let skyHeading = skyLabel + "[:\\u2013\\u2014-]?\\s*$"
    private static let quizWrappers: Set<String> = ["html", "body", "main", "article", "form"]

    private static func found(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Subtrees removed before scoring.
    static func pruner(host: String) -> (DOMNode) -> Bool {
        var sections: [String] = []
        if matches(host, "rebelnews.com") { sections.append("posts-profile") }
        if matches(host, "thepostmillennial.com") { sections.append("contributions-container") }
        let sky = matches(host, "news.sky.com")
        return { node in
            // CSS-only quizzes (How-To Geek div.vq): one container holding
            // three or more radio groups. Fewer are polls, ratings or tabs.
            if node.radioNames.count >= 3, !quizWrappers.contains(node.tag),
               !node.contains(where: { $0.tag == "article" || $0.tag == "main" }) {
                return true
            }
            if node.tag == "section", !sections.isEmpty,
               node.attributes.split(separator: " ").contains(where: { sections.contains(String($0)) }) {
                return true
            }
            // Sky's mid-article widget: label, <br>, teaser links in one block.
            if sky, ["p", "h2", "h3", "h4", "div"].contains(node.tag) {
                let lines = node.text.split(separator: "\n")
                if let first = lines.first, found(skyLabel + "[:\\u2013\\u2014-]", in: String(first)),
                   lines.count > 1 || found(skyFlat, in: String(first)) {
                    return true
                }
            }
            return false
        }
    }

    /// Trailing promo footers and related-story lines, by host. Never
    /// returns nothing: a rule that would empty the article is skipped.
    static func cleaned(_ blocks: [ReaderBlock], host: String) -> [ReaderBlock] {
        var removals: [String] = [], drops: [String] = [], truncations: [String] = []
        if matches(host, "9to5mac.com") {
            removals = ["FTC:\\s*We\\s+use\\s+income\\s+earning\\s+auto\\s+affiliate\\s+links\\..*?More\\.",
                        "You(?:\u{2019}|')re\\s+reading\\s+9to5Mac\\s*(?:\u{2014}|-).*?(?:loop\\.|channel)",
                        "Check\\s+out\\s+our\\s+exclusive\\s+stories,.*?(?:channel|loop\\.)"]
            truncations = ["^Worth\\s+checking\\s+out\\s+on\\s+Amazon\\b",
                           "^Follow\\s+[A-Z][^:\\n]{0,60}:\\s*(?:Threads|Bluesky|Instagram|Mastodon)\\b"]
        } else if matches(host, "9to5google.com") {
            truncations = ["^Join\\s+9to5Google\\s+Pro\\s+to\\s+get\\s+more\\b"]
        } else if matches(host, "9to5toys.com") {
            truncations = ["^You(?:\u{2019}|')re\\s+reading\\s+9to5Toys\\s*(?:\u{2014}|-)"]
        } else if matches(host, "thepostmillennial.com") {
            truncations = ["^Join\\s+and\\s+support\\s+independent\\s+free\\s+thinkers!"]
        } else if matches(host, "news.sky.com") {
            drops = [skyFlat]
            truncations = [skyHeading]
        }
        var out = blocks
        if !removals.isEmpty {
            out = out.compactMap { block in
                var text = block.text
                for pattern in removals {
                    text = text.replacingOccurrences(of: "(?s)" + pattern, with: "", options: [.regularExpression, .caseInsensitive])
                }
                text = text.trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : ReaderBlock(isHeading: block.isHeading, text: text)
            }
        }
        if !drops.isEmpty {
            let kept = out.filter { block in !drops.contains { found($0, in: block.text) } }
            if !kept.isEmpty { out = kept }
        }
        for pattern in truncations {
            if let index = out.firstIndex(where: { found(pattern, in: $0.text) }), index > 0 {
                out = Array(out[..<index])
            }
        }
        return out.isEmpty ? blocks : out
    }

    private static let registerKickers: Set<String> = [
        "security", "ai + ml", "ai and ml", "software", "systems", "networks", "storage",
        "devops", "personal tech", "science", "offbeat", "on-prem", "off-prem", "special features",
        "bootnotes", "emergent tech", "public sector", "legal", "cso", "spotlight",
    ]

    /// The Register: the story is the <article> with the most paragraph
    /// text; the generic scorer picks the "MOST POPULAR" teaser rail.
    static func registerBlocks(_ root: DOMNode) -> [ReaderBlock]? {
        var articles: [DOMNode] = []
        root.collect(into: &articles) { $0.tag == "article" }
        func paragraphLength(_ node: DOMNode) -> Int {
            var paragraphs: [DOMNode] = []
            node.collect(into: &paragraphs) { $0.tag == "p" }
            return paragraphs.reduce(0) { $0 + $1.text.count }
        }
        guard let story = articles.max(by: { paragraphLength($0) < paragraphLength($1) }) else { return nil }
        var leaves: [DOMNode] = []
        story.collect(into: &leaves) { node in
            (node.tag == "p" || node.tag == "li") && !node.contains(where: { $0.tag == "p" || $0.tag == "li" })
        }
        var blocks: [ReaderBlock] = []
        for leaf in leaves {
            let text = leaf.text.replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\\s+([,.;:!?])", with: "$1", options: .regularExpression)
            if text.isEmpty { continue }
            if blocks.isEmpty, registerKickers.contains(text.lowercased()) { continue }
            blocks.append(ReaderBlock(isHeading: false, text: text))
        }
        return blocks.reduce(0, { $0 + $1.text.count }) >= 300 ? blocks : nil
    }
}

/// Minimal HTML tree, just enough for article extraction without a
/// third-party parser. Tolerates unclosed tags the way pages need: an end
/// tag closes up to its matching open tag, a stray one is ignored.
private final class DOMNode {
    enum Child { case text(String), node(DOMNode) }

    let tag: String
    /// Lowercased class and id, for the content and boilerplate patterns.
    let attributes: String
    /// Set when attached during parsing; extraction walks it to reach
    /// the winning container's siblings.
    weak var parent: DOMNode?
    var children: [Child] = []
    private(set) var textLength = 0
    private(set) var linkLength = 0
    private(set) var paragraphScore = 0.0
    private(set) var hasBlockDescendant = false
    /// Distinct `name`s of radio inputs directly inside this element.
    var radioNames: Set<String> = []

    init(tag: String, attributes: String) {
        self.tag = tag
        self.attributes = attributes
    }

    private static let blockTags: Set<String> = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "li", "blockquote", "pre", "dd", "dt"]
    /// Subtrees that are never article text.
    private static let droppedTags: Set<String> = ["nav", "header", "footer", "aside", "button", "select", "svg",
                                                   "template", "dialog", "menu", "object", "canvas", "video", "audio", "picture"]
    /// Contents are raw text, skipped to the end tag unparsed.
    private static let rawTags: Set<String> = ["script", "style", "textarea", "title", "noscript", "iframe", "xmp"]
    private static let voidTags: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link",
                                                "meta", "param", "source", "track", "wbr"]
    /// Starting one of these closes an open <p>, as HTML parsers do.
    private static let closesParagraph: Set<String> = blockTags.union(["div", "ul", "ol", "table", "section", "article",
                                                                      "main", "form", "hr", "figure", "dl"])

    static func parse(_ html: String, prune: ((DOMNode) -> Bool)? = nil) -> DOMNode {
        let bytes = Array(html.utf8)
        let count = bytes.count
        let root = DOMNode(tag: "#root", attributes: "")
        var stack = [root]
        var textStart = 0
        var i = 0

        func flushText(upTo end: Int) {
            if end > textStart {
                stack[stack.count - 1].children.append(.text(String(decoding: bytes[textStart..<end], as: UTF8.self)))
            }
        }
        func find(_ needle: [UInt8], from start: Int, caseInsensitive: Bool = false) -> Int? {
            guard needle.count <= count else { return nil }
            var j = start
            while j <= count - needle.count {
                var k = 0
                while k < needle.count, (caseInsensitive ? lower(bytes[j + k]) : bytes[j + k]) == needle[k] { k += 1 }
                if k == needle.count { return j }
                j += 1
            }
            return nil
        }

        while i < count {
            guard bytes[i] == UInt8(ascii: "<"), i + 1 < count else { i += 1; continue }
            let next = bytes[i + 1]
            if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") {
                flushText(upTo: i)
                let isComment = i + 3 < count && bytes[i + 2] == UInt8(ascii: "-") && bytes[i + 3] == UInt8(ascii: "-")
                if isComment {
                    i = find(Array("-->".utf8), from: i + 4).map { $0 + 3 } ?? count
                } else {
                    i = find([UInt8(ascii: ">")], from: i).map { $0 + 1 } ?? count
                }
                textStart = i
                continue
            }
            let isEnd = next == UInt8(ascii: "/")
            var j = isEnd ? i + 2 : i + 1
            // A "<" not followed by a tag name is text ("a < b").
            guard j < count, isLetter(bytes[j]) else { i += 1; continue }
            flushText(upTo: i)
            let nameStart = j
            while j < count, isLetter(bytes[j]) || isDigit(bytes[j]) || bytes[j] == UInt8(ascii: "-") { j += 1 }
            let name = String(decoding: bytes[nameStart..<j].map(lower), as: UTF8.self)
            // Find the tag's closing ">", skipping quoted attribute values.
            var quote: UInt8 = 0
            while j < count {
                let b = bytes[j]
                if quote != 0 { if b == quote { quote = 0 } }
                else if b == UInt8(ascii: "\"") || b == UInt8(ascii: "'") { quote = b }
                else if b == UInt8(ascii: ">") { break }
                j += 1
            }
            let tagEnd = min(j, count)
            i = min(tagEnd + 1, count)
            textStart = i

            if isEnd {
                if let index = stack.lastIndex(where: { $0.tag == name }), index > 0 {
                    stack.removeSubrange(index...)
                }
                continue
            }
            if rawTags.contains(name) {
                i = find(Array("</\(name)".utf8), from: i, caseInsensitive: true)
                    .flatMap { find([UInt8(ascii: ">")], from: $0) }.map { $0 + 1 } ?? count
                textStart = i
                continue
            }
            if name == "br" {
                stack[stack.count - 1].children.append(.text(String(lineBreak)))
                continue
            }
            if name == "input" {
                let raw = String(decoding: bytes[(nameStart + 5)..<tagEnd], as: UTF8.self)
                if let group = radioName(raw) { stack[stack.count - 1].radioNames.insert(group) }
                continue
            }
            if voidTags.contains(name) { continue }
            let rawAttributes = String(decoding: bytes[(nameStart + name.utf8.count)..<tagEnd], as: UTF8.self)
            if closesParagraph.contains(name), stack.count > 1, stack[stack.count - 1].tag == "p" {
                stack.removeLast()
            }
            if name == "li", let open = stack.lastIndex(where: { ["li", "ul", "ol"].contains($0.tag) }),
               stack[open].tag == "li" {
                stack.removeSubrange(open...)
            }
            let node = DOMNode(tag: name, attributes: classAndID(rawAttributes))
            // Dropped subtrees are still pushed so their end tags match,
            // but never attached, so their text never counts.
            if !droppedTags.contains(name) {
                node.parent = stack[stack.count - 1]
                stack[stack.count - 1].children.append(.node(node))
            }
            let selfClosing = rawAttributes.hasSuffix("/")
            // Depth cap keeps runaway unclosed markup from overflowing the stack.
            if !selfClosing, stack.count < 400 { stack.append(node) }
        }
        flushText(upTo: count)
        if let prune { root.prune(prune) }
        root.measure()
        return root
    }

    /// Removes matching subtrees, outermost first, before measuring.
    private func prune(_ shouldDrop: (DOMNode) -> Bool) {
        children.removeAll { child in
            if case .node(let node) = child { return shouldDrop(node) }
            return false
        }
        for case .node(let node) in children { node.prune(shouldDrop) }
    }

    func contains(where matches: (DOMNode) -> Bool) -> Bool {
        for case .node(let node) in children {
            if matches(node) || node.contains(where: matches) { return true }
        }
        return false
    }

    private static func radioName(_ raw: String) -> String? {
        guard raw.range(of: "\\btype\\s*=\\s*[\"']?radio\\b", options: [.regularExpression, .caseInsensitive]) != nil,
              let match = raw.range(of: "\\bname\\s*=\\s*[\"']?[^\"'\\s>]+", options: [.regularExpression, .caseInsensitive])
        else { return nil }
        let value = raw[match].drop(while: { $0 != "=" }).dropFirst()
            .trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        return value.isEmpty ? nil : value
    }

    /// Text with HTML whitespace rules: runs of whitespace become one space,
    /// and each <br> starts a new line.
    var text: String {
        var parts: [String] = []
        appendText(to: &parts)
        return HTMLText.decodeEntities(parts.joined()).split(separator: Self.lineBreak)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Stands in for <br> in parsed text: Unicode LINE SEPARATOR, so it
    /// cannot be confused with newlines in the page source.
    private static let lineBreak: Character = "\u{2028}"

    private func appendText(to parts: inout [String]) {
        for child in children {
            switch child {
            case .text(let string): parts.append(string)
            case .node(let node): node.appendText(to: &parts)
            }
        }
    }

    /// Bottom-up text, link, and paragraph totals, one pass for the tree.
    private func measure() {
        for child in children {
            switch child {
            case .text(let string):
                textLength += string.split(whereSeparator: \.isWhitespace).reduce(0) { $0 + $1.count + 1 }
            case .node(let node):
                node.measure()
                textLength += node.textLength
                linkLength += node.linkLength
                paragraphScore += node.paragraphScore
                hasBlockDescendant = hasBlockDescendant || node.hasBlockDescendant || Self.blockTags.contains(node.tag)
            }
        }
        if tag == "a" { linkLength = textLength }
        // Quoted text counts as paragraphs too: a Ghost post that is mostly
        // one long blockquote lost to the "more posts" excerpts below it.
        if tag == "p" || (["blockquote", "pre"].contains(tag) && !hasBlockDescendant) {
            let text = self.text
            if text.count >= 40 {
                paragraphScore += Double(text.count) + Double(text.filter { $0 == "," }.count) * 10
            }
        }
    }

    func collect(into result: inout [DOMNode], where matches: (DOMNode) -> Bool) {
        for case .node(let node) in children {
            if matches(node) { result.append(node) }
            node.collect(into: &result, where: matches)
        }
    }

    /// Leaf blocks in document order: a block holding other blocks (li > p)
    /// is read through its children instead, so nothing is read twice.
    func emitBlocks(into blocks: inout [ReaderBlock], isRoot: Bool = false) {
        if !isRoot, attributes.range(of: HTMLText.inlineJunkPattern, options: .regularExpression) != nil { return }
        if Self.blockTags.contains(tag), !hasBlockDescendant {
            let text = self.text
            let isHeading = tag.count == 2 && tag.hasPrefix("h")
            guard !text.isEmpty, blocks.last?.text != text else { return }
            // Mostly-link blocks are menus and related-story headlines.
            if linkLength * 2 > textLength { return }
            // Short lines with no sentence ending are labels like
            // "Advertisement" or "Read more"; short sentences are kept.
            if !isHeading, text.count < 25, !(text.last.map { ".!?,\"\u{201D}:".contains($0) } ?? false) { return }
            if isHeading {
                blocks.append(ReaderBlock(isHeading: true, text: text.replacingOccurrences(of: "\n", with: " ")))
            } else {
                var lines = text.split(separator: "\n").map { ReaderBlock(isHeading: false, text: String($0)) }
                if tag == "li", HTMLText.presentationBullets, !lines.isEmpty {
                    lines[0] = ReaderBlock(isHeading: false, text: "• " + lines[0].text)
                }
                if tag == "blockquote", HTMLText.presentationQuotes, !lines.isEmpty {
                    lines[0] = ReaderBlock(isHeading: false, text: "Quote: " + lines[0].text)
                }
                blocks += lines
            }
            return
        }
        for case .node(let node) in children {
            node.emitBlocks(into: &blocks)
        }
    }

    private static func classAndID(_ raw: String) -> String {
        var values: [String] = []
        for name in ["class", "id"] {
            guard let match = raw.range(of: "\\b\(name)\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)",
                                        options: [.regularExpression, .caseInsensitive]) else { continue }
            let value = raw[match].drop(while: { $0 != "=" }).dropFirst()
                .trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            values.append(value.lowercased())
        }
        return values.joined(separator: " ")
    }

    private static func lower(_ b: UInt8) -> UInt8 { (b >= 65 && b <= 90) ? b + 32 : b }
    private static func isLetter(_ b: UInt8) -> Bool { (b | 0x20) >= 97 && (b | 0x20) <= 122 }
    private static func isDigit(_ b: UInt8) -> Bool { b >= 48 && b <= 57 }
}

/// Pure halves of the desktop fetch fallback chain (article_extractor
/// _fetch_page): live sources first, an archive copy last.
enum FetchFallbacks {
    /// Bot-check and block pages (desktop/Rust gate markers), never
    /// article text.
    private static let gateMarkers = [
        "attention required! | cloudflare", "checking your browser before accessing", "cf-browser-verification",
        "__cf_chl_", "cf_chl_opt", "enable javascript and cookies to continue", "ddos protection by cloudflare",
        "performance & security by cloudflare", "we've detected unusual activity from your computer network",
        "let us know you're not a robot", "please verify you are a human", "verify you are human",
        "press & hold to confirm you", "please make sure your browser supports javascript and cookies",
        "block reference id", "why have i been blocked", "access to this page has been denied",
        "please complete the security check to access", "pardon our interruption",
        "as you were browsing, something about your browser made us think you were a bot",
        "performing security verification", "uses a security service to protect against malicious bots",
        "while the website verifies you are not a bot", "geo.captcha-delivery.com", "ct.captcha-delivery.com",
    ]

    static func looksGated(_ page: String) -> Bool {
        guard page.utf8.count < 60_000 else { return false }
        let lower = page.lowercased()
        return gateMarkers.contains { lower.contains($0) }
    }

    /// Sky's Akamai edge refuses apps; Google's English-to-English
    /// translate proxy serves the live page with its markup intact.
    static func skyTranslateURL(_ url: String) -> URL? {
        guard var parts = URLComponents(string: url), parts.host?.lowercased() == "news.sky.com" else { return nil }
        parts.host = "news-sky-com.translate.goog"
        parts.scheme = "https"
        parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "_x_tr_sl", value: "auto"),
                                                        URLQueryItem(name: "_x_tr_tl", value: "en"),
                                                        URLQueryItem(name: "_x_tr_hl", value: "en")]
        if parts.path.isEmpty { parts.path = "/" }
        return parts.url
    }

    static func jinaURL(_ url: String) -> URL? {
        let target = url.replacingOccurrences(of: "^https?://", with: "", options: .regularExpression)
        return target.isEmpty ? nil : URL(string: "https://r.jina.ai/http://" + target)
    }

    /// Jina answers in Markdown; keep link labels, drop images, emphasis
    /// and heading marks so no Markdown debris is read aloud.
    static func jinaText(_ body: String) -> String {
        var text = body
        if let marker = text.range(of: "Markdown Content:") { text = String(text[marker.upperBound...]) }
        var lines: [String] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw).trimmingCharacters(in: .whitespaces)
            line = line.replacingOccurrences(of: "!\\[[^\\]]*\\]\\([^)]*\\)", with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: "^[#> ]+", with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: "^[*-] ", with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            line = line.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { lines.append(line) }
        }
        return lines.joined(separator: "\n")
    }

    static func smryURL(_ url: String) -> URL? {
        var parts = URLComponents(string: "https://smry.ai/api/article/auto/stream")
        parts?.queryItems = [URLQueryItem(name: "url", value: url), URLQueryItem(name: "uiLocale", value: "en")]
        return parts?.url
    }

    /// The `data:` line whose JSON carries an "article": its plain text
    /// (textContent, else content as HTML), at least 300 characters.
    static func smryText(_ stream: String) -> String? {
        for line in stream.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("data:"),
                  let data = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces).data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let article = json["article"] as? [String: Any] else { continue }
            let plain = (article["textContent"] as? String) ?? HTMLText.plainText(from: article["content"] as? String)
            let text = plain.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.count >= 300 ? text : nil
        }
        return nil
    }

    static func waybackLookupURL(_ url: String) -> URL? {
        var parts = URLComponents(string: "https://archive.org/wayback/available")
        parts?.queryItems = [URLQueryItem(name: "url", value: url)]
        return parts?.url
    }

    /// The closest snapshot as raw `id_` (no Wayback toolbar), then as is.
    static func waybackSnapshots(_ lookup: Data) -> [URL] {
        guard let json = try? JSONSerialization.jsonObject(with: lookup) as? [String: Any],
              let closest = (json["archived_snapshots"] as? [String: Any])?["closest"] as? [String: Any],
              closest["available"] as? Bool == true, var snap = closest["url"] as? String else { return [] }
        if snap.hasPrefix("http://") { snap = "https://" + snap.dropFirst(7) }
        var raw = snap
        if let match = snap.range(of: "/web/[0-9]{4,14}/", options: .regularExpression) {
            raw = snap.replacingCharacters(in: match, with: String(snap[match].dropLast()) + "id_/")
        }
        return [raw, snap].compactMap(URL.init(string:)).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}

/// Show notes in an MP3's leading ID3 tag (desktop
/// utils.embedded_id3_metadata): publishers put complete notes or
/// transcripts in USLT, COMM or TXXX. Only the declared tag is read
/// (1 MB cap), never the audio.
enum ID3Notes {
    struct Notes: Equatable { var title: String; var author: String; var content: String }
    static let maxTag = 1_000_000
    private static let usefulTXXX: Set<String> = ["description", "summary", "show notes", "shownotes", "transcript"]

    static func isMP3(_ url: String) -> Bool {
        URL(string: url)?.path.lowercased().hasSuffix(".mp3") ?? false
    }

    private static func syncsafe(_ b: [UInt8], _ o: Int) -> Int {
        Int(b[o] & 0x7F) << 21 | Int(b[o + 1] & 0x7F) << 14 | Int(b[o + 2] & 0x7F) << 7 | Int(b[o + 3] & 0x7F)
    }
    private static func int32(_ b: [UInt8], _ o: Int) -> Int {
        Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3])
    }
    private static func decode(_ b: ArraySlice<UInt8>, _ encoding: UInt8) -> String {
        guard !b.isEmpty else { return "" }
        let data = Data(b)
        let text: String?
        switch encoding {
        case 1: text = String(data: data, encoding: .utf16)
        case 2: text = String(data: data, encoding: .utf16BigEndian)
        case 3: text = String(data: data, encoding: .utf8)
        default: text = String(data: data, encoding: .isoLatin1)
        }
        return (text ?? "").replacingOccurrences(of: "\u{0}", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// End of a terminated string from `from`, and where the next field starts.
    private static func terminator(_ b: [UInt8], from: Int, _ encoding: UInt8) -> (end: Int, next: Int) {
        var i = from
        if encoding == 1 || encoding == 2 {
            while i + 1 < b.count { if b[i] == 0 && b[i + 1] == 0 { return (i, i + 2) }; i += 2 }
        } else {
            while i < b.count { if b[i] == 0 { return (i, i + 1) }; i += 1 }
        }
        return (b.count, b.count)
    }

    /// Total tag length from its 10-byte header, or 0 without a usable tag.
    static func tagLength(_ header: [UInt8]) -> Int {
        guard header.count >= 10, header[0] == 0x49, header[1] == 0x44, header[2] == 0x33 else { return 0 }
        let total = syncsafe(header, 6) + 10 + (header[5] & 0x10 != 0 ? 10 : 0)
        return total <= 10 || total > maxTag ? 0 : total
    }

    static func parse(_ tag: [UInt8]) -> Notes? {
        guard tagLength(tag) > 0, tag[3] == 3 || tag[3] == 4 else { return nil } // v2.2 has 3-letter ids
        let v4 = tag[3] == 4
        let end = min(tag.count, 10 + syncsafe(tag, 6))
        var pos = 10
        if tag[5] & 0x40 != 0, end >= 14 { pos += v4 ? syncsafe(tag, 10) : 4 + int32(tag, 10) }
        var texts: [String: String] = [:]
        var candidates: [String] = []
        func add(_ text: String) { if !text.isEmpty, !candidates.contains(text) { candidates.append(text) } }
        while pos + 10 <= end, tag[pos] != 0 {
            let id = String(decoding: tag[pos..<pos + 4], as: UTF8.self)
            let size = v4 ? syncsafe(tag, pos + 4) : int32(tag, pos + 4)
            let format = tag[pos + 9]
            var start = pos + 10
            let stop = start + size
            guard size > 0, stop <= end else { break }
            pos = stop
            // Compressed or encrypted frames need more machinery than notes are worth.
            if v4 ? format & 0x0C != 0 : format & 0xC0 != 0 { continue }
            if v4, format & 0x01 != 0 { start += 4 } // data length indicator
            guard start < stop else { continue }
            let f = Array(tag[start..<stop])
            let encoding = f[0]
            switch id {
            case "TIT2", "TPE1", "TPE2":
                if texts[id] == nil { texts[id] = decode(f[1...], encoding).replacingOccurrences(of: "\n", with: " ") }
            case "USLT", "COMM":
                guard f.count > 4 else { continue }
                add(decode(f[terminator(f, from: 4, encoding).next...], encoding))
            case "TXXX":
                let desc = terminator(f, from: 1, encoding)
                if usefulTXXX.contains(decode(f[1..<desc.end], encoding).lowercased()) {
                    add(decode(f[desc.next...], encoding))
                }
            default: break
            }
        }
        guard let content = candidates.max(by: { $0.count < $1.count }) else { return nil }
        let author = texts["TPE1"].flatMap { $0.isEmpty ? nil : $0 } ?? texts["TPE2"] ?? ""
        return Notes(title: texts["TIT2"] ?? "", author: author, content: content)
    }

    /// Reader paragraphs: authored HTML through plainText, else one per line.
    static func blocks(_ notes: Notes) -> [ReaderBlock] {
        let isHTML = notes.content.range(of: "<(p|br|a|div|li|ul|ol|h[1-6])\\b", options: [.regularExpression, .caseInsensitive]) != nil
        return HTMLText.blocks(fromPlainText: isHTML ? HTMLText.plainText(from: notes.content) : notes.content)
    }
}

/// A list row's preview of its article (Settings, Reading: "Article
/// previews in the list"): the start of the best text the app already
/// has, so the article's subject is clear without opening it.
enum ArticlePreview {
    /// Characters kept: about three lines of list text.
    static let maxCharacters = 280

    /// The preview from the texts the app has for an article: the
    /// recovered full text when the cache holds it, else the feed's
    /// own text. Pure and unit-tested — the HTML stripping is the
    /// caller's, done once (see `ArticlePreviewMemo`); this only
    /// flattens and truncates, at a word boundary.
    static func text(fullText: String?, feedText: String) -> String {
        // One line, single-spaced: paragraph breaks and other
        // whitespace runs collapse to one space.
        let source = (fullText.flatMap { $0.isEmpty ? nil : $0 } ?? feedText)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard source.count > maxCharacters else { return source }
        var cut = String(source.prefix(maxCharacters))
        if let lastSpace = cut.lastIndex(of: " ") { cut = String(cut[..<lastSpace]) }
        return cut.trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// Row previews, derived at most once per article. Rows render often
/// and the derivation faults in the article's text and strips its
/// HTML — the cost that made the list lag before 0.1.29 — so the
/// first derivation is kept and every later render reads the kept
/// text. Nothing here fetches: a preview only uses text the app
/// already has.
final class ArticlePreviewMemo {
    static let shared = ArticlePreviewMemo()

    private var previews: [String: String] = [:]
    private var order: [String] = []
    private let limit = 200

    func preview(for articleID: String, derive: () -> String) -> String {
        if let kept = previews[articleID] { return kept }
        let text = derive()
        previews[articleID] = text
        order.append(articleID)
        while order.count > limit { previews.removeValue(forKey: order.removeFirst()) }
        return text
    }
}
