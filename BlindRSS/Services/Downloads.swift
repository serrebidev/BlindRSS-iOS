// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import AVFoundation
import Foundation
import Observation
import Speech

/// Media downloads (desktop Downloading Media). Files land in
/// Documents/Downloads so downloaded episodes play offline and can use
/// the equalizer engine player.
enum DownloadService {
    /// Resolved and created once, not on every lookup.
    static let downloadsDirectory: URL = {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func localURL(for article: Article) -> URL? {
        guard let name = article.localFileName else { return nil }
        let url = downloadsDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func download(article: Article) async throws {
        guard let media = article.mediaURL, let url = URL(string: media) else { return }
        let (temp, _) = try await URLSession.shared.download(from: url)
        let ext = url.pathExtension.isEmpty ? "mp3" : url.pathExtension
        let safeID = article.id.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let name = "\(safeID).\(ext)"
        let dest = downloadsDirectory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: temp, to: dest)
        article.localFileName = name
        Announcer.announce("Downloaded \(article.title).")
    }

    /// Downloads a resolved stream URL (a YouTubeKit-resolved YouTube
    /// stream) against an existing article, so the download attaches
    /// to the article the user is reading.
    static func downloadStream(url: URL, for article: Article) async throws {
        let (temp, _) = try await URLSession.shared.download(from: url)
        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
        let safeID = article.id.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let name = "\(safeID).\(ext)"
        let dest = downloadsDirectory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: temp, to: dest)
        article.localFileName = name
        Announcer.announce("Downloaded \(article.title).")
    }

    static func removeDownload(article: Article) {
        if let name = article.localFileName {
            try? FileManager.default.removeItem(at: downloadsDirectory.appendingPathComponent(name))
        }
        article.localFileName = nil
        Announcer.announce("Download removed.")
    }
}

/// Full-text recovery (desktop Full-Text Article Recovery) and feed
/// discovery (desktop Detecting Feeds on a Page).
enum FullTextService {
    enum Failure: LocalizedError, Equatable {
        case noLink
        case httpStatus(Int)
        case noArticle
        case notLonger

        var errorDescription: String? {
            switch self {
            case .noLink: return "This article has no web page to fetch."
            case .httpStatus(let code): return "The site refused the request, HTTP \(code)."
            case .noArticle: return "Could not find the article text on its web page."
            case .notLonger: return "The feed already has the full article."
            }
        }
    }

    /// Recovers the complete article as reader paragraphs. Miniflux articles
    /// ask the server first, whose extractor also handles sites that block
    /// apps (Android does the same); otherwise the page is fetched as Safari
    /// would and the article is pulled out of it. Takes plain values, not
    /// the Article: this runs off the main actor, where SwiftData models
    /// must not be read.
    /// The recovered article, and the page's video when the page is a
    /// news video (its soundtrack, transcribed, is then the text).
    struct FullText {
        var blocks: [ReaderBlock]
        var videoURL: URL?
    }

    /// Injectable so tests read their own log file, never the device one.
    static var rssLog: RSSLogStore = .shared

