// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation

/// Sky News podcast resolution, ported from the desktop core/sky.py
/// (Android SkyPodcast.kt is the same port).
///
/// Sky RSS items carry an image enclosure even for podcast articles.
/// The feed summary links to a Podfollow series page; the episode
/// audio lives in that series' own RSS feed. Resolution follows that
/// link, fetches the series feed, and attaches the enclosure of the
/// episode whose title matches the article title exactly after
/// normalization. Zero matches, multiple matches, a non-audio
/// enclosure, or any fetch failure attaches nothing: the caller then
/// drops the image enclosure so no broken Play or Download action is
/// offered for it.
enum SkyPodcast {
    private static let audioExts = [".mp3", ".m4a", ".opus", ".ogg", ".wav"]
    private static let imageExts = [".jpg", ".jpeg", ".png", ".gif", ".webp"]

    static func hostOf(_ url: String) -> String {
        URLComponents(string: url.trimmingCharacters(in: .whitespaces))?.host?.lowercased() ?? ""
    }

    static func isSkyNewsURL(_ url: String) -> Bool { hostOf(url) == "news.sky.com" }

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let re = regex(pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = re.firstMatch(in: text, range: range),
              let r = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    private static func validHTTPS(_ raw: String, hosts: Set<String>?) -> String? {
        var u = raw.trimmingCharacters(in: .whitespaces)
        while let last = u.last, ".,)];".contains(last) { u.removeLast() }
        guard let parts = URLComponents(string: u),
              parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        if let hosts, !hosts.contains(host) { return nil }
        return u
    }

    /// First Podfollow series link in page or summary HTML. HTTPS on
    /// podfollow.com only: the link comes from untrusted feed
    /// summaries, so nothing else from the summary is ever fetched by
    /// the resolver.
    static func podfollowURL(_ html: String) -> String? {
        let decoded = HTMLText.decodeEntities(html)
        guard let re = regex(#"https://(?:www\.)?podfollow\.com/[^\s"'<>]+"#) else { return nil }
        let range = NSRange(decoded.startIndex..., in: decoded)
        for match in re.matches(in: decoded, range: range) {
            guard let r = Range(match.range, in: decoded) else { continue }
            if let valid = validHTTPS(String(decoded[r]), hosts: ["podfollow.com", "www.podfollow.com"]) {
                return valid
            }
        }
        return nil
    }

    static func normaliseFeedURL(_ raw: String) -> String? {
        var u = raw.trimmingCharacters(in: .whitespaces)
        if u.lowercased().hasPrefix("pcast://") { u = "https://" + String(u.dropFirst(8)) }
        return validHTTPS(u, hosts: nil)
    }

    /// The series feed address from a Podfollow page: its JSON-LD
    /// webFeed entry first, else the explicit pcast:// podcast-feed
    /// link (a Podfollow page carries many other service links that
    /// are not feeds).
    static func podcastFeedURL(_ podfollowHTML: String) -> String? {
        if let raw = firstMatch(#""webFeed"\s*:\s*"([^"]+)""#, in: podfollowHTML),
           let url = normaliseFeedURL(raw) { return url }
        if let raw = firstMatch(#"(pcast://[^\s"'<>]+)"#, in: podfollowHTML),
           let url = normaliseFeedURL(raw) { return url }
        return nil
    }

    /// Desktop _normalise_title: entities decoded, curly quotes
    /// straightened, whitespace collapsed, case-folded.
    static func normalizeTitle(_ title: String) -> String {
        let decoded = HTMLText.decodeEntities(title)
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
        return decoded.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }

    static func pathOf(_ url: String?) -> String {
        guard let url, !url.isEmpty else { return "" }
        if let path = URLComponents(string: url.trimmingCharacters(in: .whitespaces))?.path { return path.lowercased() }
        return url.split(separator: "?", maxSplits: 1).first.map(String.init)?.lowercased() ?? ""
    }

    static func isAudioMedia(_ url: String?, type: String?) -> Bool {
        let t = (type ?? "").split(separator: ";", maxSplits: 1).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        return t.hasPrefix("audio/") || audioExts.contains(where: { pathOf(url).hasSuffix($0) })
    }

    static func isImageMedia(_ url: String?, type: String?) -> Bool {
        let t = (type ?? "").split(separator: ";", maxSplits: 1).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        if t.hasPrefix("image/") { return true }
        // Extension-based only when no declared type says otherwise.
        return t.isEmpty && imageExts.contains(where: { pathOf(url).hasSuffix($0) })
    }

    /// The single episode matching the normalized target title, when
    /// its enclosure is audio. No match or an ambiguous match attaches
    /// nothing.
    static func matchEpisode(targetTitle: String, episodes: [SkyEpisode]) -> (url: String, type: String)? {
        let target = normalizeTitle(targetTitle)
        guard !target.isEmpty else { return nil }
        let matches = episodes.filter { normalizeTitle($0.title) == target }
        guard matches.count == 1 else { return nil }
        let episode = matches[0]
        guard isAudioMedia(episode.mediaURL, type: episode.mediaType),
              let url = episode.mediaURL, !url.isEmpty else { return nil }
        let declared = (episode.mediaType ?? "").split(separator: ";", maxSplits: 1).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        return (url, declared.hasPrefix("audio/") ? declared : "audio/mpeg")
    }

    /// Cap on article-page fetches per refreshed batch, so the
    /// no-summary-link fallback can never fan out to a Sky story page
    /// per item.
    static let maxArticlePageFetches = 5

    /// Indexes into a parsed batch whose article page may be fetched
    /// for a Podfollow link when the summary carries none. Ordinary
    /// Sky news also carries an image enclosure, and desktop gives it
    /// no extra requests, so the item must also say it is a podcast
    /// (title, summary, content, or address). Items whose summary
    /// already links Podfollow resolve without an article fetch, and
    /// non-Sky or already-audio items never qualify. Feed order,
    /// capped.
    static func articleFallbackIndexes(_ entries: [ParsedEntry], maxFetches: Int = maxArticlePageFetches) -> [Int] {
        guard maxFetches > 0 else { return [] }
        var out: [Int] = []
        for (idx, entry) in entries.enumerated() {
            if out.count >= maxFetches { break }
            guard isSkyNewsURL(entry.link), !isAudioMedia(entry.mediaURL, type: entry.mediaType),
                  isImageMedia(entry.mediaURL, type: entry.mediaType) else { continue }
            if podfollowURL(entry.contentHTML + "\n" + (entry.summaryHTML ?? "")) != nil { continue }
            let text = (entry.title + "\n" + (entry.summaryHTML ?? "") + "\n" + entry.contentHTML + "\n" + entry.link).lowercased()
            if !text.contains("podcast") { continue }
            out.append(idx)
        }
        return out
    }

    /// Whether an entry takes part in Sky resolution at all: a Sky
    /// item that is not already audio and either carries an image
    /// enclosure or links a Podfollow series from its text.
    static func isCandidate(_ entry: ParsedEntry) -> Bool {
        isSkyNewsURL(entry.link) && !isAudioMedia(entry.mediaURL, type: entry.mediaType)
            && (isImageMedia(entry.mediaURL, type: entry.mediaType)
                || podfollowURL(entry.contentHTML + "\n" + (entry.summaryHTML ?? "")) != nil)
    }

    /// Desired media for a Sky item after resolution: the resolved
    /// audio, else nothing when the current enclosure is an image (a
    /// thumbnail is not a playable episode), else the current
    /// enclosure unchanged.
    static func desiredMedia(mediaURL: String?, mediaType: String?,
                             resolved: (url: String, type: String)?) -> (url: String?, type: String?) {
        if let resolved { return (resolved.url, resolved.type) }
        if isImageMedia(mediaURL, type: mediaType) { return (nil, nil) }
        return (mediaURL, mediaType)
    }

    /// h1 text, else og:title, from an article page fetched as a
    /// fallback.
    static func articleTitle(_ html: String) -> String {
        if let raw = firstMatch(#"<h1[^>]*>(.*?)</h1>"#, in: html) {
            let text = HTMLText.decodeEntities(raw.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression))
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if !text.isEmpty { return text }
        }
        if let raw = firstMatch(#"<meta[^>]+property\s*=\s*"og:title"[^>]+content\s*=\s*"([^"]*)""#, in: html) {
            return HTMLText.decodeEntities(raw).trimmingCharacters(in: .whitespaces)
        }
        if let raw = firstMatch(#"<meta[^>]+content\s*=\s*"([^"]*)"[^>]+property\s*=\s*"og:title""#, in: html) {
            return HTMLText.decodeEntities(raw).trimmingCharacters(in: .whitespaces)
        }
        return ""
    }

    /// Production fetch for the resolver: HTTPS only, never carries
    /// stored cookies, size-capped. Returns the body as text.
    static func liveFetch(_ urlString: String) async -> String? {
        guard let url = URL(string: urlString), url.scheme?.lowercased() == "https" else { return nil }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 30
        request.setValue("BlindRSS-iOS/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
              data.count <= 2_000_000 else { return nil }
        return String(bytes: data, encoding: .utf8) ?? String(bytes: data, encoding: .isoLatin1)
    }
}

/// One episode of a Podfollow series feed, for title matching.
struct SkyEpisode: Equatable, Sendable {
    var title: String
    var mediaURL: String?
    var mediaType: String?
}

/// Follows Podfollow -> series feed -> matching episode. The fetcher
/// is injected (production: SkyPodcast.liveFetch; tests: a fixture
/// map). Series feeds are parsed once per series URL for the life of
/// this resolver, so a feed refresh with many Sky podcast items
/// fetches each series once. Every failure degrades to nil;
/// resolution never throws into a refresh.
final class SkyResolver {
    private let fetch: (String) async -> String?
    private var seriesCache: [String: [SkyEpisode]] = [:]
    private var podfollowCache: [String: [SkyEpisode]] = [:]

    init(fetch: @escaping (String) async -> String?) { self.fetch = fetch }

    func resolve(articleURL: String, title: String, htmlHint: String = "") async -> (url: String, type: String)? {
        guard SkyPodcast.isSkyNewsURL(articleURL) else { return nil }
        var pageHTML = htmlHint
        var podfollow = SkyPodcast.podfollowURL(pageHTML)
        if podfollow == nil {
            guard let fetched = await fetch(articleURL) else { return nil }
            pageHTML = fetched
            podfollow = SkyPodcast.podfollowURL(pageHTML)
        }
        guard let podfollow else { return nil }
        let target = title.trimmingCharacters(in: .whitespaces).isEmpty
            ? SkyPodcast.articleTitle(pageHTML) : title
        guard !SkyPodcast.normalizeTitle(target).isEmpty else { return nil }
        guard let episodes = await seriesEpisodes(podfollowURL: podfollow) else { return nil }
        return SkyPodcast.matchEpisode(targetTitle: target, episodes: episodes)
    }

    private func seriesEpisodes(podfollowURL: String) async -> [SkyEpisode]? {
        if let cached = podfollowCache[podfollowURL] { return cached }
        guard let page = await fetch(podfollowURL),
              let feedURL = SkyPodcast.podcastFeedURL(page) else { return nil }
        if let cached = seriesCache[feedURL] {
            podfollowCache[podfollowURL] = cached
            return cached
        }
        var episodes: [SkyEpisode] = []
        if let xml = await fetch(feedURL), let feedURLValue = URL(string: feedURL),
           let parsed = try? FeedParser.parse(data: Data(xml.utf8), sourceURL: feedURLValue) {
            episodes = parsed.entries.map {
                SkyEpisode(title: $0.title, mediaURL: $0.mediaURL, mediaType: $0.mediaType)
            }
        }
        seriesCache[feedURL] = episodes
        podfollowCache[podfollowURL] = episodes
        return episodes
    }
}
