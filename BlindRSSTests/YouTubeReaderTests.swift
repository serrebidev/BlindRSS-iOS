// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftData
import XCTest

/// #15: language-matched captions, structured chapters, comments.
/// Logic under test lives in YouTube.swift, which the test target
/// already compiles; fixtures are trimmed Innertube JSON shapes.
final class YouTubeReaderTests: XCTestCase {
    private func track(_ base: String, _ language: String, kind: String = "",
                       tlang: String? = nil) -> YouTubeService.CaptionTrack {
        YouTubeService.CaptionTrack(baseURL: base, languageCode: language, kind: kind,
                                    name: "", translationLanguage: tlang)
    }

    // MARK: Caption ranking matrix

    func testRankingPrefersMatchingAuthoredThenMatchingASR() {
        let tracks = [track("u-asr-de", "de", kind: "asr"), track("u-en", "en"),
                      track("u-de", "de")]
        let ranked = YouTubeService.rankedCaptionTracks(tracks, preferredLanguages: ["de"])
        XCTAssertEqual(ranked.map(\.baseURL), ["u-de", "u-asr-de", "u-en"])
    }

    func testRankingMatchingASRBeatsOriginalBeatsTranslation() {
        let tracks = [track("u-ja-orig", "ja-orig", kind: "asr"),
                      track("u-fr-translation", "ja", tlang: "fr"),
                      track("u-asr-fr", "fr", kind: "asr")]
        let ranked = YouTubeService.rankedCaptionTracks(tracks, preferredLanguages: ["fr"])
        XCTAssertEqual(ranked.map(\.baseURL), ["u-asr-fr", "u-ja-orig", "u-fr-translation"])
    }

    func testRankingDropsTranslationIntoOtherLanguage() {
        let tracks = [track("u-fr-translation", "ja", tlang: "fr"), track("u-en", "en")]
        let ranked = YouTubeService.rankedCaptionTracks(tracks, preferredLanguages: ["de"])
        XCTAssertEqual(ranked.map(\.baseURL), ["u-en"])
    }

    func testRankingOriginalAuthoredBeatsOtherAuthored() {
        let tracks = [track("u-it", "it"), track("u-ja-orig", "ja")]
        // ja track above is not marked -orig; the -orig languageCode is.
        let withOrig = [track("u-it", "it"), track("u-ja-orig", "ja-orig")]
        _ = tracks
        let ranked = YouTubeService.rankedCaptionTracks(withOrig, preferredLanguages: ["de"])
        XCTAssertEqual(ranked.map(\.baseURL), ["u-ja-orig", "u-it"])
    }

    func testRankingChineseScriptMatchesRegion() {
        let tracks = [track("u-hans", "zh-Hans"), track("u-hant", "zh-Hant")]
        let ranked = YouTubeService.rankedCaptionTracks(tracks, preferredLanguages: ["zh-TW"])
        XCTAssertEqual(ranked.map(\.baseURL), ["u-hant", "u-hans"])
    }

    func testRankingCollapsesDuplicateTrackURLs() {
        let tracks = [track("u-same", "en"), track("u-same", "en-orig", kind: "asr")]
        let ranked = YouTubeService.rankedCaptionTracks(tracks, preferredLanguages: ["en"])
        XCTAssertEqual(ranked.map(\.baseURL), ["u-same"])
    }

    func testCaptionTracksParseTranslationTracks() {
        let json = #"{"captions":{"playerCaptionsTracklistRenderer":{"captionTracks":[{"baseUrl":"https://example.com/en?a=1","languageCode":"en"}],"translationTracks":[{"captionTrack":{"baseUrl":"https://example.com/en?a=1&tlang=de","languageCode":"en"}}]}}}"#
        let tracks = YouTubeService.captionTracks(fromPlayerResponse: Data(json.utf8))
        XCTAssertEqual(tracks.count, 2)
        XCTAssertEqual(tracks[1].translationLanguage, "de")
        XCTAssertNil(tracks[0].translationLanguage)
    }

    func testSpokenDescriptionNamesLanguageAndKind() {
        XCTAssertTrue(YouTubeService.spokenDescription(for: track("u", "de")).contains("German"))
        XCTAssertTrue(YouTubeService.spokenDescription(for: track("u", "en", kind: "asr")).contains("automatic"))
        XCTAssertTrue(YouTubeService.spokenDescription(for: track("u", "ja", tlang: "de")).contains("translated"))
    }

    // MARK: Caption fallback attempts