    /// Recovery with its failures in the RSS log. "The feed already
    /// has the full article" and "no web page" are answers, not
    /// failures, and stay out; a refusing site or a page nothing
    /// could be pulled from is exactly what a bug report needs.
    /// Reader, prefetch, and Siri all come through here, and the
    /// log coalesces repeats of the same article inside a day.
    static func fetchFullText(articleID: String, url: String, feedText: String,
                              transcribeVideo: Bool = false) async throws -> FullText {
        do {
            return try await recoverFullText(articleID: articleID, url: url, feedText: feedText,
                                             transcribeVideo: transcribeVideo)
        } catch let failure as Failure {
            if failure != .notLonger, failure != .noLink {
                rssLog.record(category: .fullText, failed: true, url: url,
                              message: failure.localizedDescription)
            }
            throw failure
        } catch {
            // A cancelled prefetch is the app changing its mind, not a
            // site failing anyone.
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                rssLog.record(category: .fullText, failed: true, url: url,
                              message: error.localizedDescription)
            }
            throw error
        }
    }

    /// `transcribeVideo` is for the reader and Apple Intelligence asking
    /// directly: a video page with only a caption of text yields the
    /// caption plus an on-device transcript of the video (iOS 26 speech
    /// recognition), and the video itself so it can be played. List
    /// prefetching leaves it off and never downloads video.
    private static func recoverFullText(articleID: String, url: String, feedText: String,
                                        transcribeVideo: Bool = false) async throws -> FullText {
        FTRRuleStore.refreshIfStale()
        // One deadline for the whole recovery (issue #63): every source
        // and fallback below shares it.
        let deadline = FullTextDeadline(limit: 90)
        // A direct MP3 has no page to scrape, but its ID3 tag often carries
        // the complete show notes (desktop embedded_id3_metadata).
        if ID3Notes.isMP3(url), let mediaURL = URL(string: url) {
            let blocks = await id3Notes(mediaURL, deadline: deadline).map(ID3Notes.blocks) ?? []
            guard textLength(blocks) > 0 else { throw Failure.noArticle }
            guard textLength(blocks) > feedText.count else { throw Failure.notLonger }
            return FullText(blocks: blocks)
        }
        var best: [ReaderBlock] = []
        var candidates: [[ReaderBlock]] = []
        var page: String?
        if articleID.hasPrefix("miniflux:"), let config = HostedConfig.load(), config.kind == .miniflux,
           let html = try? await minifluxContent(entryID: String(articleID.dropFirst("miniflux:".count)), config: config, deadline: deadline) {
            best = HTMLText.articleBlocks(fromPage: html, url: url)
            if !best.isEmpty { candidates.append(best) }
        }
        // Every source is compared, however long the server extraction is:
        // a long Miniflux result can still be a partial story, and length
        // alone must not block the publisher comparison (issue #61). The
        // winner is chosen by HTMLText.candidateScore (story overlap,
        // completeness, clutter), not by character count.
        var directError: Error?
        do {
            if let pageURL = URL(string: url), pageURL.scheme?.hasPrefix("http") == true {
                do {
                    var html = try await fetchPage(pageURL, deadline: deadline)
                    if FetchFallbacks.looksGated(html) { throw Failure.noArticle }
                    var currentURL = url
                    // A fivefilters single_page_link names the whole
                    // article on one page (a print or view-all version);
                    // when a rule names one, extract that page instead.
                    if !deadline.isExpired, let single = HTMLText.singlePageURL(fromPage: html, pageURL: url),
                       let singleHTML = try? await fetchPage(single, deadline: deadline), !FetchFallbacks.looksGated(singleHTML) {
                        html = singleHTML
                        currentURL = single.absoluteString
                    }
                    page = html
                    var direct = HTMLText.articleBlocks(fromPage: html, url: url)
                    // The AMP version is the same story in far simpler
                    // markup; it rescues pages whose article only
                    // exists after scripts run.
                    if textLength(direct) < 200, !deadline.isExpired, let amp = HTMLText.ampURL(fromPage: html, base: currentURL),
                       let ampHTML = try? await fetchPage(amp, deadline: deadline), !FetchFallbacks.looksGated(ampHTML) {
                        let ampBlocks = HTMLText.articleBlocks(fromPage: ampHTML, url: url)
                        if textLength(ampBlocks) > textLength(direct) { direct = ampBlocks }
                    }
                    // A fivefilters next_page_link continues a split
                    // article; append up to three continuation pages,
                    // skipping anything already read.
                    if textLength(direct) >= 200 {
                        var seen = Set(direct.map(\.text))
                        var visited: Set<String> = [url, currentURL]
                        var currentHTML = html
                        for _ in 0..<FullTextDeadline.paginationLimit {
                            guard !deadline.isExpired,
                                  let next = HTMLText.nextPageURL(fromPage: currentHTML, pageURL: currentURL),
                                  !visited.contains(next.absoluteString),
                                  let nextHTML = try? await fetchPage(next, deadline: deadline),
                                  !FetchFallbacks.looksGated(nextHTML) else { break }
                            visited.insert(next.absoluteString)
                            let fresh = HTMLText.articleBlocks(fromPage: nextHTML, url: url)
                                .filter { !seen.contains($0.text) }
                            if fresh.isEmpty { break }
                            fresh.forEach { seen.insert($0.text) }
                            direct += fresh
                            currentHTML = nextHTML
                            currentURL = next.absoluteString
                        }
                    }
                    if !direct.isEmpty { candidates.append(direct) }
                } catch { directError = error }
                // Blocked or unreadable: the desktop fallback chain, but
                // only when no candidate so far is acceptable (issue #61).
                if !candidates.contains(where: { isAcceptable($0, feedText: feedText) }),
                   !transcribeVideo || page == nil {
                    // Third-party recovery is opt-in only, public URLs
                    // only, and the services never see the query string
                    // (issue #63). Without it the feed fallback below is
                    // preserved untouched when recovery cannot run.
                    if Self.thirdPartyRecoveryEnabled, !deadline.isExpired,
                       let recoveryURL = RecoveryPolicy.sanitizedURL(url) {
                        let recovered = await fallbackBlocks(url: recoveryURL, deadline: deadline)
                        if !recovered.isEmpty { candidates.append(recovered) }
                    }
                }
            } else if best.isEmpty {
                throw Failure.noLink
            }
        }
        best = HTMLText.bestCandidate(candidates, feedText: feedText) ?? []
        let length = textLength(best)
        // A video page (Reuters wire video on The Globe and Mail, for
        // one) has nothing to extract but its caption, which the feed
        // already sent; the words are in the video.
        if transcribeVideo, length < 200 || length <= feedText.count,
           let page, let videoURL = HTMLText.pageVideoURL(fromPage: page) {
            var blocks = length > feedText.count || feedText.isEmpty ? best : HTMLText.blocks(fromPlainText: feedText)
            if let transcript = await VideoTranscriber.transcript(of: videoURL, language: HTMLText.pageLanguage(fromPage: page)),
               !transcript.isEmpty {
                blocks.append(ReaderBlock(isHeading: true, text: "Video transcript"))
                blocks += transcript
            } else {
                blocks.append(ReaderBlock(isHeading: false, text:
                    "This article is a video with no written text. Use Play to listen to it. A transcript needs iOS 26 or later and speech recognition for the video's language."))
            }
            return FullText(blocks: blocks, videoURL: videoURL)
        }
        guard isAcceptable(best, feedText: feedText) else { throw (directError as? Failure) ?? Failure.noArticle }
        // The feed already carrying the whole story is only a loss when
        // the winner does not outscore the feed itself: a complete short
        // story can be shorter than its own teaser-wrapped feed body.
        let feedBlocks = HTMLText.blocks(fromPlainText: feedText)
        guard length > feedText.count
                || HTMLText.candidateScore(best, feedText: feedText) > HTMLText.candidateScore(feedBlocks, feedText: feedText)
        else { throw Failure.notLonger }
        return FullText(blocks: best)
    }

    /// Desktop _fetch_page fallbacks, live sources first: Sky's translate
    /// proxy, the Jina and Smry readers, then the Wayback Machine. Each
    /// body is re-checked so a gate served by a fallback is never shown.
    /// Whether the user has opted in to third-party full-text recovery
    /// (Settings, Reading). Off by default: recovery services receive
    /// the article URL, so sending it is the user's choice (issue #63).
    static var thirdPartyRecoveryEnabled: Bool {
        UserDefaults.standard.bool(forKey: "fullText.thirdPartyRecovery")
    }

    private static func fallbackBlocks(url: String, deadline: FullTextDeadline) async -> [ReaderBlock] {
        func body(_ target: URL?, accept: String = "text/html,application/xhtml+xml") async -> String? {
            guard let target, !deadline.isExpired else { return nil }
            var request = URLRequest(url: target)
            // Fallback fetches (finding 1): never carry stored cookies
            // to fallback or archive hosts.
            request.httpShouldHandleCookies = false
            request.timeoutInterval = min(30, deadline.remaining())
            request.setValue(accept, forHTTPHeaderField: "Accept")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false else { return nil }
            let text = decodePage(data, charset: response.textEncodingName)
            return text.isEmpty || FetchFallbacks.looksGated(text) ? nil : text
        }
        if let html = await body(FetchFallbacks.skyTranslateURL(url)) {
            let blocks = HTMLText.articleBlocks(fromPage: html, url: url)
            if textLength(blocks) >= 200 { return blocks }
        }
        if let markdown = await body(FetchFallbacks.jinaURL(url), accept: "text/plain, text/markdown, */*;q=0.8") {
            let blocks = HTMLText.blocks(fromPlainText: HTMLText.stripNPRBoilerplate(FetchFallbacks.jinaText(markdown), url: url))
            if textLength(blocks) >= 200 { return blocks }
        }
        if let stream = await body(FetchFallbacks.smryURL(url), accept: "text/event-stream, application/json;q=0.9, */*;q=0.8"),
           let text = FetchFallbacks.smryText(stream) {
            return HTMLText.blocks(fromPlainText: HTMLText.stripNPRBoilerplate(text, url: url))
        }
        // The lookup goes through body() like every other fallback, so
        // it checks the shared deadline, is timed out by what is left
        // of it, and must answer 2xx (issue #63).
        if let lookup = await body(FetchFallbacks.waybackLookupURL(url), accept: "application/json"),
           let data = lookup.data(using: .utf8) {
            for snapshot in FetchFallbacks.waybackSnapshots(data) {
                if let html = await body(snapshot) {
                    let blocks = HTMLText.articleBlocks(fromPage: html, url: url)
                    if textLength(blocks) >= 200 { return blocks }
                }
            }
        }
        return []
    }

    /// One ranged request: the 10-byte header, then only the declared tag.
    private static func id3Notes(_ url: URL, deadline: FullTextDeadline) async -> ID3Notes.Notes? {
        guard !deadline.isExpired else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = min(20, deadline.remaining())
        request.setValue("bytes=0-\(ID3Notes.maxTag - 1)", forHTTPHeaderField: "Range")
        guard let (stream, response) = try? await URLSession.shared.bytes(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false else { return nil }
        var tag: [UInt8] = []
        var total = ID3Notes.maxTag
        do {
            for try await byte in stream {
                tag.append(byte)
                if tag.count == 10 {
                    total = ID3Notes.tagLength(tag)
                    if total == 0 { return nil }
                }
                if tag.count >= total { break }
            }
        } catch { return nil }
        return tag.count >= total ? ID3Notes.parse(tag) : nil
    }

    private static func textLength(_ blocks: [ReaderBlock]) -> Int {
        blocks.reduce(0) { $0 + $1.text.count }
    }

    /// A candidate worth showing: the old 200-character bar, or a
    /// complete short story by HTMLText.isCompleteCandidate (issue #61).
    private static func isAcceptable(_ blocks: [ReaderBlock], feedText: String) -> Bool {
        textLength(blocks) >= 200 || HTMLText.isCompleteCandidate(blocks, feedText: feedText)
    }

    /// Miniflux "fetch original content" (GET /v1/entries/{id}/fetch-content).
    private static func minifluxContent(entryID: String, config: HostedConfig,
                                        deadline: FullTextDeadline) async throws -> String {
        // Under the shared deadline like every other source (issue #63):
        // a slow server extraction must not spend time the chain no
        // longer has. Same credential rule as HostedSync.request (#13):
        // the Miniflux token only ever goes to a secure base URL.
        guard !deadline.isExpired else { throw Failure.noArticle }
        guard let base = HostedSync.requestBaseURL(for: config),
              let url = URL(string: "\(base)/v1/entries/\(entryID)/fetch-content") else { throw Failure.noLink }
        var request = URLRequest(url: url)
        request.timeoutInterval = min(30, deadline.remaining())
        request.setValue(config.token, forHTTPHeaderField: "X-Auth-Token")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw Failure.httpStatus(http.statusCode)
        }
        return try JSONDecoder().decode(MinifluxFetchedContent.self, from: data).content
    }

    private static func fetchPage(_ url: URL, deadline: FullTextDeadline? = nil) async throws -> String {
        var request = URLRequest(url: url)
        request.timeoutInterval = deadline.map { min(30, max(1, $0.remaining())) } ?? 30
        // The old "BlindRSS-iOS/0.1" agent got 403 and bot-check pages from
        // many news sites, and their text was then shown as the article.
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw Failure.httpStatus(http.statusCode)
        }
        return decodePage(data, charset: response.textEncodingName)
    }

    /// The declared charset, then UTF-8, then Windows Latin. UTF-8 only
    /// used to make every non-UTF-8 page fail.
    private static func decodePage(_ data: Data, charset: String?) -> String {
        if let charset {
            let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if encoding != kCFStringEncodingInvalidId,
               let text = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))) {
                return text
            }
        }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(decoding: data, as: UTF8.self)
    }

    /// Finds feed URLs advertised by a web page via link rel=alternate.
    static func discoverFeeds(pageURL: URL) async -> [(title: String, url: URL)] {
        guard let (data, response) = try? await URLSession.shared.data(from: pageURL) else { return [] }
        let html = decodePage(data, charset: response.textEncodingName)
        var results: [(String, URL)] = []
        let lower = html.lowercased()
        var searchRange = lower.startIndex..<lower.endIndex
        while let linkStart = lower.range(of: "<link", range: searchRange) {
            guard let linkEnd = lower.range(of: ">", range: linkStart.upperBound..<lower.endIndex) else { break }
            let tag = String(html[linkStart.lowerBound..<linkEnd.upperBound])
            searchRange = linkEnd.upperBound..<lower.endIndex
            let tagLower = tag.lowercased()
            guard tagLower.contains("alternate"),
                  tagLower.contains("rss") || tagLower.contains("atom") || tagLower.contains("feed") else { continue }
            if let href = attribute("href", in: tag),
               let url = URL(string: href, relativeTo: pageURL) {
                results.append((attribute("title", in: tag) ?? url.absoluteString, url.absoluteURL))
            }
        }
        // Common well-known feed paths as a fallback.
        if results.isEmpty {
            for path in ["/feed", "/rss", "/feed.xml", "/rss.xml", "/atom.xml"] {
                if let url = URL(string: pageURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path) {
                    results.append((path, url))
                }
            }
        }
        return results
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let range = tag.range(of: "\(name)=", options: .caseInsensitive) else { return nil }
        let rest = tag[range.upperBound...]
        if let first = rest.first, first == "\"" || first == "'" {
            let afterQuote = rest.dropFirst()
            return afterQuote.split(separator: first).first.map(String.init)
        }
        return rest.split(separator: " ").first.map(String.init)
    }
}

