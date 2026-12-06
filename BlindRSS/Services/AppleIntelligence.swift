// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation
#if canImport(FoundationModels)
import CoreSpotlight
import FoundationModels
import ImageIO
import Vision
#endif
#if canImport(Translation)
import NaturalLanguage
import Translation
#endif

/// Apple Intelligence (0.1.17): article summaries, key points, questions
/// about an article, and a spoken briefing of unread articles, all from
/// Apple's on-device model (Foundation Models, iOS 26). Nothing leaves
/// the device and no account or key exists to configure.
///
/// iOS 27 (0.1.18) adds image descriptions (multimodal prompts with
/// Vision's OCR tool), questions about the whole library (Core
/// Spotlight's search tool), and Private Cloud Compute, Apple's larger
/// server model, tried first when the app may use it.
///
/// The app still runs on iOS 17: every model call is behind
/// `#available(iOS 26, *)`, and `status` explains why the features are
/// missing on older systems, ineligible devices, or with Apple
/// Intelligence turned off.
///
/// The on-device model has a small context window (about 4,096 tokens
/// for instructions, prompt, and answer together), so long articles run
/// map-reduce: each chunk is condensed first, then the notes are
/// answered. A context overflow shrinks the chunks and retries, so
/// languages that need more tokens per character still finish.
enum AppleIntelligence {
    /// What to ask the model about a text.
    enum Request: Equatable {
        case summary
        case keyPoints
        case question(String)
        /// Headlines of several articles (see `briefingText`).
        case briefing

        var heading: String {
            switch self {
            case .summary: return "Summary"
            case .keyPoints: return "Key Points"
            case .question: return "Answer"
            case .briefing: return "Briefing"
            }
        }
    }

    /// Characters per chunk on the first try; about 1,500 tokens of
    /// English, which leaves room for instructions and the answer.
    static let chunkLength = 5000
    static let minimumChunkLength = 600

    // MARK: Pure helpers (unit-tested)

