// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation
import SwiftUI
import WebKit

/// YouTube handling (desktop YouTube Videos). Channel and playlist RSS
/// feeds already parse as normal feeds. A video article plays in the
/// embedded player (yt-dlp has no iOS equivalent), and chapters are
/// parsed from timestamp lines in the description.
enum YouTubeService {
    // MARK: Transcript (desktop YouTube Transcript section, #15)

    private static let innertubeKey = "AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8"
    private static let innertubeClientVersion = "2.20251010.01.00"

    /// One caption track from a player response. `languageCode` is the
    /// raw tag ("" when YouTube sends none); a `-orig` suffix marks the
    /// spoken-language original, and a `tlang` query value marks a
    /// machine translation into that language.
    struct CaptionTrack: Equatable, Sendable {
        var baseURL: String
        var languageCode: String
        var kind: String
        var name: String
        var translationLanguage: String?

        var isASR: Bool { kind == "asr" }
        var isOriginal: Bool { YouTubeService.normalizedLanguageTag(languageCode).isEmpty == false && rawLanguageCodeHasOrigSuffix }
        private var rawLanguageCodeHasOrigSuffix: Bool {
            languageCode.lowercased().hasSuffix("-orig")
        }
        /// Language without the `-orig` suffix, lowercased.
        var displayLanguage: String { YouTubeService.normalizedLanguageTag(languageCode) }
        /// json3 URL for this track (the separator matches the URLs
        /// YouTube sends, which always carry a query string).
        var json3URL: URL? { URL(string: baseURL + "&fmt=json3") }
    }

    struct TranscriptResult: Equatable, Sendable {
        var paragraphs: [String]
        var track: CaptionTrack?
        var attempts: Int
    }

    /// The device's preferred languages as normalized tags, best first.
    /// #13 (translation target) may land in parallel; this slice does
    /// not depend on it and uses the system preference list only.
    static var preferredLanguageTags: [String] {
        normalizedPreferredLanguages(Locale.preferredLanguages)
    }

    static func normalizedPreferredLanguages(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.compactMap { raw -> String? in
            let tag = normalizedLanguageTag(raw)
            guard !tag.isEmpty, seen.insert(tag).inserted else { return nil }
            return tag
        }
    }

    static func normalizedLanguageTag(_ value: String) -> String {
        var tag = value.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: "_", with: "-")
        if tag.hasSuffix("-orig") { tag = String(tag.dropLast(5)) }
        return tag.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// How well `code` fits `wanted`: 0 same tag, 1 same script for a
    /// region-implied Chinese script, 2 the bare base language,
    /// 3 another variant of it; nil when unrelated (desktop parity).
    static func languageMatchScore(code: String, wanted: String) -> Int? {
        let code = normalizedLanguageTag(code)
        let wanted = normalizedLanguageTag(wanted)
        guard !code.isEmpty, !wanted.isEmpty else { return nil }
        if code == wanted { return 0 }
        let zhScript: [String: String] = ["zh-tw": "zh-hant", "zh-hk": "zh-hant",
                                          "zh-mo": "zh-hant", "zh-cn": "zh-hans", "zh-sg": "zh-hans"]
        if code == zhScript[wanted] { return 1 }
        let base = wanted.split(separator: "-").first.map(String.init) ?? wanted
        if code == base { return 2 }
        return code.split(separator: "-").first.map(String.init) == base ? 3 : nil
    }