    func testLoadTranscriptFallsBackToNextSuitableTrack() async {
        let box = AttemptBox()
        let tracks = [track("u-en", "en"), track("u-asr-de", "de", kind: "asr"), track("u-de", "de")]
        let result = await YouTubeService.loadTranscript(tracks: tracks, preferredLanguages: ["de"]) { track in
            box.values.append(track.baseURL)
            return track.baseURL == "u-de" ? [] : ["Hello from the ASR track."]
        }
        XCTAssertEqual(result.paragraphs, ["Hello from the ASR track."])
        XCTAssertEqual(result.track?.baseURL, "u-asr-de")
        XCTAssertEqual(result.attempts, 2)
        XCTAssertEqual(box.values, ["u-de", "u-asr-de"])
    }

    func testLoadTranscriptAttemptsAreBounded() async {
        let box = AttemptBox()
        let tracks = ["en", "de", "fr", "es", "it"].map { track("u-\($0)", $0) }
        let result = await YouTubeService.loadTranscript(
            tracks: tracks, preferredLanguages: ["en", "de", "fr", "es", "it"]) { track in
            box.values.append(track.baseURL)
            return []
        }
        XCTAssertEqual(result.paragraphs, [])
        XCTAssertEqual(result.attempts, 3)
        XCTAssertEqual(box.values.count, 3)
    }
}

private final class AttemptBox { var values: [String] = [] }

// MARK: - Chapters