/// On-device speech-to-text of a video's soundtrack (iOS 26
/// SpeechAnalyzer). The video is downloaded to a temporary file, its
/// audio exported to M4A, and transcribed in the page's language, or
/// the device language when that is not supported. Nothing leaves the
/// device but the video download.
enum VideoTranscriber {
    static func transcript(of videoURL: URL, language: String?) async -> [ReaderBlock]? {
        guard #available(iOS 26, *) else { return nil }
        let temporary = FileManager.default.temporaryDirectory
        let video = temporary.appendingPathComponent(UUID().uuidString + ".mp4")
        let audio = temporary.appendingPathComponent(UUID().uuidString + ".m4a")
        defer {
            try? FileManager.default.removeItem(at: video)
            try? FileManager.default.removeItem(at: audio)
        }
        do {
            let locale: Locale
            if let language, let match = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) {
                locale = match
            } else if let match = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) {
                locale = match
            } else {
                return nil
            }
            var request = URLRequest(url: videoURL)
            request.timeoutInterval = 60
            let (downloaded, response) = try await URLSession.shared.download(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            try FileManager.default.moveItem(at: downloaded, to: video)
            guard let export = AVAssetExportSession(asset: AVURLAsset(url: video), presetName: AVAssetExportPresetAppleM4A) else {
                return nil
            }
            try await export.export(to: audio, as: .m4a)

            let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
            if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await install.downloadAndInstall()
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            async let phrases = transcriber.results.reduce(into: [String]()) { list, result in
                if result.isFinal { list.append(String(result.text.characters)) }
            }
            // Finishing (or cancelling) the analyzer ends the results
            // sequence, so the reduce above always returns.
            do {
                if let end = try await analyzer.analyzeSequence(from: AVAudioFile(forReading: audio)) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
            return HTMLText.paragraphs(fromPhrases: try await phrases)
        } catch {
            return nil
        }
    }
}