    /// Caption tracks best first for `preferred` (#15): matching authored
    /// track, then matching automatic track, then the untranslated
    /// original, then a machine translation into a preferred language,
    /// then any remaining track. Translations into other languages are
    /// never offered (desktop parity). Duplicate URLs collapse.
    static func rankedCaptionTracks(_ tracks: [CaptionTrack],
                                    preferredLanguages: [String]) -> [CaptionTrack] {
        let preferred = normalizedPreferredLanguages(preferredLanguages.isEmpty ? ["en"] : preferredLanguages)
        struct Scored { var track: CaptionTrack; var tier: Int; var preferredIndex: Int; var score: Int; var order: Int }
        var scored: [Scored] = []
        for (order, track) in tracks.enumerated() {
            func bestMatch(_ code: String) -> (index: Int, score: Int)? {
                var best: (Int, Int)?
                for (index, wanted) in preferred.enumerated() {
                    guard let score = languageMatchScore(code: code, wanted: wanted) else { continue }
                    if best == nil || index < best!.0 || (index == best!.0 && score < best!.1) { best = (index, score) }
                }
                return best.map { (index: $0.0, score: $0.1) }
            }
            let entry: Scored
            if let translation = track.translationLanguage {
                guard let match = bestMatch(translation) else { continue }
                entry = Scored(track: track, tier: 3, preferredIndex: match.index, score: match.score, order: order)
            } else if let match = bestMatch(track.languageCode) {
                entry = Scored(track: track, tier: track.isASR ? 1 : 0,
                               preferredIndex: match.index, score: match.score, order: order)
            } else if track.isOriginal {
                entry = Scored(track: track, tier: 2, preferredIndex: 0, score: 0, order: order)
            } else {
                entry = Scored(track: track, tier: 4, preferredIndex: 0, score: 0, order: order)
            }
            scored.append(entry)
        }
        // `Bool` is not `Comparable`, so the ASR flag rides along as
        // 0/1 (authored before automatic, matching the old ordering).
        let sorted = scored.sorted {
            ($0.tier, $0.preferredIndex, $0.score, $0.track.isASR ? 1 : 0, $0.order)
                < ($1.tier, $1.preferredIndex, $1.score, $1.track.isASR ? 1 : 0, $1.order)
        }
        var seenURLs = Set<String>()
        return sorted.compactMap { seenURLs.insert($0.track.baseURL).inserted ? $0.track : nil }
    }

    /// Lists caption tracks (authored, automatic, translations) from a
    /// player response's caption tracklist.
    static func captionTracks(fromPlayerResponse data: Data) -> [CaptionTrack] {
        guard let root = jsonObject(data) as? [String: Any],
              let captions = root["captions"] as? [String: Any],
              let renderer = captions["playerCaptionsTracklistRenderer"] as? [String: Any] else { return [] }
        func track(from dict: [String: Any]) -> CaptionTrack? {
            guard let base = dict["baseUrl"] as? String, !base.isEmpty else { return nil }
            let language = (dict["languageCode"] as? String) ?? ""
            let translated = URL(string: base).flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first(where: { $0.name == "tlang" })?.value
            return CaptionTrack(baseURL: base, languageCode: language,
                                kind: (dict["kind"] as? String) ?? "",
                                name: runsText(dict["name"]),
                                translationLanguage: translated.map(normalizedLanguageTag))
        }
        var result: [CaptionTrack] = []
        for raw in (renderer["captionTracks"] as? [[String: Any]]) ?? [] {
            if let track = track(from: raw) { result.append(track) }
        }
        for raw in (renderer["translationTracks"] as? [[String: Any]]) ?? [] {
            let dict = (raw["captionTrack"] as? [String: Any]) ?? raw
            if let track = track(from: dict) { result.append(track) }
        }
        return result
    }

    /// Spoken description of the track that supplied a transcript, for
    /// the reader's announcement of which captions were used (#15).
    static func spokenDescription(for track: CaptionTrack) -> String {
        func displayName(_ tag: String) -> String {
            Locale(identifier: "en").localizedString(forLanguageCode: tag) ?? tag.uppercased()
        }
        let tag = track.translationLanguage ?? track.displayLanguage
        let base = tag.isEmpty ? "YouTube captions" : "\(displayName(tag)) captions"
        var suffix = ""
        if track.isASR { suffix += ", automatic" }
        if track.translationLanguage != nil { suffix += ", translated by YouTube" }
        return base + suffix
    }

    /// Tries ranked tracks in order until one fetches and parses to
    /// non-empty paragraphs, bounded to `maxAttempts` fetches. The
    /// fetch closure owns the network and returns [] on any failure.
    static func loadTranscript(tracks: [CaptionTrack], preferredLanguages: [String],
                               maxAttempts: Int = 3,
                               fetch: (CaptionTrack) async -> [String]) async -> TranscriptResult {
        let ranked = rankedCaptionTracks(tracks, preferredLanguages: preferredLanguages)
        var attempts = 0
        var firstTried: CaptionTrack?
        for track in ranked {
            guard attempts < maxAttempts else { break }
            attempts += 1
            if firstTried == nil { firstTried = track }
            let paragraphs = await fetch(track)
            if !paragraphs.isEmpty { return TranscriptResult(paragraphs: paragraphs, track: track, attempts: attempts) }
        }
        return TranscriptResult(paragraphs: [], track: firstTried, attempts: attempts)
    }