    /// Model output for VoiceOver: Markdown emphasis, heading marks, and
    /// list bullets removed (VoiceOver reads them as "star star"), blank
    /// lines dropped, one paragraph or point per line.
    static func cleanOutput(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { line -> String in
                var line = line.trimmingCharacters(in: .whitespaces)
                while line.hasPrefix("#") { line.removeFirst() }
                for marker in ["- ", "* ", "• ", "+ "] where line.hasPrefix(marker) {
                    line.removeFirst(marker.count)
                    break
                }
                return line.replacingOccurrences(of: "**", with: "")
                    .replacingOccurrences(of: "__", with: "")
                    .trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// The model's way of saying a chunk has nothing for the question.
    static func isEmptyNote(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return trimmed.isEmpty || trimmed.uppercased() == "NONE"
    }

    /// Input for a briefing: one line per article, feed and title then
    /// the start of its text, capped so the briefing stays a handful of
    /// model calls even for a large unread list.
    static func briefingText(for items: [(title: String, feed: String, snippet: String)],
                             limit: Int = 40, snippetLength: Int = 200) -> String {
        items.prefix(limit).map { item in
            var line = item.feed.isEmpty ? item.title : "\(item.feed): \(item.title)"
            let snippet = item.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: " ")
            if !snippet.isEmpty { line += ". " + String(snippet.prefix(snippetLength)) }
            return line
        }
        .joined(separator: "\n")
    }

    /// The window fetch `askLibrary` answers time-scoped questions
    /// from. The fetch itself is installed by the app target
    /// (AppIntents.swift, `installRecentItemsProvider`) because it
    /// needs the shared SwiftData container, which the unit-test
    /// target does not compile — this file is compiled into both
    /// targets, AppIntents.swift only into the app. Uninstalled,
    /// every window reads empty, which is also the test library's
    /// truth (it starts empty).
    @MainActor static var recentItemsProvider: @MainActor (Date) -> [(title: String, feed: String, snippet: String)] = { _ in [] }

    /// Briefing items for the articles published since a moment: the
    /// bounded material a time-scoped library question is answered
    /// from, in the same shape `briefing(of:)` builds.
    @MainActor static func recentItems(since: Date) -> [(title: String, feed: String, snippet: String)] {
        recentItemsProvider(since)
    }

    /// A time window a library question scopes itself to ("a summary
    /// of articles from the last hour"), pure and unit-tested: the
    /// window's length in seconds and how to name it in the plain
    /// answer when the window is empty. nil when the question names
    /// no window.
    static func recentWindow(for question: String, now: Date = Date()) -> (seconds: TimeInterval, label: String)? {
        let text = question.lowercased()
        func number(before unit: String) -> Int? {
            guard let regex = try? NSRegularExpression(pattern: "(?:last|past)\\s+(\\d+)\\s*\(unit)"),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { return nil }
            return Int(text[range])
        }
        if let hours = number(before: "hours?"), hours > 0 {
            return (TimeInterval(hours) * 3600, hours == 1 ? "the last hour" : "the last \(hours) hours")
        }
        if let minutes = number(before: "minutes?"), minutes > 0 {
            return (TimeInterval(minutes) * 60, minutes == 1 ? "the last minute" : "the last \(minutes) minutes")
        }
        if text.contains("last hour") || text.contains("past hour") {
            return (3600, "the last hour")
        }
        if text.contains("today") {
            return (now.timeIntervalSince(Calendar.current.startOfDay(for: now)), "today")
        }
        return nil
    }

    /// How well an article title matches what visual intelligence saw
    /// (its labels, such as "dog" or "Golden Gate Bridge"): the number
    /// of label words found in the title. 0 means no match.
    static func relevance(of title: String, to labels: [String]) -> Int {
        let words = Set(title.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 2 })
        var score = 0
        for label in labels {
            let parts = label.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 2 }
            score += parts.filter { words.contains($0) }.count
        }
        return score
    }

    static func instructions(for request: Request) -> String {
        let common = "Write plain text only, no Markdown, no headings, no asterisks. "
            + "Write in the same language as the text you are given. Do not translate."
        switch request {
        case .summary:
            return "You summarize news and blog articles for a reader who listens with a screen reader. "
                + "Give a clear, neutral summary in three to five sentences. " + common
        case .keyPoints:
            return "You list the key points of news and blog articles for a reader who listens with a screen reader. "
                + "Give three to seven key points, one short sentence per line. " + common
        case .question:
            return "You answer questions about an article using only the article. "
                + "If the article does not contain the answer, say so in one sentence. " + common
        case .briefing:
            return "You turn a list of new article headlines into a short spoken news briefing. "
                + "Group related headlines by topic, one line per topic, one or two sentences each, "
                + "and name the feeds where helpful. " + common
        }
    }

    /// Prompt for one chunk of a text longer than one model call.
    static func notesPrompt(for request: Request, chunk: String) -> String {
        switch request {
        case .summary, .briefing:
            return "Summarize this part in a few sentences:\n\n\(chunk)"
        case .keyPoints:
            return "List the key points of this part, one per line:\n\n\(chunk)"
        case .question(let question):
            return "Copy the facts from this part that help answer the question \"\(question)\". "
                + "If nothing helps, reply NONE.\n\n\(chunk)"
        }
    }

    /// Prompt for the final answer, from the whole text or from notes.
    static func finalPrompt(for request: Request, title: String, text: String) -> String {
        let titled = title.isEmpty ? text : "Title: \(title)\n\n\(text)"
        switch request {
        case .summary: return "Summarize this article:\n\n\(titled)"
        case .keyPoints: return "List the key points of this article:\n\n\(titled)"
        case .question(let question): return "Question: \(question)\n\nArticle:\n\(titled)"
        case .briefing: return "Write the briefing for these new articles:\n\n\(text)"
        }
    }

    // MARK: Availability

    /// Whether this system and device can offer the features at all
    /// (iOS 26 on an Apple Intelligence device), even if the model is
    /// still downloading or Apple Intelligence is turned off.
    static var isSupported: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            if case .unavailable(.deviceNotEligible) = SystemLanguageModel.default.availability { return false }
            return true
        }
        #endif
        return false
    }

    /// Whether the model can run now, and a sentence for Settings and
    /// for spoken errors saying why not.
    static var status: (isAvailable: Bool, message: String) {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                if !SystemLanguageModel.default.supportsLocale() {
                    return (true, "Apple Intelligence is ready, but it does not support your device language yet. Answers may be in another language.")
                }
                return (true, "Apple Intelligence is ready. Summaries run privately on this device.")
            case .unavailable(.deviceNotEligible):
                return (false, "This device does not support Apple Intelligence.")
            case .unavailable(.appleIntelligenceNotEnabled):
                return (false, "Apple Intelligence is turned off. Turn it on in the Settings app, under Apple Intelligence and Siri.")
            case .unavailable(.modelNotReady):
                return (false, "Apple Intelligence is still downloading its model. Try again later.")
            case .unavailable:
                return (false, "Apple Intelligence is not available right now.")
            }
        }
        #endif
        return (false, "Apple Intelligence needs iOS 26 or later on a device that supports it.")
    }

    /// Image descriptions and library questions need iOS 27.
    static var offersIOS27Features: Bool {
        if #available(iOS 27, *) { return isCapable }
        return false
    }

    /// Whether this system could run the features on an eligible
    /// device (iOS 26+, framework compiled in). Unlike `isSupported`,
    /// a `deviceNotEligible` report does not hide the interface: the
    /// system has been seen to report eligible hardware as ineligible,
    /// and a vanished section reads as a broken app. Sections stay
    /// visible and explain themselves through `status` instead.
    static var isCapable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) { return true }
        #endif
        return false
    }

    /// Whether this build carries Apple's Private Cloud Compute
    /// entitlement, read from the embedded provisioning profile.
    /// Apple grants the entitlement only to approved App Store apps;
    /// sideloaded builds (AltStore) sign with a development profile
    /// that never contains it. App Store builds carry no embedded
    /// profile, and there the model's availability decides instead.
    /// The entitlement decides whether the cloud is attempted (see
    /// `shouldAttemptPrivateCloud`): 0.1.20's try-first on every build
    /// put the attempt back on builds without it, and on device that
    /// attempt crashes the app, so a build that cannot carry the
    /// entitlement never makes it. It also picks how long a failure
    /// backs off before the next attempt, and what Settings says.
    static let hasPrivateCloudEntitlement: Bool = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return true }
        return profileGrantsPrivateCloud(String(decoding: data, as: UTF8.self))
    }()

    /// Pure check, unit-tested: the entitlement key is present in a
    /// provisioning profile's text when Apple granted it.
    static func profileGrantsPrivateCloud(_ profileText: String) -> Bool {
        profileText.contains("com.apple.developer.private-cloud-compute")
    }

    // MARK: Private Cloud Compute (iOS 27)

    /// Apple's larger server model (32K-token context, stronger
    /// reasoning) runs long articles in one pass and answers library
    /// questions. Apple grants it to an app through a managed
    /// entitlement; without it, or offline, or past the day's quota,
    /// every request runs on the on-device model instead.
    static var usesPrivateCloud: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 27, *) {
            let enabled = UserDefaults.standard.object(forKey: "appleIntelligence.privateCloud") as? Bool ?? true
            let retryAfter = cloudRetryAfter
            // The cloud model object is constructed only when every
            // other condition already passes: on a build without the
            // entitlement the object itself is a trap (see
            // shouldAttemptPrivateCloud), so asking it whether it is
            // available unconditionally — as this did — still touched
            // the trap on every request.
            let modelAvailable = hasPrivateCloudEntitlement && enabled && Date() >= retryAfter
                ? PrivateCloudComputeLanguageModel().isAvailable : false
            return shouldAttemptPrivateCloud(entitled: hasPrivateCloudEntitlement, enabled: enabled,
                                             retryAfter: retryAfter, now: Date(),
                                             modelAvailable: modelAvailable)
        }
        #endif
        return false
    }

    /// Whether a Private Cloud Compute attempt may start, pure and
    /// unit-tested. The entitlement gates the attempt: without it the
    /// cloud model object is a trap — the 0.1.19 audit found its
    /// construction and requests "error, hang, or rate-limit" on a
    /// build Apple has not approved, and with 0.1.20's try-first
    /// restored, Summarize on Brandon's iPhone (AltStore build,
    /// iOS 27) crashed the app outright. A thrown error or a hang
    /// is containable (the 20-second timeout and the failure backoff
    /// handle those); a trap in the attempt is not — the abandoned
    /// task's crash takes the whole process with it. So builds whose
    /// profile lacks the entitlement never attempt the cloud and run
    /// everything on device. Builds that can carry it — entitled
    /// profiles, and App Store builds, which carry no embedded
    /// profile and read as entitled — keep the try-first behaviour
    /// with its timeout and backoff.
    static func shouldAttemptPrivateCloud(entitled: Bool, enabled: Bool, retryAfter: Date, now: Date, modelAvailable: Bool) -> Bool {
        entitled && enabled && now >= retryAfter && modelAvailable
    }

    // MARK: Cloud attempt backoff

    /// After a failed cloud attempt, when the next one may be tried.
    /// Persisted, so a build that cannot use the cloud does not pay
    /// the attempt on every request.
    private static let cloudRetryKey = "appleIntelligence.privateCloudRetryAfter"

    static var cloudRetryAfter: Date {
        Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: cloudRetryKey))
    }

    /// How long a cloud failure backs off, pure and unit-tested: a
    /// minute on an entitled build, where a failure is transient
    /// (offline, quota), and a week without the entitlement, where
    /// the attempt can only fail until the build changes.
    static func cloudBackoff(entitled: Bool) -> TimeInterval {
        entitled ? 60 : 7 * 24 * 3600
    }

    private static func noteCloudFailure() {
        let until = Date().addingTimeInterval(cloudBackoff(entitled: hasPrivateCloudEntitlement))
        UserDefaults.standard.set(until.timeIntervalSince1970, forKey: cloudRetryKey)
    }

    /// A sentence for Settings about Private Cloud Compute, or nil
    /// before iOS 27.
    static var privateCloudStatus: String? {
        #if canImport(FoundationModels)
        if #available(iOS 27, *) {
            guard hasPrivateCloudEntitlement else {
                return "This build does not carry Apple's Private Cloud Compute entitlement (approved App Store builds do). Without it the cloud model cannot run — attempting it crashed the app — so the cloud is not attempted and everything runs on the on-device model."
            }
            let model = PrivateCloudComputeLanguageModel()
            switch model.availability {
            case .available:
                if model.quotaUsage.isLimitReached {
                    return "Private Cloud Compute reached today's limit. Apple Intelligence uses the on-device model until it resets."
                }
                return "Private Cloud Compute is available for long articles and library questions."
            case .unavailable:
                return "Private Cloud Compute is not available to this app or device. Everything runs on the on-device model."
            }
        }
        #endif
        return nil
    }

    /// Whether Apple offers more Private Cloud Compute quota (iCloud+).
    static var canIncreasePrivateCloudLimit: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 27, *), hasPrivateCloudEntitlement { return PrivateCloudComputeLanguageModel().quotaUsage.limitIncreaseSuggestion != nil }
        #endif
        return false
    }

    /// Shows Apple's sheet for more Private Cloud Compute quota.
    static func showPrivateCloudLimitOptions() {
        #if canImport(FoundationModels)
        if #available(iOS 27, *) { PrivateCloudComputeLanguageModel().quotaUsage.limitIncreaseSuggestion?.show() }
        #endif
    }

    // MARK: Generation

    /// Characters per chunk on Private Cloud Compute's 32K context.
    static let cloudChunkLength = 40000

    /// Runs a request over a text of any length and returns cleaned
    /// plain text. Throws `AppleIntelligenceError` with a spoken-ready
    /// message on every failure.
    static func run(_ request: Request, title: String = "", text: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            let state = status
            guard state.isAvailable else { throw AppleIntelligenceError(message: state.message) }
            let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty || !title.isEmpty else {
                throw AppleIntelligenceError(message: "There is no text to work with.")
            }
            return try await withCloudFallback { cloud in
                var length = cloud ? cloudChunkLength : chunkLength
                while true {
                    do {
                        return try await generate(request, title: title, text: source, chunkLength: length, cloud: cloud)
                    } catch let error where isContextOverflow(error) && length > minimumChunkLength {
                        length /= 2
                    }
                }
            }
        }
        #endif
        throw AppleIntelligenceError(message: status.message)
    }

    /// Describes the images in an article's HTML (iOS 27 multimodal
    /// prompts): one line per image, "Image 1: ...". The page's alt
    /// text is passed along as a hint, and on a device the model can
    /// read text inside the image with Vision's OCR tool.
    static func describeImages(html: String?, pageURL: String) async throws -> String {
        let images = imageReferences(inHTML: html ?? "", baseURL: URL(string: pageURL))
        #if canImport(FoundationModels)
        if #available(iOS 27, *) {
            let state = status
            guard state.isAvailable else { throw AppleIntelligenceError(message: state.message) }
            guard !images.isEmpty else { throw AppleIntelligenceError(message: "This article has no images to describe.") }
            var lines: [String] = []
            for (index, image) in images.enumerated() {
                try Task.checkCancellation()
                let label = "Image \(index + 1)"
                guard let picture = await downloadImage(image.url) else {
                    lines.append("\(label): could not be loaded.")
                    continue
                }
                do {
                    let description = try await withCloudFallback { cloud in
                        try await describe(picture, alt: image.alt, cloud: cloud)
                    }
                    lines.append("\(label): \(description)")
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lines.append("\(label): \(message(for: error))")
                }
            }
            return lines.joined(separator: "\n")
        }
        #endif
        throw AppleIntelligenceError(message: "Image descriptions need iOS 27 or later with Apple Intelligence.")
    }

    /// Answers a question from the whole library (iOS 27): the model
    /// searches the articles BlindRSS puts in Spotlight with Core
    /// Spotlight's search tool, then answers and names its sources.
    static func askLibrary(_ question: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 27, *) {
            let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !asked.isEmpty else { throw AppleIntelligenceError(message: "Type a question first.") }
            // A time-scoped question ("a summary of articles from the
            // last hour") cannot go to the search tool: the tool
            // matches on content, not dates, so it returns nothing
            // useful for a window — or a result set whose transcript
            // overflows the on-device context — and the session errors
            // out instead of answering. Answer from the window's
            // articles directly, through the same bounded, chunked
            // path a briefing takes; an empty window is a plain
            // answer, not a failure, and needs no model at all.
            if let window = recentWindow(for: asked) {
                let since = Date().addingTimeInterval(-window.seconds)
                let items = await MainActor.run { Self.recentItems(since: since) }
                guard !items.isEmpty else {
                    // The span labels read as a duration ("the last
                    // hour"), so the answer needs "in"; "today" stands
                    // on its own.
                    return window.label == "today"
                        ? "No articles arrived today."
                        : "No articles arrived in \(window.label)."
                }
                guard status.isAvailable else { throw AppleIntelligenceError(message: status.message) }
                return try await run(.question(asked), text: briefingText(for: items))
            }
            let state = status
            guard state.isAvailable else { throw AppleIntelligenceError(message: state.message) }
            let instructions = "You answer questions about the user's saved news, blog, and podcast articles. "
                + "Always search the articles with the search tool first, then answer only from what it finds, "
                + "naming the articles and feeds you used. If nothing relevant turns up, say so in one sentence. "
                + "Write plain text only, no Markdown, in the language of the question."
            do {
                return try await withCloudFallback { cloud in
                    // The on-device model's small context needs the
                    // focused, compact guide; the server model takes the
                    // tool's complete default.
                    let tool = SpotlightSearchTool(configuration: .init(guide: cloud ? nil : SpotlightSearchTool.Guide.focused()))
                    let session = makeSession(cloud: cloud, tools: [tool], instructions: instructions)
                    do {
                        let answer = cleanOutput(try await session.respond(to: asked).content)
                        guard !answer.isEmpty else { throw AppleIntelligenceError(message: "Apple Intelligence returned an empty answer.") }
                        return answer
                    } catch {
                        // A broad question can overflow the on-device
                        // context with tool results. Answer it from a
                        // bounded digest of the newest articles
                        // instead of failing.
                        guard isContextOverflow(error) else { throw error }
                        let items = await MainActor.run { Self.recentItems(since: .distantPast) }
                        guard !items.isEmpty else { throw error }
                        return try await run(.question(asked), text: briefingText(for: items))
                    }
                }
            } catch let error as AppleIntelligenceError {
                throw error
            } catch {
                throw AppleIntelligenceError(message: message(for: error))
            }
        }
        #endif
        throw AppleIntelligenceError(message: "Asking about your whole library needs iOS 27 or later with Apple Intelligence.")
    }

    #if canImport(FoundationModels)
    /// Seconds a cloud attempt may take before the on-device model
    /// answers instead. App Intents are killed by the system at about
    /// 30 seconds, and without the entitlement the cloud attempt can
    /// hang for minutes — an unbounded try-first made every feature
    /// look dead even though the fallback existed (0.1.18).
    static let cloudTimeout: TimeInterval = 20

    /// Tries Private Cloud Compute first when it can run, then the
    /// on-device model: a network failure, an exhausted quota, a
    /// timeout, or a missing entitlement never cost the user an
    /// answer — the attempt is bounded, and a failure backs off
    /// (`cloudBackoff`) before the cloud is tried again.
    @available(iOS 26, *)
    private static func withCloudFallback(_ body: @escaping (Bool) async throws -> String) async throws -> String {
        if usesPrivateCloud {
            do {
                return try await withTimeout(cloudTimeout) { try await body(true) }
            } catch {
                noteCloudFailure()
            }
        }
        try Task.checkCancellation()
        do {
            return try await body(false)
        } catch let error as AppleIntelligenceError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AppleIntelligenceError(message: message(for: error))
        }
    }

    private struct CloudTimeoutError: Error {}

    /// Runs `body`, giving up after `seconds`. The abandoned task
    /// finishes into the void — a checked continuation resumed exactly
    /// once, by whichever of the worker and the timer claims it
    /// first — because a task group would wait for the hung task at
    /// scope exit and defeat the timeout.
    @available(iOS 26, *)
    private static func withTimeout(_ seconds: TimeInterval,
                                    _ body: @escaping () async throws -> String) async throws -> String {
        final class Gate: @unchecked Sendable {
            let lock = NSLock()
            var claimed = false
            func claim() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if claimed { return false }
                claimed = true
                return true
            }
        }
        let gate = Gate()
        return try await withCheckedThrowingContinuation { continuation in
            Task {
                do {
                    let value = try await body()
                    if gate.claim() { continuation.resume(returning: value) }
                } catch {
                    if gate.claim() { continuation.resume(throwing: error) }
                }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if gate.claim() { continuation.resume(throwing: CloudTimeoutError()) }
            }
        }
    }

    @available(iOS 26, *)
    private static func generate(_ request: Request, title: String, text: String, chunkLength: Int, cloud: Bool) async throws -> String {
        var material = text
        // Condense until the text fits one call. Notes are shorter than
        // their chunk, so this ends; the round cap guards a model that
        // answers at length, after which the notes are cut to fit.
        for _ in 0..<4 {
            let pieces = TranslateService.chunks(of: material, maxLength: chunkLength)
            guard pieces.count > 1 else { break }
            var notes: [String] = []
            for piece in pieces {
                try Task.checkCancellation()
                let note = try await respond(notesPrompt(for: request, chunk: piece), request: request, cloud: cloud)
                if !isEmptyNote(note) { notes.append(note) }
            }
            if notes.isEmpty, case .question = request {
                return "The article does not answer that question."
            }
            material = notes.joined(separator: "\n")
        }
        if material.count > chunkLength { material = String(material.prefix(chunkLength)) }
        let answer = try await respond(finalPrompt(for: request, title: title, text: material), request: request, cloud: cloud)
        let cleaned = cleanOutput(answer)
        guard !cleaned.isEmpty else { throw AppleIntelligenceError(message: "Apple Intelligence returned an empty answer.") }
        return cleaned
    }

    /// A fresh session: a session keeps its whole transcript, which
    /// would overflow the context across chunks. On device, permissive
    /// content transformations let it summarize news about violence,
    /// crime, or politics, which default guardrails refuse.
    @available(iOS 26, *)
    private static func makeSession(cloud: Bool, tools: [any Tool] = [], instructions: String) -> LanguageModelSession {
        if #available(iOS 27, *), cloud {
            return LanguageModelSession(model: PrivateCloudComputeLanguageModel(), tools: tools, instructions: instructions)
        }
        return LanguageModelSession(model: SystemLanguageModel(guardrails: .permissiveContentTransformations),
                                    tools: tools, instructions: instructions)
    }

    @available(iOS 26, *)
    private static func respond(_ prompt: String, request: Request, cloud: Bool) async throws -> String {
        let session = makeSession(cloud: cloud, instructions: instructions(for: request))
        return try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.3)).content
    }

    @available(iOS 27, *)
    private static func describe(_ image: CGImage, alt: String, cloud: Bool) async throws -> String {
        var tools: [any Tool] = []
        #if !targetEnvironment(simulator)
        tools.append(OCRTool())  // Not available in Simulator.
        #endif
        let session = makeSession(cloud: cloud, tools: tools, instructions:
            "You describe images from news and blog articles for a blind reader. "
            + "In two or three sentences, say what the image shows, the setting, and any visible text. "
            + "Write plain text only, no Markdown.")
        let hint = alt.isEmpty ? "" : " The page describes it as: \(alt)"
        let response = try await session.respond {
            "Describe this image.\(hint)"
            Attachment(image).label("article-image")
        }
        let text = cleanOutput(response.content).replacingOccurrences(of: "\n", with: " ")
        guard !text.isEmpty else { throw AppleIntelligenceError(message: "No description came back.") }
        return text
    }

    /// Decodes JPEG, PNG, GIF, HEIC, and WebP through ImageIO; nil for
    /// anything that is not an image or larger than 20 MB.
    private static func downloadImage(_ url: URL) async -> CGImage? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 20_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    @available(iOS 26, *)
    private static func isContextOverflow(_ error: Error) -> Bool {
        if #available(iOS 27, *), let error = error as? LanguageModelError, case .contextSizeExceeded = error { return true }
        if let error = error as? LanguageModelSession.GenerationError, case .exceededContextWindowSize = error { return true }
        return false
    }

    @available(iOS 26, *)
    private static func message(for error: Error) -> String {
        if let error = error as? AppleIntelligenceError { return error.message }
        if #available(iOS 27, *), let error = error as? LanguageModelError {
            switch error {
            case .contextSizeExceeded: return "This article is too long for Apple Intelligence."
            case .guardrailViolation, .refusal: return "Apple Intelligence declined to work with this content."
            case .unsupportedLanguageOrLocale: return "Apple Intelligence does not support this language yet."
            case .rateLimited: return "Apple Intelligence is busy. Try again in a moment."
            case .timeout: return "Apple Intelligence took too long to answer. Try again."
            default: return error.localizedDescription
            }
        }
        if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize: return "This article is too long for Apple Intelligence."
            case .guardrailViolation, .refusal: return "Apple Intelligence declined to work with this content."
            case .unsupportedLanguageOrLocale: return "Apple Intelligence does not support this language yet."
            case .assetsUnavailable: return "Apple Intelligence's model is not ready. Try again later."
            case .rateLimited, .concurrentRequests: return "Apple Intelligence is busy. Try again in a moment."
            default: return error.localizedDescription
            }
        }
        return error.localizedDescription
    }
    #endif

    // MARK: Article images (pure, unit-tested)

    /// The article's pictures: each `<img>` with a web address (src or a
    /// lazy-loading data-src), resolved against the page, without
    /// duplicates or 1-pixel trackers, and with its alt text.
    static func imageReferences(inHTML html: String, baseURL: URL?, limit: Int = 8) -> [(url: URL, alt: String)] {
        guard let tags = try? NSRegularExpression(pattern: "<img\\b[^>]*>", options: .caseInsensitive) else { return [] }
        var result: [(url: URL, alt: String)] = []
        var seen = Set<String>()
        for match in tags.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range, in: html) else { continue }
            let tag = String(html[range])
            if attribute("width", in: tag) == "1" || attribute("height", in: tag) == "1" { continue }
            guard let src = attribute("src", in: tag).flatMap({ $0.hasPrefix("data:") ? nil : $0 })
                    ?? attribute("data-src", in: tag),
                  let url = URL(string: decodeEntities(src), relativeTo: baseURL)?.absoluteURL,
                  url.scheme == "http" || url.scheme == "https",
                  seen.insert(url.absoluteString).inserted else { continue }
            result.append((url: url, alt: decodeEntities(attribute("alt", in: tag) ?? "")))
            if result.count == limit { break }
        }
        return result
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "(?:\\s)" + NSRegularExpression.escapedPattern(for: name) + "\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for group in 1...3 {
            if let range = Range(match.range(at: group), in: tag) {
                return String(tag[range]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: On-device translation

    /// Translates paragraphs with Apple's on-device translation
    /// (Translation framework) when the article's language and the
    /// device language are both downloaded. Returns nil when it cannot,
    /// and the reader falls back to the public translation services.
    static func translateOnDevice(_ paragraphs: [String], to target: Locale.Language) async -> [String]? {
        #if canImport(Translation)
        if #available(iOS 26, *) {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(String(paragraphs.joined(separator: " ").prefix(2000)))
            guard let detected = recognizer.dominantLanguage?.rawValue else { return nil }
            let source = Locale.Language(identifier: detected)
            guard source.languageCode != target.languageCode,
                  await LanguageAvailability().status(from: source, to: target) == .installed else { return nil }
            let session = TranslationSession(installedSource: source, target: target)
            var result: [String] = []
            for paragraph in paragraphs {
                guard let response = try? await session.translate(paragraph) else { return nil }
                result.append(response.targetText)
            }
            return result
        }
        #endif
        return nil
    }
}

/// A failure with a message ready to show and speak.
struct AppleIntelligenceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