extension YouTubeReaderTests {
    func testStructuredChaptersPreferPlayerBar() {
        let json = #"""
        {"playerOverlays":{"decoratedPlayerBarRenderer":{"playerBar":{"chapteredPlayerBarRenderer":
        {"chapters":[{"chapterRenderer":{"title":{"simpleText":"Start"},"timeRangeStartMillis":0}},
        {"chapterRenderer":{"title":{"runs":[{"text":"Middle"}]},"timeRangeStartMillis":60000}}]}}}},
        "engagementPanels":[{"x":{"macroMarkersListRenderer":{"contents":[
        {"macroMarkersListItemRenderer":{"timeDescription":{"simpleText":"0:00"},"title":{"simpleText":"Wrong"}}}]}}}]}
        """#
        let chapters = YouTubeService.structuredChapters(fromNextResponse: Data(json.utf8))
        XCTAssertEqual(chapters.map(\.title), ["Start", "Middle"])
        XCTAssertEqual(chapters.map(\.start), [0, 60])
    }

    func testStructuredChaptersUseDescriptionMarkersMapEntry() {
        let json = #"""
        {"playerOverlays":{"markersMap":[
        {"key":"AUTO_CHAPTERS","value":{"chapters":[{"chapterRenderer":{"title":{"simpleText":"Auto"},"timeRangeStartMillis":0}}]}},
        {"key":"DESCRIPTION_CHAPTERS","value":{"chapters":[
        {"chapterRenderer":{"title":{"simpleText":"Intro"},"timeRangeStartMillis":0}},
        {"chapterRenderer":{"title":{"simpleText":"Body"},"timeRangeStartMillis":30000}}]}}]}}
        """#
        let chapters = YouTubeService.structuredChapters(fromNextResponse: Data(json.utf8))
        XCTAssertEqual(chapters.map(\.title), ["Intro", "Body"])
    }

    func testStructuredChaptersFallBackToMacroMarkers() {
        let json = #"""
        {"engagementPanels":[{"content":{"macroMarkersListRenderer":{"contents":[
        {"macroMarkersListItemRenderer":{"timeDescription":{"simpleText":"1:30"},"title":{"simpleText":"Late"}}},
        {"macroMarkersListItemRenderer":{"timeDescription":{"runs":[{"text":"0:00"}]},"title":{"runs":[{"text":"Opening"}]}}}]}}}]}
        """#
        let chapters = YouTubeService.structuredChapters(fromNextResponse: Data(json.utf8))
        XCTAssertEqual(chapters.map(\.title), ["Opening", "Late"])
        XCTAssertEqual(chapters.map(\.start), [0, 90])
    }

    func testDescriptionChaptersTitleFirstDedupeSortAndValidate() {
        let text = "Beta 2:00\n0:00 Alpha\n2:00 Duplicate\nGamma 99:00\n- 1:00 Bullet"
        let chapters = YouTubeService.chapters(fromDescription: text, duration: 600)
        XCTAssertEqual(chapters.map(\.title), ["Alpha", "Bullet", "Beta"])
        XCTAssertEqual(chapters.map(\.start), [0, 60, 120])
    }

    func testDescriptionChaptersExistingShapeStillParses() {
        let chapters = YouTubeService.chapters(fromDescription: "Intro line\n0:00 Start\n2:30 Middle\n1:02:00 End")
        XCTAssertEqual(chapters.count, 3)
        XCTAssertEqual(chapters[2].start, 3720)
    }
}

// MARK: - Comments

extension YouTubeReaderTests {
    private var commentsPageJSON: String {
        #"""
        {"page":[
        {"commentThreadRenderer":{"comment":{"commentRenderer":{"commentId":"c1",
        "authorText":{"simpleText":"Ada"},"contentText":{"runs":[{"text":"Top "},{"text":"comment"}]},
        "publishedTimeText":{"simpleText":"2 days ago"}}},
        "replies":{"commentRepliesRenderer":{"contents":[
        {"commentRenderer":{"commentId":"r1","authorText":{"simpleText":"Bob"},"contentText":{"simpleText":"Reply one"}}},
        {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"REPLY1"}}}}]}},
        "replyCount":5}},
        {"commentThreadRenderer":{"comment":{"commentRenderer":{"commentId":"c2",
        "authorText":{"simpleText":"Cara"},"contentText":{"simpleText":"Second thread"}}}}},
        {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"PAGE2"}}}}]}
        """#
    }

    func testCommentsParseThreadsRepliesAndContinuations() {
        let page = YouTubeService.parseCommentsPage(Data(commentsPageJSON.utf8))
        XCTAssertEqual(page.threads.map(\.id), ["c1", "c2"])
        XCTAssertEqual(page.threads[0].replies.map(\.id), ["r1"])
        XCTAssertEqual(page.continuationToken, "PAGE2")
        XCTAssertEqual(page.replyContinuations.first?.threadID, "c1")
        XCTAssertEqual(page.replyContinuations.first?.token, "REPLY1")
        XCTAssertFalse(page.commentsDisabled)
        let lines = YouTubeService.flattenedComments(page.threads)
        XCTAssertEqual(lines.map(\.depth), [0, 1, 0])
        XCTAssertEqual(lines[0].spokenLabel, "Comment by Ada: Top comment")
        XCTAssertEqual(lines[1].spokenLabel, "Reply level 1 by Bob: Reply one")
    }

    func testCommentsResultNotesMissingRepliesCapAndFailure() {
        let page = YouTubeService.parseCommentsPage(Data(commentsPageJSON.utf8))
        let missing = YouTubeService.commentsResult(threads: page.threads,
                                                    reportedReplyCounts: page.reportedReplyCounts)
        XCTAssertFalse(missing.isComplete)
        XCTAssertTrue(missing.limitNote?.contains("More comments were not loaded") == true)

        let capped = YouTubeService.commentsResult(threads: page.threads, maxLines: 2)
        XCTAssertEqual(capped.lines.count, 2)
        XCTAssertTrue(capped.limitNote?.contains("first 2 comments") == true)

        let failed = YouTubeService.commentsResult(threads: page.threads, continuationFailed: true)
        XCTAssertTrue(failed.limitNote?.contains("could not be loaded") == true)
        XCTAssertEqual(failed.lines.count, 3)

        let complete = YouTubeService.commentsResult(threads: [page.threads[1]])
        XCTAssertTrue(complete.isComplete)
        XCTAssertNil(complete.limitNote)
    }

    func testCommentsDisabledWhenYouTubeSaysSo() {
        let json = #"{"runs":[{"text":"Comments are turned off for this video."}]}"#
        let page = YouTubeService.parseCommentsPage(Data(json.utf8))
        XCTAssertTrue(page.commentsDisabled)
        let result = YouTubeService.commentsResult(threads: page.threads,
                                                   commentsDisabled: page.commentsDisabled)
        XCTAssertTrue(result.commentsDisabled)
        XCTAssertEqual(result.limitNote, "Comments are turned off for this video.")
    }

    func testCommentsMergeDedupesAndReplyPagesAttach() {
        let page = YouTubeService.parseCommentsPage(Data(commentsPageJSON.utf8))
        let merged = YouTubeService.mergeCommentThreads(into: page.threads, page: page.threads)
        XCTAssertEqual(merged.added, 0)
        XCTAssertEqual(merged.threads.count, 2)

        let replyJSON = #"{"contents":[{"commentRenderer":{"commentId":"r2","authorText":{"simpleText":"Dan"},"contentText":{"simpleText":"More reply"}}}]}"#
        let replies = YouTubeService.parseStandaloneComments(Data(replyJSON.utf8))
        XCTAssertEqual(replies.map(\.author), ["Dan"])
        let attached = YouTubeService.appendReplies(to: page.threads, threadID: "c1", replies: replies)
        let lines = YouTubeService.flattenedComments(attached)
        XCTAssertEqual(lines.map(\.id), ["c1", "r1", "r2", "c2"])
        XCTAssertEqual(lines[2].depth, 1)
    }
}