    /// Fetches the video's captions through the keyless Innertube route
    /// the desktop uses: player response, ranked caption tracks, json3
    /// timed text. Reports which track supplied the paragraphs.
    static func transcript(videoID: String,
                           preferredLanguages: [String] = Locale.preferredLanguages) async -> TranscriptResult {
        guard let data = await playerResponseData(videoID: videoID, preferredLanguages: preferredLanguages) else {
            return TranscriptResult(paragraphs: [], track: nil, attempts: 0)
        }
        return await loadTranscript(tracks: captionTracks(fromPlayerResponse: data),
                                     preferredLanguages: preferredLanguages) { track in
            guard let url = track.json3URL else { return [] }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            guard let (captionData, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            return parseTranscriptJSON3(captionData)
        }
    }

    /// Paragraphs only, for callers that do not report the track.
    static func transcriptParagraphs(videoID: String) async -> [String] {
        await transcript(videoID: videoID).paragraphs
    }

    /// Best caption track URL from a player response (#15 ranking,
    /// system preferred languages). Appends fmt=json3.
    static func captionTrackURL(fromPlayerResponse data: Data) -> URL? {
        rankedCaptionTracks(captionTracks(fromPlayerResponse: data),
                            preferredLanguages: Locale.preferredLanguages).first?.json3URL
    }

    /// json3 timed text -> readable paragraphs: each event's segments
    /// joined, music markers dropped, events accumulated into a
    /// paragraph until a sentence ends past 200 characters.
    static func parseTranscriptJSON3(_ data: Data) -> [String] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let events = root["events"] as? [[String: Any]] else { return [] }
        var lines: [String] = []
        for event in events {
            guard let segs = event["segs"] as? [[String: Any]] else { continue }
            let text = segs.compactMap { $0["utf8"] as? String }.joined()
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, !(text.hasPrefix("[") && text.hasSuffix("]")) else { continue }
            lines.append(text)
        }
        var paragraphs: [String] = []
        var current = ""
        for line in lines {
            current = current.isEmpty ? line : current + " " + line
            if current.count >= 200, let last = current.last, ".!?".contains(last) {
                paragraphs.append(current)
                current = ""
            }
        }
        if !current.isEmpty { paragraphs.append(current) }
        return paragraphs
    }

    // MARK: Video Search (desktop Video Search)

    struct VideoResult: Identifiable, Equatable, Sendable {
        var videoID: String
        var title: String
        var channel: String
        var durationText: String
        var publishedText: String
        var id: String { videoID }
        var watchURL: String { "https://www.youtube.com/watch?v=\(videoID)" }
    }