private struct MinifluxFetchedContent: Decodable {
    let content: String
}

/// Session cache of recovered full text, shared by the article list
/// (which reads the full text at the end of each row's announcement)
/// and the reader (which then opens with the text already loaded).
/// Stores reader blocks; the spoken form joins them in order.
@MainActor
@Observable
final class FullTextCache {
    static let shared = FullTextCache()

    private(set) var blocksByID: [String: [ReaderBlock]] = [:]
    /// The reader settings each entry was extracted under. Links, image
    /// descriptions, bullets, and quote markers are baked into the
    /// blocks, so an entry made under other settings is stale and is
    /// fetched again (issue #62: turning reader.links or reader.altText
    /// on showed no change for articles already prefetched).
    private var settingsByID: [String: String] = [:]
    private var order: [String] = []
    private var inFlight: Set<String> = []
    private let limit = 200

    func blocks(for articleID: String) -> [ReaderBlock]? {
        settingsByID[articleID] == HTMLText.presentationSignature ? blocksByID[articleID] : nil
    }

    func spokenText(for articleID: String) -> String? {
        blocks(for: articleID).map { $0.map(\.text).joined(separator: "\n") }
    }

    func store(_ blocks: [ReaderBlock], for articleID: String,
               settings: String = HTMLText.presentationSignature) {
        if blocksByID[articleID] == nil { order.append(articleID) }
        blocksByID[articleID] = blocks
        settingsByID[articleID] = settings
        while order.count > limit {
            let evicted = order.removeFirst()
            blocksByID.removeValue(forKey: evicted)
            settingsByID.removeValue(forKey: evicted)
        }
    }

    /// Fetches in the background when needed. When the feed already
    /// carries the full article (the fetch reports notLonger), the feed
    /// text itself is cached as the full text, so the list announcement
    /// and the reader both use the longest version available. Failures
    /// stay silent here; the reader's Fetch Full Text button reports
    /// them when the user asks directly.
    func prefetch(articleID: String, url: String, feedText: String) {
        guard blocks(for: articleID) == nil, !inFlight.contains(articleID) else { return }
        inFlight.insert(articleID)
        let settings = HTMLText.presentationSignature
        Task {
            defer { inFlight.remove(articleID) }
            do {
                store(try await FullTextService.fetchFullText(articleID: articleID, url: url, feedText: feedText).blocks,
                      for: articleID, settings: settings)
            } catch FullTextService.Failure.notLonger {
                store(HTMLText.blocks(fromPlainText: feedText), for: articleID, settings: settings)
            } catch {}
        }
    }
}
