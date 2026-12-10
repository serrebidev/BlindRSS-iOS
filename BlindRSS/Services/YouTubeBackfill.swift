// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation
import SwiftData

/// Older-uploads backfill for a YouTube channel feed (#17).
/// YouTube's RSS carries only the recent window; this walks the
/// channel's public uploads playlist (`UU` + channel id, the same
/// listing the desktop enumerates with yt-dlp) through keyless
/// InnerTube browse continuations — no sign-in required — and
/// merges what RSS has not reached into the existing feed:
///
/// - Deduplicated by video id, in the feed's own `yt:video:` guid
///   format, so the next RSS refresh updates these rows instead
///   of duplicating them; read state already stored is kept.
/// - Inserted read and quiet: one spoken summary at the end, no
///   per-item announcement and no notification burst.
/// - Bounded per run (page and item caps) with the continuation
///   token persisted per feed, so an interrupted or failed run
///   resumes where it stopped instead of starting over. Deleted
///   articles stay deleted through the normal tombstone index.
@MainActor
enum YouTubeBackfill {
    /// Items merged per backfill run at most, and pages walked.
    nonisolated static let maxItemsPerRun = 500
    nonisolated static let maxPagesPerRun = 20

    private static var runningFeedIDs = Set<String>()

    struct Outcome: Equatable {
        var added: Int
        var message: String
        var succeeded: Bool
    }

    // MARK: Pure helpers (unit-tested)

    /// The uploads-playlist id for a channel id (`UU` + the
    /// channel id without its `UC` prefix).
    nonisolated static func uploadsPlaylistID(channelID: String) -> String? {
        guard channelID.hasPrefix("UC"), channelID.count == 24 else { return nil }
        return "UU" + String(channelID.dropFirst(2))
    }