    /// Parses an Innertube search or browse response into video
    /// results. Search answers with videoRenderer items; account
    /// browse feeds (Subscriptions, Home) answer with TV grid items
    /// (gridVideoRenderer) and rich items wrapping a videoRenderer.
    /// Shelves and ads carry neither and are skipped.
    static func parseSearchResults(_ data: Data) -> [VideoResult] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        var renderers: [[String: Any]] = []
        func collect(_ value: Any?) {
            guard let dict = value as? [String: Any] else {
                if let array = value as? [Any] { array.forEach(collect) }
                return
            }
            if let renderer = dict["videoRenderer"] as? [String: Any] { renderers.append(renderer) }
            if let grid = dict["gridVideoRenderer"] as? [String: Any] { renderers.append(grid) }
            for child in dict.values { collect(child) }
        }
        collect(root["contents"])
        collect(root["onResponseReceivedActions"])
        var seen = Set<String>()
        return renderers.compactMap { renderer in
            guard let id = renderer["videoId"] as? String, !id.isEmpty, seen.insert(id).inserted else { return nil }
            func runsText(_ key: String) -> String {
                let container = renderer[key] as? [String: Any]
                let runs = container?["runs"] as? [[String: Any]] ?? []
                let joined = runs.compactMap { $0["text"] as? String }.joined()
                if !joined.isEmpty { return joined }
                return (container?["simpleText"] as? String) ?? ""
            }
            // Grid items carry the duration in a thumbnail overlay
            // instead of a lengthText field.
            var duration = runsText("lengthText")
            if duration.isEmpty,
               let overlays = renderer["thumbnailOverlays"] as? [[String: Any]] {
                for overlay in overlays {
                    if let status = overlay["thumbnailOverlayTimeStatusRenderer"] as? [String: Any],
                       let text = status["text"] as? [String: Any],
                       let simple = text["simpleText"] as? String { duration = simple; break }
                }
            }
            let channel = runsText("longBylineText").isEmpty ? runsText("shortBylineText") : runsText("longBylineText")
            return VideoResult(videoID: id,
                               title: runsText("title").isEmpty ? id : runsText("title"),
                               channel: channel,
                               durationText: duration,
                               publishedText: runsText("publishedTimeText"))
        }
    }

    /// Keyless video search through the same public Innertube client
    /// the transcript fetch uses (the desktop searches with yt-dlp;
    /// Innertube's search endpoint is the iOS route, research 0.1.13).
    static func searchVideos(term: String) async -> [VideoResult] {
        var request = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/search?key=AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "query": term,
            "context": ["client": ["clientName": "WEB", "clientVersion": "2.20251010.01.00", "hl": "en"]],
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return parseSearchResults(data)
    }

    static func videoID(from urlString: String) -> String? {
        guard let url = URL(string: urlString), let host = url.host else { return nil }
        if host.contains("youtu.be") { return url.lastPathComponent }
        if host.contains("youtube.com") {
            if url.pathComponents.contains("shorts"), let last = url.pathComponents.last { return last }
            if let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
               let v = query.first(where: { $0.name == "v" })?.value { return v }
        }
        return nil
    }

    static func isYouTube(_ urlString: String) -> Bool { videoID(from: urlString) != nil }

    // MARK: Shared Innertube helpers

    static func jsonObject(_ data: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: data)
    }

    /// Every value stored under `key` anywhere in the tree (the desktop
    /// `_find_values`: a matched value is not searched again).
    static func findValues(_ node: Any?, key: String) -> [Any] {
        var out: [Any] = []
        func visit(_ value: Any?) {
            if let dict = value as? [String: Any] {
                if let found = dict[key] { out.append(found) } else { dict.values.forEach(visit) }
            } else if let array = value as? [Any] {
                array.forEach(visit)
            }
        }
        visit(node)
        return out
    }

    /// Text of an Innertube text object: simpleText, else joined runs.
    static func runsText(_ node: Any?) -> String {
        guard let dict = node as? [String: Any] else { return "" }
        if let simple = dict["simpleText"] as? String { return simple }
        let runs = dict["runs"] as? [[String: Any]] ?? []
        return runs.compactMap { $0["text"] as? String }.joined()
    }

    private static func innertubeContext(preferredLanguages: [String]) -> [String: Any] {
        let first = preferredLanguages.first.map(normalizedLanguageTag) ?? ""
        let hl = first.isEmpty ? "en" : first
        return ["clientName": "WEB", "clientVersion": innertubeClientVersion, "hl": hl]
    }

    /// One bounded Innertube POST to a pinned youtube.com endpoint.
    static func innertubePost(endpoint: String, body: [String: Any]) async -> Data? {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/\(endpoint)?key=\(innertubeKey)") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    static func playerResponseData(videoID: String, preferredLanguages: [String]) async -> Data? {
        await innertubePost(endpoint: "player", body: [
            "videoId": videoID,
            "context": ["client": innertubeContext(preferredLanguages: preferredLanguages)],
            "contentCheckOk": true, "racyCheckOk": true,
        ])
    }

    static func nextResponseData(videoID: String, preferredLanguages: [String],
                                 continuation: String? = nil) async -> Data? {
        var body: [String: Any] = [
            "videoId": videoID,
            "context": ["client": innertubeContext(preferredLanguages: preferredLanguages)],
        ]
        if let continuation { body["continuation"] = continuation }
        return await innertubePost(endpoint: "next", body: body)
    }

    // MARK: Chapters (#15)

    /// Validates raw (start, title) pairs the desktop way: drop unknown
    /// or out-of-range starts, sort, dedupe equal starts, default titles.
    static func validatedChapters(pairs: [(start: Double?, title: String)],
                                  duration: Double? = nil) -> [Chapter] {
        let usable = pairs.compactMap { pair -> (Double, String)? in
            guard let start = pair.start, start >= 0 else { return nil }
            if let duration, duration > 0, start > duration { return nil }
            let title = pair.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return (start, title.isEmpty ? "Chapter" : title)
        }.sorted(by: { $0.0 < $1.0 })
        var seen = Set<Double>()
        var result: [Chapter] = []
        for (start, title) in usable {
            guard seen.insert(start).inserted else { continue }
            result.append(Chapter(id: "yt-\(start)-\(result.count)", start: start, title: title))
        }
        return result
    }

    private static func chapterPairs(fromChapterEntries entries: [Any]) -> [(Double?, String)] {
        entries.map { entry in
            guard let dict = entry as? [String: Any] else { return (nil, "") }
            let renderer = (dict["chapterRenderer"] as? [String: Any]) ?? dict
            let millis = (renderer["timeRangeStartMillis"] as? NSNumber)?.doubleValue
                ?? (renderer["timeRangeStartMillis"] as? String).flatMap(Double.init)
            return (millis.map { $0 / 1000 }, runsText(renderer["title"]))
        }
    }

    /// Structured player chapters from a watch-next response, in the
    /// desktop's source order: chaptered player bar, the markers map
    /// (DESCRIPTION_CHAPTERS, then AUTO_CHAPTERS, then others), then
    /// the key-moments engagement panel. Empty when none are usable.
    static func structuredChapters(fromNextResponse data: Data, duration: Double? = nil) -> [Chapter] {
        guard let root = jsonObject(data) else { return [] }
        var candidates: [[(Double?, String)]] = []
        let overlays = (root as? [String: Any])?["playerOverlays"]
        for bar in findValues(overlays, key: "chapteredPlayerBarRenderer") {
            if let dict = bar as? [String: Any], let chapters = dict["chapters"] as? [Any] {
                candidates.append(chapterPairs(fromChapterEntries: chapters))
            }
        }
        var byKey: [String: [(Double?, String)]] = [:]
        var keyOrder: [String] = []
        for markersMap in findValues(overlays, key: "markersMap") {
            for entry in (markersMap as? [Any]) ?? [] {
                guard let dict = entry as? [String: Any],
                      let value = dict["value"] as? [String: Any],
                      let chapters = value["chapters"] as? [Any] else { continue }
                let key = (dict["key"] as? String) ?? ""
                if byKey[key] == nil { keyOrder.append(key) }
                byKey[key] = chapterPairs(fromChapterEntries: chapters)
            }
        }
        for key in ["DESCRIPTION_CHAPTERS", "AUTO_CHAPTERS"] + keyOrder {
            if let pairs = byKey[key] { candidates.append(pairs) }
        }
        for candidate in candidates {
            let chapters = validatedChapters(pairs: candidate, duration: duration)
            if !chapters.isEmpty { return chapters }
        }
        let panels = (root as? [String: Any])?["engagementPanels"]
        for list in findValues(panels, key: "macroMarkersListRenderer") {
            let items = findValues((list as? [String: Any])?["contents"], key: "macroMarkersListItemRenderer")
            let pairs: [(Double?, String)] = items.map { item in
                let dict = item as? [String: Any] ?? [:]
                return (parseClock(runsText(dict["timeDescription"])), runsText(dict["title"]))
            }
            let chapters = validatedChapters(pairs: pairs, duration: duration)
            if !chapters.isEmpty { return chapters }
        }
        return []
    }

    /// Clock text ("12:34", "1:02:03", or bare seconds) to seconds.
    static func parseClock(_ value: String) -> Double? {
        let parts = value.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard (1...3).contains(parts.count) else { return nil }
        var seconds = 0.0
        for part in parts {
            guard let partValue = Int(part) else { return nil }
            seconds = seconds * 60 + Double(partValue)
        }
        return seconds
    }

    /// Description timestamps ("0:00 Intro" or "Intro 0:00" lines),
    /// validated, deduped, and sorted. Fallback when structured
    /// player markers are unavailable (#15).
    static func chapters(fromDescription text: String, duration: Double? = nil) -> [Chapter] {
        var pairs: [(Double?, String)] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine).trimmingCharacters(in: .whitespaces)
            while let first = line.first, "-•*·#>".contains(first) {
                line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            guard !line.isEmpty else { continue }
            let fields = line.split(separator: " ", maxSplits: 1).map(String.init)
            if fields.count == 2, let start = parseTimestamp(fields[0]) {
                pairs.append((start, fields[1]))
                continue
            }
            // Title-first line: the timestamp is the last token.
            if let range = line.range(of: " ", options: .backwards) {
                let token = String(line[range.upperBound...])
                let title = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty, let start = parseTimestamp(token) { pairs.append((start, title)) }
            }
        }
        return validatedChapters(pairs: pairs, duration: duration)
    }

    private static func parseTimestamp(_ value: String) -> Double? {
        let parts = value.split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var values: [Int] = []
        for part in parts {
            guard (1...2).contains(part.count), let number = Int(part), part.allSatisfy(\.isNumber) else { return nil }
            values.append(number)
        }
        guard values.last! < 60, values.count == 2 || values[1] < 60 else { return nil }
        return values.reduce(0.0) { $0 * 60 + Double($1) }
    }

    /// Structured chapters preferred, description timestamps as the
    /// fallback (#15). One watch-next request, plus one player request
    /// only when description timestamps need its length to validate.
    static func fetchChapters(videoID: String,
                              preferredLanguages: [String] = Locale.preferredLanguages) async -> [Chapter] {
        func playerDescriptionAndDuration() async -> (text: String, duration: Double?) {
            guard let data = await playerResponseData(videoID: videoID, preferredLanguages: preferredLanguages),
                  let root = jsonObject(data) as? [String: Any],
                  let details = root["videoDetails"] as? [String: Any] else { return ("", nil) }
            let duration = (details["lengthSeconds"] as? String).flatMap(Double.init)
                ?? (details["lengthSeconds"] as? NSNumber)?.doubleValue
            return ((details["shortDescription"] as? String) ?? "", duration.flatMap { $0 > 0 ? $0 : nil })
        }
        guard let nextData = await nextResponseData(videoID: videoID, preferredLanguages: preferredLanguages) else {
            let player = await playerDescriptionAndDuration()
            return chapters(fromDescription: player.text, duration: player.duration)
        }
        let structured = structuredChapters(fromNextResponse: nextData)
        if !structured.isEmpty { return structured }
        let descriptions = findValues(jsonObject(nextData), key: "attributedDescription")
        let nextText = descriptions.compactMap { ($0 as? [String: Any])?["content"] as? String }.joined(separator: "\n")
        if chapters(fromDescription: nextText).isEmpty {
            let player = await playerDescriptionAndDuration()
            return chapters(fromDescription: player.text, duration: player.duration)
        }
        let player = await playerDescriptionAndDuration()
        let text = player.text.isEmpty ? nextText : player.text
        let validated = chapters(fromDescription: text, duration: player.duration)
        return validated.isEmpty ? chapters(fromDescription: nextText) : validated
    }

    // MARK: Comments (#15)

    /// A public comment with its attributed replies nested under it.
    struct YouTubeComment: Equatable, Sendable {
        var id: String
        var author: String
        var text: String
        var publishedText: String
        var replies: [YouTubeComment]
    }

    /// One comment flattened for the VoiceOver reader list.
    struct YouTubeCommentLine: Equatable, Sendable, Identifiable {
        var id: String
        var author: String
        var text: String
        var depth: Int
        var publishedText: String
        var spokenLabel: String {
            let kind = depth == 0 ? "Comment" : "Reply level \(depth)"
            return "\(kind) by \(author): \(text)"
        }
    }

    struct YouTubeCommentsResult: Equatable, Sendable {
        var lines: [YouTubeCommentLine]
        var commentsDisabled: Bool
        var isComplete: Bool
        /// Spoken explanation when the result is incomplete (#15).
        var limitNote: String?
    }

    /// One parsed Innertube comments page.
    struct YouTubeCommentsPage {
        var threads: [YouTubeComment]
        var continuationToken: String?
        var replyContinuations: [(threadID: String, token: String)]
        var commentsDisabled: Bool
        var reportedReplyCounts: [String: Int]
    }

    private static func collapsedText(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func replyRenderers(in dict: [String: Any]) -> [[String: Any]] {
        var container = dict["replies"] as? [String: Any]
        if container == nil, let nested = dict["commentRepliesRenderer"] as? [String: Any] {
            container = nested
        }
        guard let renderer = (container?["commentRepliesRenderer"] as? [String: Any]) ?? container,
              let contents = renderer["contents"] as? [Any] else { return [] }
        return contents.compactMap { ($0 as? [String: Any])?["commentRenderer"] as? [String: Any] }
    }

    private static func commentNode(from renderer: [String: Any],
                                    extraReplyRenderers: [[String: Any]] = []) -> YouTubeComment? {
        let text = collapsedText(runsText(renderer["contentText"]))
        guard !text.isEmpty else { return nil }
        let authorText = collapsedText(runsText(renderer["authorText"]))
        let author = authorText.isEmpty ? "Unknown author" : authorText
        let id = (renderer["commentId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "\(author)|\(text)"
        var replies: [YouTubeComment] = []
        for replyRenderer in replyRenderers(in: renderer) + extraReplyRenderers {
            if let reply = commentNode(from: replyRenderer) { replies.append(reply) }
        }
        return YouTubeComment(id: id, author: author, text: text,
                              publishedText: runsText(renderer["publishedTimeText"]),
                              replies: replies)
    }

    private static func reportedReplyCount(in thread: [String: Any], renderer: [String: Any]) -> Int? {
        for value in [thread["replyCount"], renderer["replyCount"]] {
            if let number = value as? NSNumber { return number.intValue }
            if let string = value as? String, let parsed = Int(string) { return parsed }
        }
        return nil
    }

    /// Parses one watch-next or continuation response: comment threads
    /// with embedded replies, the page continuation token, per-thread
    /// reply continuation tokens, and the comments-off marker.
    static func parseCommentsPage(_ data: Data) -> YouTubeCommentsPage {
        let root = jsonObject(data)
        var threads: [YouTubeComment] = []
        var reported: [String: Int] = [:]
        for raw in findValues(root, key: "commentThreadRenderer") {
            guard let thread = raw as? [String: Any],
                  let comment = thread["comment"] as? [String: Any],
                  let renderer = comment["commentRenderer"] as? [String: Any] else { continue }
            guard let node = commentNode(from: renderer,
                                         extraReplyRenderers: replyRenderers(in: thread)) else { continue }
            threads.append(node)
            if let count = reportedReplyCount(in: thread, renderer: renderer) {
                reported[node.id] = count
            }
        }
        // Continuation tokens, classified by whether they sit inside a
        // comment thread's replies.
        var topToken: String?
        var replyContinuations: [(threadID: String, token: String)] = []
        func token(in dict: [String: Any]) -> String? {
            let endpoint = dict["continuationEndpoint"] as? [String: Any]
            return ((endpoint?["continuationCommand"] as? [String: Any])?["token"] as? String)
                .flatMap { $0.isEmpty ? nil : $0 }
        }
        func walk(_ value: Any?, threadID: String?) {
            if let dict = value as? [String: Any] {
                if let thread = dict["commentThreadRenderer"] as? [String: Any],
                   let comment = thread["comment"] as? [String: Any],
                   let renderer = comment["commentRenderer"] as? [String: Any],
                   let node = commentNode(from: renderer) {
                    walk(thread, threadID: node.id)
                    return
                }
                if let itemToken = token(in: dict) {
                    if let threadID { replyContinuations.append((threadID, itemToken)) }
                    else if topToken == nil { topToken = itemToken }
                }
                dict.values.forEach { walk($0, threadID: threadID) }
            } else if let array = value as? [Any] {
                array.forEach { walk($0, threadID: threadID) }
            }
        }
        walk(root, threadID: nil)
        let rawText = String(decoding: data, as: UTF8.self).lowercased()
        let disabled = threads.isEmpty
            && (rawText.contains("comments are turned off") || rawText.contains("comments have been turned off"))
        return YouTubeCommentsPage(threads: threads, continuationToken: topToken,
                                   replyContinuations: replyContinuations,
                                   commentsDisabled: disabled, reportedReplyCounts: reported)
    }

    /// Bare comment renderers from a reply-continuation page.
    static func parseStandaloneComments(_ data: Data) -> [YouTubeComment] {
        findValues(jsonObject(data), key: "commentRenderer").compactMap { raw in
            guard let renderer = raw as? [String: Any] else { return nil }
            return commentNode(from: renderer)
        }
    }

    /// Preorder flattening with reply depth, deduplicated by id.
    static func flattenedComments(_ threads: [YouTubeComment]) -> [YouTubeCommentLine] {
        var seen = Set<String>()
        var lines: [YouTubeCommentLine] = []
        func append(_ comment: YouTubeComment, depth: Int) {
            guard seen.insert(comment.id).inserted else { return }
            lines.append(YouTubeCommentLine(id: comment.id, author: comment.author,
                                            text: comment.text, depth: depth,
                                            publishedText: comment.publishedText))
            comment.replies.forEach { append($0, depth: depth + 1) }
        }
        threads.forEach { append($0, depth: 0) }
        return lines
    }

    /// Builds the reader result, applying the line cap and deriving
    /// the spoken limit note for any incompleteness (#15).
    static func commentsResult(threads: [YouTubeComment], commentsDisabled: Bool = false,
                               continuationFailed: Bool = false, truncated: Bool = false,
                               reportedReplyCounts: [String: Int] = [:],
                               maxLines: Int = 120) -> YouTubeCommentsResult {
        if commentsDisabled {
            return YouTubeCommentsResult(lines: [], commentsDisabled: true, isComplete: true,
                                         limitNote: "Comments are turned off for this video.")
        }
        let allLines = flattenedComments(threads)
        let capped = allLines.count > maxLines
        let lines = capped ? Array(allLines.prefix(max(0, maxLines))) : allLines
        var missingReplies = false
        func checkReplies(_ comments: [YouTubeComment]) {
            for comment in comments {
                if let reported = reportedReplyCounts[comment.id], comment.replies.count < reported {
                    missingReplies = true
                }
                checkReplies(comment.replies)
            }
        }
        checkReplies(threads)
        let note: String?
        if continuationFailed {
            note = "Some comments could not be loaded. Showing the \(lines.count) comments received."
        } else if capped || truncated || missingReplies {
            note = "Showing the first \(lines.count) comments. More comments were not loaded."
        } else {
            note = nil
        }
        return YouTubeCommentsResult(lines: lines, commentsDisabled: false,
                                     isComplete: note == nil, limitNote: note)
    }

    /// Appends page threads not already present; returns the new ones.
    static func mergeCommentThreads(into existing: [YouTubeComment],
                                    page: [YouTubeComment]) -> (threads: [YouTubeComment], added: Int) {
        var result = existing
        var known = Set(existing.map(\.id))
        var added = 0
        for thread in page where known.insert(thread.id).inserted {
            result.append(thread)
            added += 1
        }
        return (result, added)
    }

    /// Attaches reply-continuation comments under their thread.
    static func appendReplies(to threads: [YouTubeComment], threadID: String,
                              replies: [YouTubeComment]) -> [YouTubeComment] {
        threads.map { thread in
            var thread = thread
            if thread.id == threadID {
                var known = Set(thread.replies.map(\.id))
                thread.replies += replies.filter { known.insert($0.id).inserted }
            } else {
                thread.replies = appendReplies(to: thread.replies, threadID: threadID, replies: replies)
            }
            return thread
        }
    }

    /// Public comments with attributed replies (#15): watch-next page,
    /// then bounded top-level continuations and reply continuations.
    /// Any failure returns what was received with a spoken limit note;
    /// it never throws, so the video and article view are unaffected.
    static func fetchComments(videoID: String, preferredLanguages: [String] = Locale.preferredLanguages,
                              maxLines: Int = 120, maxPages: Int = 4, maxReplyPages: Int = 3) async -> YouTubeCommentsResult {
        guard let firstData = await nextResponseData(videoID: videoID, preferredLanguages: preferredLanguages) else {
            return commentsResult(threads: [], continuationFailed: true, maxLines: maxLines)
        }
        let firstPage = parseCommentsPage(firstData)
        if firstPage.commentsDisabled {
            return commentsResult(threads: [], commentsDisabled: true, maxLines: maxLines)
        }
        var threads = firstPage.threads
        var reported = firstPage.reportedReplyCounts
        var replyQueue = firstPage.replyContinuations
        var continuationFailed = false
        var truncated = false
        var token = firstPage.continuationToken
        var pages = 1
        while let currentToken = token, pages < maxPages, flattenedComments(threads).count < maxLines {
            guard let data = await nextResponseData(videoID: videoID, preferredLanguages: preferredLanguages,
                                                    continuation: currentToken) else {
                continuationFailed = true
                token = nil
                break
            }
            let page = parseCommentsPage(data)
            let merged = mergeCommentThreads(into: threads, page: page.threads)
            threads = merged.threads
            reported.merge(page.reportedReplyCounts) { _, new in new }
            replyQueue += page.replyContinuations
            token = page.continuationToken
            pages += 1
            if merged.added == 0 { token = nil }
        }
        if token != nil { truncated = true }
        var replyPages = 0
        for (threadID, replyToken) in replyQueue {
            guard replyPages < maxReplyPages, flattenedComments(threads).count < maxLines else { break }
            guard let data = await nextResponseData(videoID: videoID, preferredLanguages: preferredLanguages,
                                                    continuation: replyToken) else {
                continuationFailed = true
                continue
            }
            replyPages += 1
            threads = appendReplies(to: threads, threadID: threadID,
                                    replies: parseStandaloneComments(data))
        }
        if replyPages >= maxReplyPages, replyQueue.count > replyPages { truncated = true }
        return commentsResult(threads: threads, continuationFailed: continuationFailed,
                              truncated: truncated, reportedReplyCounts: reported, maxLines: maxLines)
    }
}

/// Embedded YouTube player. Web content is not directly VoiceOver friendly,
/// so the surrounding controls (Play in Player, chapters, description text)
/// remain native and labeled.
struct YouTubePlayerView: UIViewRepresentable {
    let videoID: String

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.scrollView.isScrollEnabled = false
        if let url = URL(string: "https://www.youtube-nocookie.com/embed/\(videoID)?playsinline=1") {
            web.load(URLRequest(url: url))
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}
}
