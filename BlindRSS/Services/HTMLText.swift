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
    /// The presentation settings above as one value: blocks extracted
    /// under a different value read differently (FullTextCache).
    static var presentationSignature: String {
        [presentationBullets, presentationQuotes, presentationLinks, presentationAltText]
            .map { $0 ? "1" : "0" }.joined()
    }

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


    // MARK: Android Authority preferred-source promo (issue #60)

    /// The promo's two halves, verbatim (BlindRSS-Rust v0.1.138 c98d6cc is
    /// the reference). The promo is ordinary prose and a list item with
    /// generated classes and a link split across inline elements, so the
    /// exact wording is the only stable signal. Matching is exact after
    /// whitespace normalization, so prose that merely mentions Google
    /// Search, or quotes the heading, is never removed.
    static func isAndroidAuthorityPromo(_ text: String) -> Bool {
        let normalized = text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.joined(separator: " ")
            .replacingOccurrences(of: " ?", with: "?")
        return normalized == "Don\u{2019}t want to miss the best from Android Authority?"
            || normalized == "Don't want to miss the best from Android Authority?"
            || normalized == "Set us as a preferred source in Google Search to support us and make sure you never miss our latest exclusive reports, expert analysis, and much more."
    }

    /// Reader blocks with both promo halves removed.
    static func stripAndroidAuthorityPromo(_ blocks: [ReaderBlock]) -> [ReaderBlock] {
        blocks.filter { !isAndroidAuthorityPromo($0.text) }
    }

    /// Plain text with promo lines removed; host-scoped to
    /// androidauthority.com, like the Rust text form, so a quote of the
    /// promo on another site stays.
    static func stripAndroidAuthorityPromoText(_ text: String, url: String) -> String {
        let host = URL(string: url)?.host?.lowercased() ?? ""
        guard host == "androidauthority.com" || host.hasSuffix(".androidauthority.com") else { return text }
        return text.components(separatedBy: "\n")
            .filter { !isAndroidAuthorityPromo($0.trimmingCharacters(in: CharacterSet(charactersIn: " \t*-\u{2022}"))) }
            .joined(separator: "\n")
    }

    private static let nprBreak = try! NSRegularExpression(
        pattern: #"</?(?:p|div|ul|ol|li|br|section|h[1-6])\b[^>]*>"#, options: .caseInsensitive
    )
    private static let nprDiv = try! NSRegularExpression(pattern: #"</?div\b[^>]*>"#, options: .caseInsensitive)
    private static let nprAdsWizz =
        "See pcm.adswizz.com for information about our collection and use of personal data for sponsorship and to manage your podcast sponsorship preferences."
    private static let nprPromo =
        #"^(?:Find more of our programs online\. Listen to 1A sponsor-free by signing up for 1A\+ at\s*plus\.npr\.org/the1a\.|Our weekly (?:longform Planet Money newsletter|Indicator round-up newsletter)|Support public media (?:with NPR\+|by subscribing to NPR\+) and enjoy perks for over \d+ podcasts like this one\. This show['’]s perks include (?:bonus episodes and )?sponsor-free listening\. Learn more at\s*plus\.npr\.org\.|Interested in more .+\? Email us your question at\s*\S+@npr\.org\.|Listen to .+ on Spotify and Apple Podcasts\.|Connect with The Indicator from Planet Money|The Indicator newsletter\s*[-—–]\s*a weekly roundup of news, ideas and staff picks|Instagram, TikTok and YouTube|Find the Planet Money book|Find the Planet Money game, Sell Me A Sasquatch, and other merch at the NPR Shop!)$"#

    /// This American Life's podcast feed wraps every episode's show notes in
    /// two pieces of furniture: a subscription pitch as the second paragraph
    /// ("Become a This American Life Partner to listen ad-free and receive
    /// regular bonus episodes." plus a seasonal tail - a holiday-gift sentence
    /// in December) and a sign-off line ("Transcripts are available at
    /// thisamericanlife.org / This American Life privacy policy. / Learn more
    /// about sponsor message choices."). Match the stable openings and drop
    /// the whole block each time; the wording after the opening changes.
    private static let talPromo =
        #"^(?:Become a This American Life Partner to listen ad-free.*|Transcripts are available at thisamericanlife\.org.*)$"#

    static func stripThisAmericanLifeBoilerplate(_ html: String) -> String {
        guard html.contains("This American Life Partner") || html.contains("Transcripts are available at") else { return html }
        let body = NSMutableString(string: html)
        let source = body as String
        let whole = NSRange(location: 0, length: body.length)
        var separators = nprBreak.matches(in: source, range: whole).map(\.range)
        if separators.isEmpty {
            let newline = try! NSRegularExpression(pattern: #"\r?\n"#)
            separators = newline.matches(in: source, range: whole).map(\.range)
        }
        var start = 0
        var blocks: [(range: NSRange, label: String)] = []
        for separator in separators + [NSRange(location: body.length, length: 0)] {
            let range = NSRange(location: start, length: separator.location - start)
            start = NSMaxRange(separator)
            let visible = decodeEntities(body.substring(with: range)
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
            let label = visible.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " -\u{2022}\u{2013}\u{2014}"))
            if !label.isEmpty { blocks.append((range, label)) }
        }
        var drop: Set<Int> = []
        for (index, block) in blocks.enumerated() {
            if block.label.range(of: talPromo, options: .regularExpression) != nil {
                drop.insert(index)
            }
        }
        for index in drop.sorted(by: >) { body.deleteCharacters(in: blocks[index].range) }
        return (body as String).replacingOccurrences(of: #"(?i)<li\b[^>]*>\s*</li>"#,
                                                       with: "", options: .regularExpression)
    }

    static func stripNPRBoilerplate(_ html: String, url: String) -> String {
        guard let host = URL(string: url)?.host?.lowercased() else { return html }
        if SiteRules.matches(host, "thisamericanlife.org") { return stripThisAmericanLifeBoilerplate(html) }
        guard SiteRules.matches(host, "npr.org") else { return html }
        let body = NSMutableString(string: html)
        if html.contains("credit-caption") {
            var captionStart: Int?
            var depth = 0
            var captions: [NSRange] = []
            for tag in nprDiv.matches(in: html, range: NSRange(location: 0, length: body.length)) {
                let value = body.substring(with: tag.range)
                if let start = captionStart {
                    depth += value.hasPrefix("</") ? -1 : 1
                    if depth == 0 {
                        captions.append(NSRange(location: start, length: NSMaxRange(tag.range) - start))
                        captionStart = nil
                    }
                } else if value.range(of: #"\bclass\s*=\s*["'][^"']*\bcredit-caption\b"#, options: .regularExpression) != nil {
                    captionStart = tag.range.location
                    depth = 1
                }
            }
            for caption in captions.reversed() { body.deleteCharacters(in: caption) }
        }

        let source = body as String
        guard ["Find more of our programs", "pcm.adswizz.com", "Our weekly",
               "Support public media", "Interested in more", "Spotify and Apple Podcasts",
               "Connect with The Indicator", "Indicator newsletter", "Follow:", "Merch:"].contains(where: source.contains) else { return source }
        let whole = NSRange(location: 0, length: body.length)
        var separators = nprBreak.matches(in: source, range: whole).map(\.range)
        if separators.isEmpty {
            let newline = try! NSRegularExpression(pattern: #"\r?\n"#)
            separators = newline.matches(in: source, range: whole).map(\.range)
        }
        var start = 0
        var blocks: [(range: NSRange, label: String)] = []
        for separator in separators + [NSRange(location: body.length, length: 0)] {
            let range = NSRange(location: start, length: separator.location - start)
            start = NSMaxRange(separator)
            let visible = decodeEntities(body.substring(with: range)
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
            let label = visible.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " -•\u{2013}\u{2014}"))
            if !label.isEmpty { blocks.append((range, label)) }
        }

        let labels = blocks.map(\.label)
        let groups = ["Follow:": ["Instagram", "TikTok", "YouTube", "Facebook"],
                      "Merch:": ["NPR Shop"], nprAdsWizz: ["NPR Privacy Policy"]]
        var drop: Set<Int> = []
        for (index, label) in labels.enumerated() {
            if let group = groups[label], labels.dropFirst(index + 1).prefix(group.count).elementsEqual(group) {
                drop.formUnion(index...index + group.count)
            } else if label == nprAdsWizz || label.range(of: nprPromo, options: .regularExpression) != nil {
                drop.insert(index)
            }
        }
        for index in drop.sorted(by: >) { body.deleteCharacters(in: blocks[index].range) }
        return (body as String).replacingOccurrences(of: #"(?i)<li\b[^>]*>\s*</li>"#,
                                                       with: "", options: .regularExpression)
    }

    /// Standalone accessibility skip-link labels (hiddenbrain.org's
    /// "Skip to content" / "Skip to footer") flattened into body text.
    /// Whole lines only: the same words inside a sentence stay.
    static func isSkipLinkLine(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces).lowercased()
        return t == "skip to content" || t == "skip to footer"
    }

    static func stripSkipLinkLines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !isSkipLinkLine(String($0)) }
            .joined(separator: "\n")
    }

    static func plainText(from html: String?, url: String = "") -> String {
        guard let html, !html.isEmpty else { return "" }
        var text = stripNPRBoilerplate(html, url: url)
        // The promo line filter below only fires when both halves are on
        // the page (Rust parity): a lone quoted heading is prose.
        let hasPromoPair = text.contains("want to miss the best from") && text.contains("Set us as a")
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
            // The promo heading and body are whole lines here (issue #60);
            // the body may carry the bullet the list rewrite added.
            if hasPromoPair, isAndroidAuthorityPromo(line.trimmingCharacters(in: CharacterSet(charactersIn: " \t*-\u{2022}"))) { continue }
            if isSkipLinkLine(line) { continue }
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
        stripAndroidAuthorityPromo(
            stripSkipLinkLines(text).split(separator: "\n").map { ReaderBlock(isHeading: false, text: String($0)) })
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
    static func articleBlocks(fromPage source: String, url: String = "") -> [ReaderBlock] {
        let html = stripNPRBoilerplate(source, url: url)
        let host = URL(string: url)?.host?.lowercased() ?? ""
        let rule = FTRRuleStore.rules(for: host)
        let root = DOMNode.parse(html, prune: SiteRules.pruner(host: host, rule: rule))
        if SiteRules.matches(host, "theregister.com") || SiteRules.matches(host, "theregister.co.uk"),
           let story = SiteRules.registerBlocks(root) {
            return stripAndroidAuthorityPromo(story)
        }
        let generic = SiteRules.cleaned(scoredBlocks(root), host: host)
        var best = generic
        // A fivefilters body rule names the article container directly.
        // It wins when it recovers a real article at least a quarter
        // of the generic extraction's length: the generic's classic
        // failures are a longer comments section, and its sibling
        // append inflating its total with neighbouring containers —
        // often including the very container the rule names — while a
        // rule matching some short wrong node can still never take
        // the article away.
        if let rule, !rule.body.isEmpty {
            let genericLength = generic.reduce(0) { $0 + $1.text.count }
            for pattern in rule.body {
                var blocks: [ReaderBlock] = []
                for node in FTREngine.matches(root, pattern) {
                    node.emitBlocks(into: &blocks, isRoot: true)
                }
                let ruled = SiteRules.cleaned(blocks, host: host)
                let ruledLength = ruled.reduce(0) { $0 + $1.text.count }
                if ruledLength >= 200, genericLength < 200 || ruledLength * 4 >= genericLength {
                    best = ruled
                    break
                }
            }
        }
        // The publisher's own embedded copy of the article (JSON-LD
        // articleBody) beats either when it is longer: many CMSs serve
        // a script shell or a teaser as the visible page and keep the
        // whole story only in the structured data.
        if let embedded = jsonLDBlocks(fromPage: source, url: url) {
            // Scored, not longer-wins (issue #61): a clutter-heavy generic
            // extraction must not beat the publisher's own complete copy
            // just by containing more characters.
            if candidateScore(embedded, feedText: "") > candidateScore(best, feedText: "") {
                best = SiteRules.cleaned(embedded, host: host)
            }
        }
        return stripAndroidAuthorityPromo(best)
    }


    // MARK: Candidate selection (issue #61)

    /// Characters that end a sentence, for completeness checks.
    static let sentenceEnders: Set<Character> = [".", "!", "?", "\u{2026}", "\u{201D}", "\"", ":"]

    /// Significant words of a text: lowercased alphanumeric tokens of
    /// three or more characters, for story-overlap comparisons.
    static func wordSet(_ text: String) -> Set<String> {
        Set(text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 })
    }

    /// A block that is page furniture, not story: photo credits, calls to
    /// action, subscribe nags, and the promo handled in issue #60.
    static func isClutterBlock(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        if t == "skip to content" || t == "skip to footer" { return true }
        if isAndroidAuthorityPromo(text) { return true }
        for prefix in ["credit:", "photo:", "photograph:", "image:", "read more", "advertisement"] where t.hasPrefix(prefix) { return true }
        for needle in ["subscribe to our newsletter", "sign up for our newsletter", "click here to subscribe"] where t.contains(needle) { return true }
        return false
    }

    /// Whether these blocks read as a whole story, however short: enough
    /// text to be a story at all, most prose blocks ending a sentence, and
    /// (when the feed text is known) most of the feed's words present, so
    /// the candidate is the same story the feed carried. This is what lets
    /// a complete story under 200 characters be accepted (issue #61).
    static func isCompleteCandidate(_ blocks: [ReaderBlock], feedText: String) -> Bool {
        let prose = blocks.filter { !$0.isHeading }
        let total = blocks.reduce(0) { $0 + $1.text.count }
        guard total >= 40, !prose.isEmpty else { return false }
        let ended = prose.filter { block in block.text.last.map { Self.sentenceEnders.contains($0) } ?? false }.count
        guard Double(ended) * 5 >= Double(prose.count) * 3 else { return false }
        let feedWords = wordSet(feedText)
        if !feedWords.isEmpty {
            let candidateWords = wordSet(blocks.map(\.text).joined(separator: " "))
            guard Double(feedWords.intersection(candidateWords).count) * 2 >= Double(feedWords.count) else { return false }
        }
        return true
    }

    /// Scores a full-text candidate by story overlap with the feed,
    /// completeness, and clutter - never by raw character count alone
    /// (issue #61). Length helps, but it is capped, so a long partial
    /// candidate full of furniture cannot outscore a shorter complete
    /// story just by being long.
    static func candidateScore(_ blocks: [ReaderBlock], feedText: String) -> Double {
        guard !blocks.isEmpty else { return -1 }
        let text = blocks.map(\.text).joined(separator: "\n")
        var score = Double(min(text.count, 1500)) / 15.0
        let prose = blocks.filter { !$0.isHeading }
        if !prose.isEmpty {
            let ended = prose.filter { block in block.text.last.map { Self.sentenceEnders.contains($0) } ?? false }.count
            score += Double(ended) / Double(prose.count) * 40
        }
        let feedWords = wordSet(feedText)
        if !feedWords.isEmpty {
            let candidateWords = wordSet(text)
            score += Double(feedWords.intersection(candidateWords).count) / Double(feedWords.count) * 60
        }
        let clutter = blocks.filter { isClutterBlock($0.text) }.count
        if clutter > 0 {
            score -= Double(clutter) / Double(blocks.count) * 80 + Double(clutter) * 5
        }
        return score
    }

    /// The best of several candidates, by candidateScore.
    static func bestCandidate(_ candidates: [[ReaderBlock]], feedText: String) -> [ReaderBlock]? {
        candidates.max { candidateScore($0, feedText: feedText) < candidateScore($1, feedText: feedText) }
    }

    /// The article as the publisher embedded it: a JSON-LD block's
    /// articleBody (or text) field. Desktop BlindRSS reads the same
    /// fields (core/article_extractor.py _extract_json_ld_text); the
    /// longest candidate wins there too. The DOM parser skips script
    /// contents, so the blocks are found by scanning the raw page.
    static func jsonLDBlocks(fromPage html: String, url: String = "") -> [ReaderBlock]? {
        var candidates: [String] = []
        // Search the original string case-insensitively: indices from
        // a lowercased copy do not line up in the original when
        // lowercasing changes length (U+0130 İ becomes two characters),
        // so a page whose title holds such a character lost every block.
        var search = html.startIndex
        while let tagStart = html.range(of: "<script", options: .caseInsensitive, range: search..<html.endIndex) {
            guard let tagEnd = html.range(of: ">", range: tagStart.upperBound..<html.endIndex) else { break }
            let tag = html[tagStart.lowerBound..<tagEnd.upperBound]
            search = tagEnd.upperBound
            guard tag.lowercased().contains("ld+json") else { continue }
            guard let close = html.range(of: "</script", options: .caseInsensitive, range: tagEnd.upperBound..<html.endIndex) else { break }
            let raw = String(html[tagEnd.upperBound..<close.lowerBound])
            search = close.upperBound
            guard let data = raw.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            collectJSONLDText(json, into: &candidates)
        }
        var best: [ReaderBlock] = []
        var bestLength = 0
        for candidate in candidates {
            let blocks = jsonLDBlocks(fromCandidate: stripNPRBoilerplate(candidate, url: url))
            let length = blocks.reduce(0) { $0 + $1.text.count }
            if length > bestLength { best = blocks; bestLength = length }
        }
        return bestLength >= 200 || isCompleteCandidate(best, feedText: "") ? best : nil
    }

    private static func collectJSONLDText(_ value: Any, into out: inout [String]) {
        if let dict = value as? [String: Any] {
            for (key, field) in dict {
                if key == "articleBody" || key == "text", let text = field as? String, text.count >= 40 {
                    out.append(text)
                } else {
                    collectJSONLDText(field, into: &out)
                }
            }
        } else if let list = value as? [Any] {
            for item in list { collectJSONLDText(item, into: &out) }
        }
    }

    private static func jsonLDBlocks(fromCandidate candidate: String) -> [ReaderBlock] {
        var text = candidate
        // Entity-escaped markup (a Nuxt-based CMS writes &lt;p&gt;):
        // unescaped once, it is ordinary markup; left escaped, the tags
        // would be read aloud as text. Several escaped block closers
        // are required, so prose mentioning one stays prose.
        if text.range(of: "<[a-z]", options: .regularExpression) == nil,
           text.components(separatedBy: "&lt;/").count >= 4 {
            text = HTMLText.decodeEntities(text)
        }
        if text.range(of: "<[a-z]", options: .regularExpression) != nil {
            let root = DOMNode.parse(text)
            var blocks: [ReaderBlock] = []
            root.emitBlocks(into: &blocks, isRoot: true)
            return blocks
        }
        return HTMLText.blocks(fromPlainText: HTMLText.decodeEntities(text))
    }

    /// The page's AMP version, when it advertises one: the same story
    /// in far simpler markup, which rescues pages whose article only
    /// exists after scripts run.
    static func ampURL(fromPage html: String, base: String) -> URL? {
        guard let baseURL = URL(string: base) else { return nil }
        // Case-insensitive search on the original string, for the same
        // reason as jsonLDBlocks: lowercased-copy indices do not slice
        // the original when lowercasing changes length.
        var search = html.startIndex
        while let tagStart = html.range(of: "<link", options: .caseInsensitive, range: search..<html.endIndex) {
            guard let tagEnd = html.range(of: ">", range: tagStart.upperBound..<html.endIndex) else { break }
            let tag = String(html[tagStart.lowerBound..<tagEnd.upperBound])
            search = tagEnd.upperBound
            guard tag.lowercased().contains("amphtml") else { continue }
            for pattern in ["href\\s*=\\s*\"([^\"]*)\"", "href\\s*=\\s*'([^']*)'"] {
                if let match = tag.range(of: pattern, options: .regularExpression) {
                    let value = tag[match]
                    if let first = value.firstIndex(of: "\"") ?? value.firstIndex(of: "'"),
                       let last = value.lastIndex(of: "\"") ?? value.lastIndex(of: "'"), last > first {
                        let href = String(value[value.index(after: first)..<last])
                        if let url = URL(string: HTMLText.decodeEntities(href), relativeTo: baseURL)?.absoluteURL,
                           url != baseURL {
                            return url
                        }
                    }
                }
            }
        }
        return nil
    }

    /// The single-page (print / view-all) version a fivefilters
    /// single_page_link rule names for this page's host, if present.
    static func singlePageURL(fromPage html: String, pageURL: String) -> URL? {
        guard let host = URL(string: pageURL)?.host?.lowercased(),
              let rule = FTRRuleStore.rules(for: host) else { return nil }
        return ruleLink(fromPage: html, pageURL: pageURL, patterns: rule.singlePageLink)
    }

    /// The continuation page a fivefilters next_page_link rule names.
    static func nextPageURL(fromPage html: String, pageURL: String) -> URL? {
        guard let host = URL(string: pageURL)?.host?.lowercased(),
              let rule = FTRRuleStore.rules(for: host) else { return nil }
        return ruleLink(fromPage: html, pageURL: pageURL, patterns: rule.nextPageLink)
    }

    private static func ruleLink(fromPage html: String, pageURL: String, patterns: [String]) -> URL? {
        guard !patterns.isEmpty, let base = URL(string: pageURL) else { return nil }
        let root = DOMNode.parse(html)
        for pattern in patterns {
            for node in FTREngine.matches(root, pattern) {
                if let href = node.attribute("href"), !href.isEmpty,
                   let url = URL(string: HTMLText.decodeEntities(href), relativeTo: base)?.absoluteURL,
                   url != base {
                    return url
                }
            }
        }
        return nil
    }

    private static func scoredBlocks(_ root: DOMNode) -> [ReaderBlock] {
        var candidates: [DOMNode] = []
        root.collect(into: &candidates) { ["article", "main", "div", "section", "td"].contains($0.tag) }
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
            blocks = paragraphs.map(\.readerText).filter { $0.count >= 80 }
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

/// Consent-wall frameworks, by the marker their overlay containers
/// carry in class or id. The wall's legal text otherwise competes with
/// the article on length, and its buttons on link density.
private enum ConsentWalls {
    static let markers = ["onetrust", "qc-cmp", "sp_message", "didomi", "trustarc", "evidon",
                          "gdpr-consent", "consent-modal", "consent-overlay",
                          "cookie-consent", "cookie-banner", "consent-banner"]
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
    static func pruner(host: String, rule: FTRRule?) -> (DOMNode) -> Bool {
        var sections: [String] = []
        if matches(host, "rebelnews.com") { sections.append("posts-profile") }
        if matches(host, "thepostmillennial.com") { sections.append("contributions-container") }
        let sky = matches(host, "news.sky.com")
        let strips = rule?.strip ?? []
        let stripTokens = rule?.stripIDOrClass ?? []
        return { node in
            // Consent walls (OneTrust, Sourcepoint, Didomi and friends):
            // a wall of legal text and buttons over the article, in a
            // container named for the framework. Only plain containers
            // are pruned, never the elements that can hold an article.
            if ["div", "section", "aside"].contains(node.tag),
               ConsentWalls.markers.contains(where: { node.attributes.contains($0) }) {
                return true
            }
            // fivefilters strip rules for this host.
            if !stripTokens.isEmpty,
               stripTokens.contains(where: { token in
                   (node.attribute("class")?.contains(token) ?? false)
                       || (node.attribute("id")?.contains(token) ?? false)
               }) {
                return true
            }
            if !strips.isEmpty, strips.contains(where: { FTREngine.nodeMatches(node, $0) }) {
                return true
            }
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

/// The fivefilters site-config XPath subset: descendant (//) and
/// child (/) steps of a tag name or *, with predicates built from
/// @attr equality and existence, contains(), starts-with(), the
/// class-token idiom contains(concat(' ',normalize-space(@class),' '),
/// ' token '), contains(., 'text'), not(), and/or, a nested .//
/// existence test, unions with |, and a positional [n]. That covers
/// the overwhelming majority of body, strip and link patterns in
/// fivefilters/ftr-site-config. A pattern outside the subset compiles
/// to nothing and is skipped, never fatal and never half-matched.
enum FTREngine {
    struct Pattern {
        var steps: [Step] = []
        /// The [n] after a parenthesised union, (//a | //b)[n]: the nth
        /// node of the whole match set, in document order. A [n] on a
        /// step lives on that step instead (see Step.positional).
        var positional: Int?
    }

    struct Step {
        var tag: String
        var childAxis: Bool
        var predicates: [Predicate] = []
        /// A bare [n] on this step: the node must be the nth sibling
        /// element matching this step's tag and predicates, counting
        /// only element siblings (XPath position, not document order).
        var positional: Int?
    }

    indirect enum Predicate {
        case equals(String, String)
        case notEquals(String, String)
        case contains(String, String)
        case startsWith(String, String)
        case token(String, String)
        case exists(String)
        case textContains(String)
        case textEquals(String)
        case not(Predicate)
        case any([Predicate])
        case all([Predicate])
        case nested(Pattern)
    }

    /// All elements matching the pattern, in document order.
    fileprivate static func matches(_ root: DOMNode, _ pattern: String) -> [DOMNode] {
        var out: [DOMNode] = []
        for compiled in compile(pattern) {
            var nodes: [DOMNode] = []
            root.collect(into: &nodes) { nodeMatches($0, compiled) }
            if let position = compiled.positional, position >= 1, nodes.count >= position {
                nodes = [nodes[position - 1]]
            }
            out += nodes
        }
        return out
    }

    /// Whether this one element is a match (used for strip rules,
    /// evaluated while pruning, where the ancestor chain is complete).
    fileprivate static func nodeMatches(_ node: DOMNode, _ pattern: String) -> Bool {
        compile(pattern).contains { nodeMatches(node, $0) }
    }

    fileprivate static func nodeMatches(_ node: DOMNode, _ compiled: Pattern) -> Bool {
        !compiled.steps.isEmpty && matchesPath(node, compiled.steps, compiled.steps.count - 1)
    }

    private static func matchesPath(_ node: DOMNode, _ steps: [Step], _ index: Int) -> Bool {
        guard stepMatches(node, steps[index]) else { return false }
        if let position = steps[index].positional, position >= 1,
           !isNthSibling(node, step: steps[index], position: position) {
            return false
        }
        if index == 0 { return true }
        if steps[index].childAxis {
            return node.parent.map { matchesPath($0, steps, index - 1) } ?? false
        }
        var ancestor = node.parent
        while let current = ancestor {
            if matchesPath(current, steps, index - 1) { return true }
            ancestor = current.parent
        }
        return false
    }

    /// Whether this node is the nth element sibling matching the
    /// step, counting element siblings only, in document order.
    private static func isNthSibling(_ node: DOMNode, step: Step, position: Int) -> Bool {
        guard let parent = node.parent else { return false }
        var seen = 0
        for case .node(let sibling) in parent.children {
            guard stepMatches(sibling, step) else { continue }
            seen += 1
            if sibling === node { return seen == position }
        }
        return false
    }

    private static func stepMatches(_ node: DOMNode, _ step: Step) -> Bool {
        if step.tag != "*", node.tag != step.tag { return false }
        return step.predicates.allSatisfy { evaluate($0, node) }
    }

    private static func evaluate(_ predicate: Predicate, _ node: DOMNode) -> Bool {
        switch predicate {
        case .equals(let attr, let value): return node.attribute(attr) == value
        case .notEquals(let attr, let value): return node.attribute(attr) != value
        case .contains(let attr, let value): return node.attribute(attr)?.contains(value) ?? false
        case .startsWith(let attr, let value): return node.attribute(attr)?.hasPrefix(value) ?? false
        case .token(let attr, let value):
            return node.attribute(attr)?.split(whereSeparator: \.isWhitespace).contains { String($0) == value } ?? false
        case .exists(let attr): return node.attribute(attr) != nil
        case .textContains(let value): return node.text.contains(value)
        case .textEquals(let value): return node.text == value
        case .not(let inner): return !evaluate(inner, node)
        case .any(let parts): return parts.contains { evaluate($0, node) }
        case .all(let parts): return parts.allSatisfy { evaluate($0, node) }
        case .nested(let pattern):
            guard !pattern.steps.isEmpty else { return false }
            var found: [DOMNode] = []
            node.collect(into: &found) { matchesPath($0, pattern.steps, pattern.steps.count - 1) }
            return !found.isEmpty
        }
    }

    // MARK: - Parsing

    static func compile(_ pattern: String) -> [Pattern] {
        splitTopLevel(pattern, separator: "|").compactMap { compileOne($0) }
    }

    private static func compileOne(_ raw: String) -> Pattern? {
        var text = raw.trimmingCharacters(in: .whitespaces)
        // A trailing /@attr selects the attribute, not an element; the
        // caller reads the attribute off the matched element instead.
        if let suffix = text.range(of: "/@[A-Za-z_][A-Za-z0-9_.:-]*$", options: .regularExpression) {
            text = String(text[..<suffix.lowerBound])
        }
        var positional: Int?
        if text.hasPrefix("(") {
            guard let close = matchingDelimiter(text, from: text.startIndex, open: "(", close: ")") else { return nil }
            let rest = text[text.index(after: close)...].trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("[") {
                let digits = rest.dropFirst().prefix(while: { $0.isNumber })
                guard rest.dropFirst(1 + digits.count).hasPrefix("]"), let value = Int(digits) else { return nil }
                positional = value
            } else if !rest.isEmpty { return nil }
            text = String(text[text.index(after: text.startIndex)..<close])
        }
        var steps: [Step] = []
        var index = text.startIndex
        var childAxis = false
        if text.hasPrefix("//") { index = text.index(index, offsetBy: 2) }
        else if text.hasPrefix("/") { childAxis = true; index = text.index(after: index) }
        while index < text.endIndex {
            var tag = ""
            while index < text.endIndex, text[index] != "[", text[index] != "/" {
                tag.append(text[index])
                index = text.index(after: index)
            }
            tag = tag.trimmingCharacters(in: .whitespaces).lowercased()
            guard tag == "*" || (!tag.isEmpty && tag.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
            var step = Step(tag: tag, childAxis: childAxis)
            while index < text.endIndex, text[index] == "[" {
                guard let close = matchingDelimiter(text, from: index, open: "[", close: "]") else { return nil }
                let content = String(text[text.index(after: index)..<close])
                index = text.index(after: close)
                let trimmed = content.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber) {
                    // A [n] belongs to this step: div[1] is the first
                    // div child of its parent, not the first div in the
                    // document. Folding it into the pattern's positional
                    // (the old behaviour) made strip rules drop the
                    // wider set — every ul under every direct div child
                    // instead of the one under the first.
                    if step.positional == nil { step.positional = Int(trimmed) }
                    continue
                }
                guard let predicate = parsePredicate(content) else { return nil }
                step.predicates.append(predicate)
            }
            steps.append(step)
            if index >= text.endIndex { break }
            if text[index...].hasPrefix("//") {
                childAxis = false
                index = text.index(index, offsetBy: 2)
            } else if text[index] == "/" {
                childAxis = true
                index = text.index(after: index)
            } else { return nil }
        }
        guard !steps.isEmpty else { return nil }
        return Pattern(steps: steps, positional: positional)
    }

    private static func parsePredicate(_ raw: String) -> Predicate? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix(".//") || text.hasPrefix("./") {
            guard let inner = compileOne(String(text.dropFirst())) else { return nil }
            return .nested(inner)
        }
        let orParts = splitTopLevel(text, separator: " or ")
        if orParts.count > 1 {
            let parts = orParts.compactMap(parsePredicate)
            return parts.count == orParts.count ? .any(parts) : nil
        }
        let andParts = splitTopLevel(text, separator: " and ")
        if andParts.count > 1 {
            let parts = andParts.compactMap(parsePredicate)
            return parts.count == andParts.count ? .all(parts) : nil
        }
        if text.hasPrefix("not("), text.hasSuffix(")") {
            guard let inner = parsePredicate(String(text.dropFirst(4).dropLast())) else { return nil }
            return .not(inner)
        }
        if text.hasPrefix("contains("), text.hasSuffix(")") {
            let args = splitTopLevel(String(text.dropFirst("contains(".count).dropLast()), separator: ",")
            guard args.count == 2, let value = quotedValue(args[1]) else { return nil }
            let target = args[0].trimmingCharacters(in: .whitespaces)
            if target.hasPrefix("concat(") {
                // contains(concat(' ',normalize-space(@class),' '),' token ')
                guard let attr = normalizeSpaceAttribute(target) else { return nil }
                return .token(attr, value.trimmingCharacters(in: .whitespaces))
            }
            if target == "." || target == "text()" { return .textContains(value) }
            if target.hasPrefix("@") { return .contains(String(target.dropFirst()), value) }
            return nil
        }
        if text.hasPrefix("starts-with("), text.hasSuffix(")") {
            let args = splitTopLevel(String(text.dropFirst("starts-with(".count).dropLast()), separator: ",")
            guard args.count == 2, let value = quotedValue(args[1]) else { return nil }
            let target = args[0].trimmingCharacters(in: .whitespaces)
            guard target.hasPrefix("@") else { return nil }
            return .startsWith(String(target.dropFirst()), value)
        }
        if text.hasPrefix("@") {
            let body = String(text.dropFirst())
            if let range = body.range(of: "!=") {
                let name = body[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                guard let value = quotedValue(String(body[range.upperBound...])) else { return nil }
                return .notEquals(name, value)
            }
            if let range = body.range(of: "=") {
                let name = body[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                guard let value = quotedValue(String(body[range.upperBound...])) else { return nil }
                return .equals(name, value)
            }
            let name = body.trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : .exists(name)
        }
        if text.hasPrefix(".") {
            // [.='Image'] — the element's own text, compared whole.
            let body = text.dropFirst().trimmingCharacters(in: .whitespaces)
            if body.hasPrefix("="), let value = quotedValue(String(body.dropFirst())) {
                return .textEquals(value)
            }
            return nil
        }
        // A bare path ([tbody/tr/td]) is a nested existence test with
        // child steps, written without the leading dot.
        if let first = text.first, first.isLetter || first == "*",
           let inner = compileOne("/" + text) {
            return .nested(inner)
        }
        return nil
    }

    /// The attribute inside normalize-space(@attr), for the
    /// class-token concat idiom.
    private static func normalizeSpaceAttribute(_ concat: String) -> String? {
        guard let start = concat.range(of: "normalize-space(@"),
              let end = concat.range(of: ")", range: start.upperBound..<concat.endIndex) else { return nil }
        return String(concat[start.upperBound..<end.lowerBound])
    }

    /// A single- or double-quoted string's contents.
    private static func quotedValue(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard let first = text.first, first == "\"" || first == "'",
              text.count >= 2, text.last == first else { return nil }
        return String(text.dropFirst().dropLast())
    }

    /// Splits on a separator that appears outside quotes and outside
    /// any bracket nesting.
    private static func splitTopLevel(_ text: String, separator: String) -> [String] {
        let chars = Array(text)
        let needle = Array(separator)
        var parts: [String] = []
        var depth = 0
        var quote: Character?
        var start = 0
        var i = 0
        while i < chars.count {
            let char = chars[i]
            if let active = quote {
                if char == active { quote = nil }
                i += 1
                continue
            }
            if char == "\"" || char == "'" { quote = char; i += 1; continue }
            if char == "(" || char == "[" { depth += 1; i += 1; continue }
            if char == ")" || char == "]" { depth -= 1; i += 1; continue }
            if depth == 0, i + needle.count <= chars.count, Array(chars[i..<(i + needle.count)]) == needle {
                parts.append(String(chars[start..<i]))
                i += needle.count
                start = i
                continue
            }
            i += 1
        }
        parts.append(String(chars[start...]))
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The index of the delimiter closing the one at `from`, skipping
    /// quoted stretches.
    private static func matchingDelimiter(_ text: String, from: String.Index, open: Character, close: Character) -> String.Index? {
        var depth = 0
        var quote: Character?
        var index = from
        while index < text.endIndex {
            let char = text[index]
            if let active = quote {
                if char == active { quote = nil }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == open {
                depth += 1
            } else if char == close {
                depth -= 1
                if depth == 0 { return index }
            }
            index = text.index(after: index)
        }
        return nil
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
    /// The start tag's attribute text verbatim, for the site-rule
    /// engine: rule patterns match on any attribute (data-*, itemprop,
    /// href), with values in their original case.
    let rawAttributes: String
    private var parsedAttributes: [String: String]?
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

    init(tag: String, attributes: String, rawAttributes: String = "") {
        self.tag = tag
        self.attributes = attributes
        self.rawAttributes = rawAttributes
    }

    /// One attribute's value by name (the name match is
    /// case-insensitive, the value is verbatim), or nil when absent.
    func attribute(_ name: String) -> String? {
        if parsedAttributes == nil { parsedAttributes = Self.parseAttributes(rawAttributes) }
        return parsedAttributes?[name.lowercased()]
    }

    private static func parseAttributes(_ raw: String) -> [String: String] {
        var out: [String: String] = [:]
        let chars = Array(raw)
        var i = 0
        while i < chars.count {
            while i < chars.count, chars[i].isWhitespace || chars[i] == "/" { i += 1 }
            guard i < chars.count else { break }
            var name = ""
            while i < chars.count, !chars[i].isWhitespace, chars[i] != "=", chars[i] != "/", chars[i] != ">" {
                name.append(chars[i]); i += 1
            }
            while i < chars.count, chars[i].isWhitespace { i += 1 }
            var value = ""
            if i < chars.count, chars[i] == "=" {
                i += 1
                while i < chars.count, chars[i].isWhitespace { i += 1 }
                if i < chars.count, chars[i] == "\"" || chars[i] == "'" {
                    let quote = chars[i]; i += 1
                    while i < chars.count, chars[i] != quote { value.append(chars[i]); i += 1 }
                    i += 1
                } else {
                    while i < chars.count, !chars[i].isWhitespace, chars[i] != ">" { value.append(chars[i]); i += 1 }
                }
            }
            if !name.isEmpty, out[name.lowercased()] == nil { out[name.lowercased()] = value }
        }
        return out
    }

    private static let blockTags: Set<String> = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "li", "blockquote", "pre", "dd", "dt"]
    /// Containers that hold other containers: a node containing one of
    /// these is walked through, not read as one block of text.
    private static let containerTags: Set<String> = ["div", "section", "article", "main", "table", "thead", "tbody", "tfoot", "ul", "ol",
                                                     "figure", "form", "fieldset", "td", "tr"]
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
        let root = DOMNode(tag: "#root", attributes: "", rawAttributes: "")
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
            // Void elements carry no children and never go on the stack,
            // but they stay in the tree with their attributes: rule
            // patterns match on them (a single-page //link, an img
            // strip), and dropping them made those rules dead. br and
            // input are handled above and never reach this branch.
            if voidTags.contains(name) {
                let rawAttributes = String(decoding: bytes[(nameStart + name.utf8.count)..<tagEnd], as: UTF8.self)
                let node = DOMNode(tag: name, attributes: classAndID(rawAttributes), rawAttributes: rawAttributes)
                if !droppedTags.contains(name) {
                    node.parent = stack[stack.count - 1]
                    stack[stack.count - 1].children.append(.node(node))
                }
                continue
            }
            let rawAttributes = String(decoding: bytes[(nameStart + name.utf8.count)..<tagEnd], as: UTF8.self)
            if closesParagraph.contains(name), stack.count > 1, stack[stack.count - 1].tag == "p" {
                stack.removeLast()
            }
            if name == "li", let open = stack.lastIndex(where: { ["li", "ul", "ol"].contains($0.tag) }),
               stack[open].tag == "li" {
                stack.removeSubrange(open...)
            }
            let node = DOMNode(tag: name, attributes: classAndID(rawAttributes), rawAttributes: rawAttributes)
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

    /// Text for the reader: like `text`, but honouring the presentation
    /// settings the feed path already applies (issue #62) - link targets
    /// after link text when reader.links is on, and [Image: alt] when
    /// reader.altText is on. Scoring keeps using `text`, so the settings
    /// never change which container wins.
    var readerText: String {
        var parts: [String] = []
        appendReaderText(to: &parts)
        return HTMLText.decodeEntities(parts.joined()).split(separator: Self.lineBreak)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private func appendReaderText(to parts: inout [String]) {
        for child in children {
            switch child {
            case .text(let string): parts.append(string)
            case .node(let node):
                if node.tag == "img" {
                    if HTMLText.presentationAltText, let alt = node.attribute("alt"),
                       !alt.trimmingCharacters(in: .whitespaces).isEmpty {
                        parts.append("[Image: \(alt)]")
                    }
                    continue
                }
                node.appendReaderText(to: &parts)
                if node.tag == "a", HTMLText.presentationLinks,
                   let href = node.attribute("href"), href.hasPrefix("http") {
                    parts.append(" (\(href))")
                }
            }
        }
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
        // Paragraph-less bodies: prose held directly by a container with
        // no block markup inside it — older CMSs, table layouts,
        // newsletter web views, div-and-<br> writing. It scored zero and
        // lost to any page chrome with real <p> tags. This is
        // Readability's div-to-paragraph step, as scoring: the
        // container's own text counts when no descendant already scored
        // it, so the same words are never counted twice.
        if paragraphScore == 0, !hasBlockDescendant,
           ["div", "section", "article", "main", "td", "li", "dd", "dt", "span"].contains(tag),
           !["p", "blockquote", "pre"].contains(parent?.tag ?? "") {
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
        // A table row is one reader block joining its cells (issue #62):
        // read cell by cell, the row/column association is lost, and the
        // short-cell filter below would drop most cells ("12", "36")
        // entirely. A row of header cells is a heading for the rotor.
        if tag == "tr" {
            var cells: [String] = []
            var allHeaders = true
            for case .node(let cell) in children where cell.tag == "td" || cell.tag == "th" {
                let cellText = cell.readerText.replacingOccurrences(of: "\n", with: " ")
                if !cellText.isEmpty { cells.append(cellText) }
                if cell.tag != "th" { allHeaders = false }
            }
            if !cells.isEmpty {
                blocks.append(ReaderBlock(isHeading: allHeaders, text: cells.joined(separator: " | ")))
            }
            return
        }
        if Self.blockTags.contains(tag), !hasBlockDescendant {
            let text = self.readerText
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
        // A container holding prose directly, with no block markup and
        // no inner container inside it (the paragraph-less bodies
        // measure() now scores): its own text is the content, and
        // recursing would drop it, since text children are only read
        // out by the block branch above. Inline children (links, spans,
        // emphasis) are part of the text, not containers.
        if !hasBlockDescendant, !Self.blockTags.contains(tag),
           !children.contains(where: { child in
               if case .node(let node) = child { return Self.containerTags.contains(node.tag) }
               return false
           }) {
            let text = self.readerText
            if !text.isEmpty, blocks.last?.text != text, linkLength * 2 <= textLength {
                for line in text.split(separator: "\n") {
                    let line = String(line)
                    if line.count >= 25 || (line.last.map { ".!?,\"\u{201D}:".contains($0) } ?? false) {
                        blocks.append(ReaderBlock(isHeading: false, text: line))
                    }
                }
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


/// A shared deadline for one full-text recovery (issue #63): Miniflux,
/// the direct fetch, its AMP/single-page/pagination steps and every
/// fallback share it, so a chain of slow sources cannot stretch a single
/// article's recovery without bound.
struct FullTextDeadline {
    /// Continuation pages followed for one article, at most.
    static let paginationLimit = 3
    let start: Date
    let limit: TimeInterval
    init(limit: TimeInterval, start: Date = Date()) {
        self.limit = limit
        self.start = start
    }
    func remaining(now: Date = Date()) -> TimeInterval {
        max(0, limit - now.timeIntervalSince(start))
    }
    var isExpired: Bool { remaining() <= 0 }
}

/// Which article URLs may be sent to a third-party recovery service at
/// all, and in what form (issue #63): public http(s) URLs only, with any
/// embedded credentials, the query and the fragment removed - a
/// user/password, tracking parameters and signed tokens in a URL are the
/// article reader's business, not a stranger's.
enum RecoveryPolicy {
    static func isPublicURL(_ url: String) -> Bool {
        guard let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = parsed.host?.lowercased() else { return false }
        // A trailing dot is the same host (localhost., printer.local.),
        // so it must not slip past the checks below.
        var host = rawHost
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local")
            || host.hasSuffix(".lan") || host.hasSuffix(".home")
            || host.hasSuffix(".internal") { return false }
        if let ip = ipv4(host) {
            switch ip[0] {
            case 0, 10, 127: return false
            case 169: return ip[1] != 254
            case 172: return !(16...31).contains(ip[1])
            case 192: return ip[1] != 168
            case 100: return !(64...127).contains(ip[1])
            default: return ip[0] < 224
            }
        }
        if host.contains(":") { // IPv6 literal
            return !(host.hasPrefix("::1") || host.hasPrefix("fe8") || host.hasPrefix("fe9")
                     || host.hasPrefix("fea") || host.hasPrefix("feb") || host.hasPrefix("fc") || host.hasPrefix("fd"))
        }
        // Digits and dots that are not a valid IPv4 address (1.2.3.999,
        // 2130706433) are address spellings, not public names, and a
        // single label (http://nas/story) is an intranet name.
        if host.allSatisfy({ $0.isNumber || $0 == "." }) { return false }
        return host.contains(".")
    }

    /// The URL as a recovery service may see it: scheme, host, port and
    /// path only - or nil when the URL is not public at all.
    static func sanitizedURL(_ url: String) -> String? {
        guard isPublicURL(url), var parts = URLComponents(string: url) else { return nil }
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        return parts.url?.absoluteString
    }

    private static func ipv4(_ host: String) -> [Int]? {
        let pieces = host.split(separator: ".")
        guard pieces.count == 4 else { return nil }
        let values = pieces.map { Int($0) }
        guard values.allSatisfy({ $0 != nil }) else { return nil }
        let octets = values.map { $0! }
        return octets.allSatisfy { (0...255).contains($0) } ? octets : nil
    }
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
        // AWS WAF (issue #63): the JavaScript challenge (AwsWafIntegration
        // and its token cookie) and the CAPTCHA challenge (captcha.awswaf.com,
        // gokuProps, the challenge container) both escaped detection - the
        // markers are specific to WAF machinery, so an article *about* AWS
        // WAF, which never carries them, is not gated.
        "awswaf.com", "awswafintegration", "gokuprops", "awscaptcha", "challenge-container",
    ]

    static func looksGated(_ page: String) -> Bool {
        let lower = page.lowercased()
        guard gateMarkers.contains(where: { lower.contains($0) }) else { return false }
        if page.utf8.count < 60_000 { return true }
        // A challenge page can be padded past any size bar with scripts
        // and styles, but it still has almost nothing to read. A real
        // article page that merely carries a security script (or quotes
        // a challenge) has plenty of visible text, so size alone must
        // neither acquit the first nor convict the second.
        return HTMLText.plainText(from: page).count < 1_500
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
        // Finding 1: the looked-up URL is disclosed to archive.org, so
        // private or tokenised article/feed URLs fail closed here and
        // the full-text fallback simply moves on without this source.
        guard PodcastArchive.isUsableFeedURL(url) else { return nil }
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
        // Finding 1: only archive.org-family snapshot URLs are ever
        // fetched from this lookup answer; anything else is dropped.
        return [raw, snap].compactMap(URL.init(string:))
            .filter { url in url.host.map(PodcastArchive.isArchiveHost) == true }
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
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