    /// The channel id a backfillable feed URL names: a native
    /// channel RSS feed, or an uploads-playlist RSS feed
    /// (`playlist_id=UU...`), which carries the same uploads.
    nonisolated static func channelID(fromFeedURL raw: String) -> String? {
        if let channelID = YouTubeLibrarySync.channelID(fromFeedURL: raw) {
            return channelID
        }
        guard let url = URL(string: raw),
              url.host?.lowercased().contains("youtube.com") == true,
              url.path.lowercased() == "/feeds/videos.xml",
              let playlistID = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "playlist_id" })?.value,
              playlistID.hasPrefix("UU"), playlistID.count == 24
        else { return nil }
        let channelID = "UC" + String(playlistID.dropFirst(2))
        return YouTubeLibrarySync.channelID(fromFeedURL: YouTubeLibrarySync.channelFeedURL(channelID: channelID))
    }

    /// Videos from one uploads page plus the token for the next
    /// page, if the page offered one.
    nonisolated static func parsePage(_ data: Data) -> (videos: [YouTubeService.VideoResult], continuation: String?) {
        (YouTubeService.parseSearchResults(data), YouTubeTVAuth.continuationToken(in: data))
    }

    /// Relative published text ("3 days ago", "Streamed 2 years
    /// ago") to a date; anything else stays dateless rather than
    /// guessing.
    nonisolated static func date(fromPublishedText text: String, now: Date = Date()) -> Date? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleaned.hasSuffix(" ago") else { return nil }
        let parts = cleaned.dropLast(" ago".count).split(separator: " ")
        guard parts.count >= 2, let amount = Int(parts[parts.count - 2]) else { return nil }
        let unit = String(parts[parts.count - 1])
        let seconds: TimeInterval
        switch unit {
        case "second", "seconds": seconds = 1
        case "minute", "minutes": seconds = 60
        case "hour", "hours": seconds = 3_600
        case "day", "days": seconds = 86_400
        case "week", "weeks": seconds = 604_800
        case "month", "months": seconds = 2_592_000
        case "year", "years": seconds = 31_536_000
        default: return nil
        }
        return now.addingTimeInterval(-Double(amount) * seconds)
    }

    /// The video id an existing article carries, from its
    /// `yt:video:` guid suffix or its watch/shorts link.
    nonisolated static func videoID(articleID: String, url: String) -> String? {
        if let range = articleID.range(of: "yt:video:", options: .backwards) {
            let id = String(articleID[range.upperBound...])
            if !id.isEmpty { return id }
        }
        return YouTubeService.videoID(from: url)
    }

    /// The videos from a fetched batch that are not already in
    /// the feed, in fetch order, duplicates within the batch
    /// dropped. `cap` bounds one run.
    nonisolated static func newVideos(_ videos: [YouTubeService.VideoResult], existingVideoIDs: Set<String>,
                          cap: Int = maxItemsPerRun) -> [YouTubeService.VideoResult] {
        var seen = existingVideoIDs
        var result: [YouTubeService.VideoResult] = []
        for video in videos where seen.insert(video.videoID).inserted {
            result.append(video)
            if result.count >= cap { break }
        }
        return result
    }

    // MARK: Per-feed run state (continuation resume + status)

    nonisolated static func continuationKey(feedID: String) -> String { "youtubeBackfill.continuation.\(feedID)" }
    nonisolated static func statusKey(feedID: String) -> String { "youtubeBackfill.status.\(feedID)" }

    static func savedContinuation(feedID: String) -> String? {
        UserDefaults.standard.string(forKey: continuationKey(feedID: feedID))
    }

    static func saveContinuation(_ token: String?, feedID: String) {
        if let token, !token.isEmpty {
            UserDefaults.standard.set(token, forKey: continuationKey(feedID: feedID))
        } else {
            UserDefaults.standard.removeObject(forKey: continuationKey(feedID: feedID))
        }
    }

    nonisolated static func status(feedID: String) -> String {
        UserDefaults.standard.string(forKey: statusKey(feedID: feedID)) ?? ""
    }

    static func recordStatus(_ message: String, feedID: String) {
        UserDefaults.standard.set(message, forKey: statusKey(feedID: feedID))
    }

    // MARK: Network (keyless InnerTube browse of the uploads playlist)

    /// One uploads page through the public WEB client — no
    /// sign-in, no account token. Failure is a typed error,
    /// distinct from an empty page.
    static func fetchPage(playlistID: String, continuation: String?) async -> Result<Data, YouTubeAccountError> {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/browse?key=AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8&prettyPrint=false") else {
            return .failure(.network)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        var body: [String: Any] = [
            "context": ["client": ["clientName": "WEB", "clientVersion": "2.20251010.01.00", "hl": "en"]],
            "browseId": playlistID,
        ]
        if let continuation, !continuation.isEmpty { body["continuation"] = continuation }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            return .failure(.network)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { return .failure(.httpStatus(status)) }
        return .success(data)
    }

    // MARK: Merge

    /// Inserts the not-yet-present videos as read history.
    /// Tombstoned videos are skipped, existing rows (and their
    /// read state) are untouched, and nothing here announces —
    /// the caller speaks one summary for the whole run.
    @discardableResult
    static func insertHistory(videos: [YouTubeService.VideoResult], into feed: Feed,
                              in context: ModelContext, now: Date = Date()) -> Int {
        let existingIDs = Set(feed.articles.compactMap { videoID(articleID: $0.id, url: $0.url) })
        let tombstones = DeletionTombstones.index(feedID: feed.id, in: context)
        var added = 0
        for video in newVideos(videos, existingVideoIDs: existingIDs) {
            let guid = "yt:video:\(video.videoID)"
            let articleID = "\(feed.id):\(guid)"
            if tombstones.suppressesID(articleID: articleID, alternateID: guid) { continue }
            if tombstones.suppressesURL(video.watchURL) { continue }
            let article = Article(
                id: articleID, title: video.title, url: video.watchURL, content: "",
                summary: nil, date: date(fromPublishedText: video.publishedText, now: now),
                dateRaw: video.publishedText, author: video.channel,
                isRead: true, mediaURL: video.watchURL, mediaType: "video/youtube", feed: feed)
            feed.articles.append(article)
            context.insert(article)
            added += 1
        }
        return added
    }

    // MARK: Run

    /// One bounded backfill run for a channel feed: pages from
    /// the saved continuation (or the top of the uploads) until
    /// the item or page cap, saving after each page so progress
    /// survives a failure and the next run resumes from the last
    /// good token. A failure changes nothing further and records
    /// a status the user can retry from the same menu action.
    @discardableResult
    static func backfill(feed: Feed, in context: ModelContext, quiet: Bool = false) async -> Outcome {
        guard let channelID = channelID(fromFeedURL: feed.url),
              let playlistID = uploadsPlaylistID(channelID: channelID) else {
            let message = "Backfill older videos works on YouTube channel feeds. \(feed.title) is not one."
            recordStatus(message, feedID: feed.id)
            if !quiet { Announcer.announce(message) }
            return Outcome(added: 0, message: message, succeeded: false)
        }
        guard !runningFeedIDs.contains(feed.id) else {
            let message = "Backfilling older videos for \(feed.title) is already in progress."
            if !quiet { Announcer.announce(message) }
            return Outcome(added: 0, message: message, succeeded: false)
        }
        runningFeedIDs.insert(feed.id)
        defer { runningFeedIDs.remove(feed.id) }
        if !quiet { Announcer.announce("Backfilling older videos for \(feed.title).") }

        var continuation = savedContinuation(feedID: feed.id)
        var added = 0
        var pages = 0
        pages: while pages < maxPagesPerRun, added < maxItemsPerRun {
            switch await fetchPage(playlistID: playlistID, continuation: continuation) {
            case .failure(let error):
                let message = "Backfill for \(feed.title) stopped. \(error.message) "
                    + "\(added) older videos were added; choose Backfill Older Videos again to resume."
                recordStatus(message, feedID: feed.id)
                if !quiet { Announcer.announce(message) }
                return Outcome(added: added, message: message, succeeded: false)
            case .success(let data):
                let page = parsePage(data)
                pages += 1
                let room = maxItemsPerRun - added
                let fresh = newVideos(page.videos,
                                      existingVideoIDs: Set(feed.articles.compactMap {
                                          videoID(articleID: $0.id, url: $0.url)
                                      }),
                                      cap: room)
                added += insertHistory(videos: fresh, into: feed, in: context)
                try? context.save()
                continuation = page.continuation
                saveContinuation(continuation, feedID: feed.id)
                if continuation == nil { break pages }
                if page.videos.isEmpty { break pages }
            }
        }
        clearFeedError(feed)
        let message = added > 0
            ? "Backfill complete for \(feed.title). \(added) older videos added as read."
            : "Backfill complete for \(feed.title). No older videos were found beyond what the feed already has."
        try? context.save()
        recordStatus(message, feedID: feed.id)
        if !quiet { Announcer.announce(message) }
        return Outcome(added: added, message: message, succeeded: true)
    }

    private static func clearFeedError(_ feed: Feed) {
        feed.lastError = nil
        feed.consecutiveFailures = 0
    }
}
