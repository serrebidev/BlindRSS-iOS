// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import AppIntents
import ImagePlayground
import SwiftUI

/// Reading pane (desktop reading pane and article window). Continuous text
/// in a ScrollView so it stays usable at the largest Dynamic Type sizes;
/// headings carry the header trait for Rotor navigation (WCAG 1.3.1).
struct ArticleReaderView: View {
    @Environment(AudioPlayer.self) private var player
    @Environment(\.openURL) private var openURL
    @State private var fullText: [ReaderBlock]?
    @State private var isFetchingFullText = false
    @State private var transcript: [String]?
    @State private var isFetchingTranscript = false
    @State private var translatedBlocks: [ReaderBlock]?
    @State private var showTranslation = false
    @State private var isTranslating = false
    /// Spoken and shown when translation fails; the original blocks
    /// stay on screen, so a failure never blanks the article (#13).
    @State private var translationFailure: String?
    /// Opt-in automatic translation and its target language (#13),
    /// persisted across articles and launches.
    @AppStorage(TranslationTarget.autoTranslateStorageKey) private var autoTranslate = false
    @AppStorage(TranslationTarget.storageKey) private var targetLanguageCode = TranslationTarget.defaultCode()

    private var resolvedTargetCode: String {
        TranslationTarget.resolvedCode(stored: targetLanguageCode)
    }

    private var resolvedTargetName: String {
        TranslationTarget.localizedName(forCode: resolvedTargetCode)
    }
    @State private var discussionThread: ForumService.Thread?
    @State private var discussionFailed = false
    @State private var isFetchingThread = false
    @State private var transcriptNote: String?
    @State private var structuredChapters: [Chapter]?
    @State private var youTubeComments: YouTubeService.YouTubeCommentsResult?
    @State private var isFetchingComments = false
    @State private var isResolvingStream = false
    @State private var aiHeading: String?
    @State private var aiText: String?
    @State private var isThinking = false
    @State private var question = ""
    @State private var textMemo = ReaderTextMemo()
    @AppStorage("appleIntelligence.enabled") private var appleIntelligenceEnabled = true
    let article: Article

    private var youTubeID: String? { YouTubeService.videoID(from: article.url) }
    private var discussionTarget: ForumService.DiscussionTarget? {
        ForumService.recognize(article.url)
    }

    var body: some View {
        // The article's text derivations come from the memo, computed
        // once per article — not once per render, as before. Body
        // re-evaluates on every player state change, progress tick of
        // a fetch, and question keystroke, and each pass re-stripped
        // the article's full HTML and rebuilt its blocks; on a long
        // article that is a visible stall, felt most when backing out
        // of the article, where the pop transition needs the reader's
        // last frames and the list's first frame at the same time.
        let memo = textMemo.prepare(for: article)
        let feedText = memo.feedText
        // The untranslated blocks at this render, whatever is showing:
        // translation (re)starts always run on these, never on an
        // already-translated copy of the article.
        let originalBlocks = fullText ?? memo.feedBlocks
        let bodyBlocks = (showTranslation ? translatedBlocks : nil) ?? originalBlocks
        let descriptionChapters = memo.descriptionChapters
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(article.title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)

                HStack(spacing: 8) {
                    if let feedTitle = article.feed?.title {
                        Text(feedTitle).foregroundStyle(.secondary)
                    }
                    if !article.author.isEmpty {
                        Text(article.author).foregroundStyle(.secondary)
                    }
                    if let date = article.date {
                        Text(date, style: .date).foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)

                if article.hasMedia {
                    Button {
                        player.play(article: article)
                    } label: {
                        Label(player.currentArticle?.id == article.id && player.isPlaying ? "Pause" : "Play",
                              systemImage: player.currentArticle?.id == article.id && player.isPlaying ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
                    .accessibilityHint("Plays the audio or video attached to this article.")
                }

                if let youTubeID {
                    YouTubePlayerView(videoID: youTubeID)
                        // Full width at 16:9; a fixed 220 points was a
                        // thin strip on iPad and cropped on small phones.
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .accessibilityLabel("YouTube video player")
                        .accessibilityHint("Plays the video on this page.")
                }

                HStack(spacing: 12) {
                    Button {
                        Task { await loadFullText(feedText: feedText) }
                    } label: {
                        Label(isFetchingFullText ? "Fetching" : "Fetch Full Text", systemImage: "doc.text.magnifyingglass")
                    }
                    .disabled(isFetchingFullText)
                    .accessibilityHint("Recovers the complete article when the feed only sent a summary.")
                    if article.hasMedia {
                        Button {
                            Task { try? await DownloadService.download(article: article) }
                        } label: {
                            Label("Download", systemImage: "arrow.down.circle")
                        }
                        .accessibilityHint("Downloads the media for offline listening.")
                    }
                    Button {
                        if showTranslation {
                            showTranslation = false
                            Announcer.announce("Showing the original article.")
                        } else if translatedBlocks != nil {
                            showTranslation = true
                            Announcer.announce("Showing the translation.")
                        } else {
                            Task { await translateBody(blocks: bodyBlocks) }
                        }
                    } label: {
                        Label(isTranslating ? "Translating" : (showTranslation ? "Show Original" : "Translate into \(resolvedTargetName)"),
                              systemImage: "character.bubble")
                    }
                    .disabled(isTranslating)
                    .accessibilityLabel(isTranslating ? "Translating article" : (showTranslation ? "Show original text" : "Translate article into \(resolvedTargetName)"))
                    .accessibilityValue(showTranslation ? "Translated into \(resolvedTargetName)" : "Original text")
                    .accessibilityHint("Translates this article into \(resolvedTargetName): on this device with Apple Translate when both languages are downloaded, otherwise with a public translation service. No account or key is needed. If translation fails, the original article stays on screen.")
                }

                // Translation choices (issue #13): target language,
                // the automatic-translation opt-in, and the
                // Original/Translated switch once a translation
                // exists. VoiceOver labels and values name the
                // language in full; the failure line is what keeps a
                // failed translation from ever reading as a blank or
                // broken article.
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Target Language", selection: $targetLanguageCode) {
                        ForEach(TranslationTarget.options(stored: targetLanguageCode), id: \.self) { code in
                            Text(TranslationTarget.localizedName(forCode: code)).tag(code)
                        }
                    }
                    .accessibilityLabel("Target language")
                    .accessibilityValue(resolvedTargetName)
                    .accessibilityHint("Choose the language articles are translated into.")
                    Toggle("Automatically translate articles", isOn: $autoTranslate)
                        .accessibilityHint("When on, each article is translated into \(resolvedTargetName) automatically when it opens.")
                    if translatedBlocks != nil {
                        Picker("Article Text", selection: $showTranslation) {
                            Text("Original").tag(false)
                            Text("Translated").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityLabel("Article text")
                        .accessibilityValue(showTranslation ? "Translated into \(resolvedTargetName)" : "Original")
                        .accessibilityHint("Switches between the original article and its translation into \(resolvedTargetName).")
                    }
                    if let translationFailure {
                        Text(translationFailure)
                            .font(.subheadline)
                            .accessibilityLabel(translationFailure)
                    }
                }
                .onChange(of: targetLanguageCode) { _, _ in
                    // A translation in the old language is not a
                    // translation in the new one: drop it, show the
                    // original, and retranslate at once when the
                    // automatic opt-in is on.
                    translatedBlocks = nil
                    showTranslation = false
                    translationFailure = nil
                    let name = TranslationTarget.localizedName(forCode: TranslationTarget.resolvedCode(stored: targetLanguageCode))
                    Announcer.announce("Target language \(name). Showing the original article.")
                    if autoTranslate {
                        Task { await translateBody(blocks: originalBlocks) }
                    }
                }
                .onChange(of: autoTranslate) { _, enabled in
                    if enabled {
                        Announcer.announce("Automatic translation on. Translating this article into \(resolvedTargetName).")
                        Task { await translateBody(blocks: originalBlocks) }
                    } else {
                        showTranslation = false
                        Announcer.announce("Automatic translation off. Showing the original article.")
                    }
                }
                .onChange(of: showTranslation) { _, showing in
                    // Switching back to Original is already spoken by
                    // the control that asked for it; arriving at the
                    // translation is the change that needs a voice.
                    if showing, translatedBlocks != nil {
                        Announcer.announce(ArticleTranslationDecision.successMessage(targetName: resolvedTargetName))
                    }
                }

                if let youTubeID {
                    // Native stream playback (research 0.1.13): the
                    // resolved stream plays in the app's own player,
                    // with resume, speed, and SponsorBlock skipping,
                    // and can be downloaded for offline listening.
                    HStack(spacing: 12) {
                        Button {
                            Task { await playStream(videoID: youTubeID) }
                        } label: {
                            Label(isResolvingStream ? "Resolving Stream" : "Play Stream", systemImage: "play.rectangle")
                        }
                        .disabled(isResolvingStream)
                        .accessibilityHint("Plays this video's stream in the app player instead of the embedded web player.")
                        Button {
                            Task { await downloadStream(videoID: youTubeID) }
                        } label: {
                            Label("Download Stream", systemImage: "arrow.down.circle")
                        }
                        .disabled(isResolvingStream)
                        .accessibilityHint("Downloads this video's stream for offline listening.")
                    }
                }

                if appleIntelligenceEnabled, AppleIntelligence.isCapable {
                    appleIntelligenceSection(bodyBlocks: bodyBlocks)
                }

                // Structured player chapters (#15) replace the
                // description timestamps once loaded; until then the
                // description list shows, as before.
                if article.chapters.isEmpty,
                   let fallbackChapters = (structuredChapters?.isEmpty == false ? structuredChapters : nil)
                       ?? (descriptionChapters.isEmpty ? nil : descriptionChapters),
                   !fallbackChapters.isEmpty {
                    Text("Chapters").font(.headline).accessibilityAddTraits(.isHeader)
                    ForEach(fallbackChapters) { chapter in
                        Text("\(AudioPlayer.formatTime(chapter.start)) \(chapter.title)")
                            .accessibilityLabel("\(chapter.title), \(AudioPlayer.formatTime(chapter.start))")
                    }
                }

                if !article.chapters.isEmpty {
                    Text("Chapters")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(article.chapters.sorted(by: { $0.start < $1.start })) { chapter in
                        Button {
                            player.seek(to: chapter.start)
                        } label: {
                            Label("\(AudioPlayer.formatTime(chapter.start)) \(chapter.title)", systemImage: "list.bullet")
                        }
                        .accessibilityLabel("\(chapter.title), \(AudioPlayer.formatTime(chapter.start))")
                        .accessibilityHint("Moves playback to this chapter.")
                    }
                }

                // One element per paragraph, so VoiceOver can move through a
                // long article by paragraph and by heading.
                ForEach(Array(bodyBlocks.enumerated()), id: \.offset) { _, block in
                    Text(block.text)
                        .font(block.isHeading ? .headline : .body)
                        .accessibilityAddTraits(block.isHeading ? .isHeader : [])
                        .textSelection(.enabled)
                }

                if let youTubeID {
                    // Desktop YouTube Transcript section: captions as
                    // readable paragraphs under the article.
                    Text("Transcript").font(.headline).accessibilityAddTraits(.isHeader)
                    if let transcript {
                        if transcript.isEmpty {
                            Text("No transcript is available for this video.")
                                .accessibilityLabel("No transcript is available for this video.")
                        } else {
                            if let transcriptNote {
                                Text(transcriptNote)
                                    .accessibilityLabel("Captions used: \(transcriptNote).")
                            }
                            ForEach(Array(transcript.enumerated()), id: \.offset) { _, paragraph in
                                Text(paragraph)
                                    .accessibilityLabel(paragraph)
                                    .textSelection(.enabled)
                            }
                        }
                    } else {
                        Button {
                            Task {
                                isFetchingTranscript = true
                                let result = await YouTubeService.transcript(videoID: youTubeID)
                                transcript = result.paragraphs
                                transcriptNote = result.track.map(YouTubeService.spokenDescription(for:))
                                isFetchingTranscript = false
                                if result.paragraphs.isEmpty {
                                    Announcer.announce("No transcript is available for this video.")
                                } else if let transcriptNote {
                                    Announcer.announce("Transcript loaded, \(transcriptNote).")
                                } else {
                                    Announcer.announce("Transcript loaded.")
                                }
                            }
                        } label: {
                            Label(isFetchingTranscript ? "Loading Transcript" : "Load Transcript", systemImage: "captions.bubble")
                        }
                        .disabled(isFetchingTranscript)
                        .accessibilityHint("Fetches this video's captions in your preferred language and shows them as text.")
                    }

                    // Public comments with attributed replies (#15).
                    // A load failure shows its reason here and never
                    // replaces the video or article text above.
                    Text("Comments").font(.headline).accessibilityAddTraits(.isHeader)
                    if let youTubeComments {
                        if youTubeComments.commentsDisabled {
                            Text("Comments are turned off for this video.")
                                .accessibilityLabel("Comments are turned off for this video.")
                        } else if youTubeComments.lines.isEmpty {
                            Text("No public comments were available.")
                                .accessibilityLabel("No public comments were available.")
                        } else {
                            ForEach(youTubeComments.lines) { line in
                                Text(line.text)
                                    .padding(.leading, CGFloat(line.depth) * 12)
                                    .accessibilityLabel(line.spokenLabel)
                                    .textSelection(.enabled)
                            }
                        }
                        if let limitNote = youTubeComments.limitNote, !youTubeComments.commentsDisabled {
                            Text(limitNote)
                                .accessibilityLabel(limitNote)
                        }
                    } else {
                        Button {
                            Task {
                                isFetchingComments = true
                                youTubeComments = await YouTubeService.fetchComments(videoID: youTubeID)
                                isFetchingComments = false
                                if let youTubeComments {
                                    if let limitNote = youTubeComments.limitNote {
                                        Announcer.announce(limitNote)
                                    } else {
                                        Announcer.announce("Comments loaded. \(youTubeComments.lines.count) comments.")
                                    }
                                }
                            }
                        } label: {
                            Label(isFetchingComments ? "Loading Comments" : "Load Comments", systemImage: "text.bubble")
                        }
                        .disabled(isFetchingComments)
                        .accessibilityHint("Fetches this video's public comments, including replies.")
                    }
                }

                if let discussionTarget {
                    // Complete discussion threads (issue #5): Lemmy,
                    // Reddit, Discourse, Groups.io, Google Groups and
                    // Google Help links load their full thread here;
                    // when the source cannot be read, the article
                    // text above stays and the failure says so.
                    Text("Discussion").font(.headline).accessibilityAddTraits(.isHeader)
                    if let discussionThread {
                        DiscussionCommentsView(thread: discussionThread)
                    } else if discussionFailed {
                        Text("Could not load the complete discussion from \(discussionTarget.sourceLabel). The article above is still available.")
                            .accessibilityLabel("Could not load the complete discussion. The article above is still available.")
                        Button {
                            Task { await loadDiscussion(discussionTarget) }
                        } label: {
                            Label(isFetchingThread ? "Loading Discussion" : "Retry Loading Discussion", systemImage: "text.bubble")
                        }
                        .disabled(isFetchingThread)
                        .accessibilityHint("Tries again to fetch the complete discussion from \(discussionTarget.sourceLabel).")
                    } else {
                        Button {
                            Task { await loadDiscussion(discussionTarget) }
                        } label: {
                            Label(isFetchingThread ? "Loading Discussion" : "Load Discussion", systemImage: "text.bubble")
                        }
                        .disabled(isFetchingThread)
                        .accessibilityHint("Fetches the complete \(discussionTarget.sourceLabel) discussion with authors and nested replies.")
                    }
                }

                if let url = URL(string: article.url) {
                    Link("Open original article", destination: url)
                        .accessibilityHint("Opens the full article in your browser.")
                }
            }
            .padding()
            // Fluid width: the reader fills the window at every screen
            // size, iPhone SE through iPad Pro, portrait and landscape.
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Writing Tools (iOS 18) on selected article text: proofread,
        // summarize, or rewrite a passage.
        .writingTools()
        .annotatesArticle(article.id)
        // Siri onscreen awareness (iOS 18.2): "summarize this" or "send
        // this to Mom" acts on the open article (ArticleEntity).
        .userActivity("org.serrebidev.BlindRSS.article") { activity in
            activity.title = article.title
            if #available(iOS 18.2, *) {
                activity.appEntityIdentifier = EntityIdentifier(for: ArticleEntity.self, identifier: article.id)
            }
        }
        // Chapters rotor: rotate to Chapters, swipe to jump between them.
        .accessibilityRotor("Chapters") {
            ForEach(article.chapters.sorted(by: { $0.start < $1.start })) { chapter in
                AccessibilityRotorEntry(chapter.title, id: chapter.id)
            }
        }
        .task {
            // The article list prefetches full text into the shared
            // cache; open with it already loaded when it is there.
            if fullText == nil, let cached = FullTextCache.shared.blocks(for: article.id) {
                fullText = cached
            }
            // Otherwise start the fetch right away: the feed body stays
            // on screen the whole time (bodyBlocks falls back to the
            // feed blocks until fullText is set), so the reader is never
            // blank or blocked while the full text loads (issue #61).
            if fullText == nil {
                // loadFullText runs the automatic translation itself
                // once the fetched blocks are the ones on screen.
                await loadFullText(feedText: textMemo.feedText, announceFailure: false)
            } else if autoTranslate, let cached = fullText {
                await translateBody(blocks: cached)
            }
        }
        .task {
            // Structured YouTube chapters (#15) load in the background;
            // the description list stays until markers replace it.
            if let youTubeID {
                let chapters = await YouTubeService.fetchChapters(videoID: youTubeID)
                if !chapters.isEmpty { structuredChapters = chapters }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if let url = URL(string: article.url) {
                    ShareLink(item: url) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
    }

    /// Fetches the full text (the Fetch Full Text button and the
    /// automatic load on open share this). The model values are read
    /// here on the main actor; the fetch itself runs off it. Failures of
    /// the automatic load stay silent - the feed body is already on
    /// screen - while a button press reports them.
    private func loadFullText(feedText: String, announceFailure: Bool = true) async {
        guard !isFetchingFullText else { return }
        let articleID = article.id
        let url = article.url
        isFetchingFullText = true
        do {
            let fetched = try await FullTextService.fetchFullText(articleID: articleID, url: url, feedText: feedText,
                                                                  transcribeVideo: true)
            fullText = fetched.blocks
            FullTextCache.shared.store(fetched.blocks, for: articleID)
            AppleIntelligence.adoptVideo(fetched.videoURL, for: article)
            Announcer.announce(fetched.videoURL == nil ? "Full text loaded."
                               : "This article is a video. Its transcript and a Play button are loaded.")
            // Opt-in automatic translation (#13) runs on the fetched
            // blocks, so a later full-text load never leaves a stale
            // translation of the feed teaser on screen.
            if autoTranslate {
                await translateBody(blocks: fetched.blocks)
            } else if showTranslation {
                // The translation on screen was made from the shorter
                // feed text; drop it rather than pass it off as a
                // translation of the full text just fetched.
                translatedBlocks = nil
                showTranslation = false
            }
        } catch {
            if announceFailure { Announcer.announce(error.localizedDescription) }
        }
        isFetchingFullText = false
    }

    /// Loads the complete discussion for a recognized thread link
    /// (issue #5). Failure keeps the article text on screen and says
    /// so; the button then offers a retry instead of a blank section.
    private func loadDiscussion(_ target: ForumService.DiscussionTarget) async {
        guard !isFetchingThread else { return }
        isFetchingThread = true
        discussionFailed = false
        if let thread = await ForumService.thread(for: target) {
            discussionThread = thread
            Announcer.announce(thread.truncated
                ? "Discussion loaded. \(thread.comments.count) comments. \(ForumService.truncatedNote)"
                : "Discussion loaded. \(thread.comments.count) comments.")
        } else {
            discussionFailed = true
            Announcer.announce("Could not load this discussion. The article above is still available.")
        }
        isFetchingThread = false
    }

    /// Translates the visible blocks into the chosen target
    /// language (#13), keeping each block's heading flag so the
    /// translated article navigates the same way. Unchanged content
    /// for the same target comes from the bounded cache and is never
    /// retranslated. On any failure the original blocks stay on
    /// screen with a spoken and visible message: never blank.
    private func translateBody(blocks: [ReaderBlock]) async {
        guard !isTranslating, !blocks.isEmpty else { return }
        let target = resolvedTargetCode
        let targetName = TranslationTarget.localizedName(forCode: target)
        let content = blocks.map(\.text).joined(separator: "\n\n")
        if TranslationTarget.isAlreadyInTarget(content: content, target: target) {
            showTranslation = false
            translationFailure = nil
            Announcer.announce(ArticleTranslationDecision.alreadyInTargetMessage(targetName: targetName))
            return
        }
        if let cached = TranslationCache.shared.translatedBlocks(forContent: content, target: target),
           cached.count == blocks.count {
            applyTranslation(cached, to: blocks, targetName: targetName)
            return
        }
        isTranslating = true
        // Apple Translate first: private, offline, and no rate limits,
        // when the article's language and the target language are both
        // downloaded on this device.
        if let onDevice = await AppleIntelligence.translateOnDevice(blocks.map(\.text),
                                                                    to: Locale.Language(identifier: target)),
           onDevice.count == blocks.count {
            TranslationCache.shared.store(translated: onDevice, forContent: content, target: target)
            isTranslating = false
            applyTranslation(onDevice, to: blocks, targetName: targetName)
            return
        }
        var result: [String] = []
        var failed = false
        for block in blocks {
            if let translated = await TranslateService.translate(block.text, to: target) {
                result.append(translated)
            } else {
                failed = true
                break
            }
        }
        isTranslating = false
        if failed || result.isEmpty {
            // bodyBlocks falls back to the original blocks, so the
            // article remains readable; the failure is both shown
            // above the article and spoken.
            showTranslation = false
            translationFailure = ArticleTranslationDecision.failureMessage(targetName: targetName)
            Announcer.announce(translationFailure ?? ArticleTranslationDecision.failureMessage(targetName: targetName))
        } else {
            TranslationCache.shared.store(translated: result, forContent: content, target: target)
            applyTranslation(result, to: blocks, targetName: targetName)
        }
    }

    /// Shows a finished translation: heading flags are carried over
    /// from the original blocks, and the switch to Translated is
    /// spoken with the language named in full.
    private func applyTranslation(_ texts: [String], to blocks: [ReaderBlock], targetName: String) {
        translatedBlocks = zip(blocks, texts).map { pair in
            ReaderBlock(isHeading: pair.0.isHeading, text: pair.1)
        }
        showTranslation = true
        translationFailure = nil
        // The showTranslation onChange speaks the success message.
    }

    /// Summarize, Key Points, and a question box (Apple Intelligence,
    /// on device). The answer shows under its own heading, one line per
    /// paragraph or point, and is spoken when it arrives.
    @ViewBuilder
    private func appleIntelligenceSection(bodyBlocks: [ReaderBlock]) -> some View {
        Text("Apple Intelligence").font(.headline).accessibilityAddTraits(.isHeader)
        if !AppleIntelligence.status.isAvailable {
            // The section stays visible with its reason (0.1.19): a
            // hidden section reads as a broken app, and the system has
            // been seen to report eligible hardware as ineligible.
            Text(AppleIntelligence.status.message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        HStack(spacing: 12) {
            Button {
                Task { await runAppleIntelligence(.summary, bodyBlocks: bodyBlocks) }
            } label: {
                Label("Summarize", systemImage: "text.append")
            }
            .accessibilityHint("Summarizes this article privately on this device with Apple Intelligence.")
            Button {
                Task { await runAppleIntelligence(.keyPoints, bodyBlocks: bodyBlocks) }
            } label: {
                Label("Key Points", systemImage: "list.bullet")
            }
            .accessibilityHint("Lists this article's key points with Apple Intelligence.")
        }
        .disabled(isThinking)
        HStack(spacing: 12) {
            // iOS 27 multimodal prompts: the article's pictures, described.
            if AppleIntelligence.offersIOS27Features,
               !AppleIntelligence.imageReferences(inHTML: article.content, baseURL: URL(string: article.url)).isEmpty {
                Button {
                    Task {
                        await showResult(heading: "Image Descriptions") {
                            try await AppleIntelligence.describeImages(html: article.content, pageURL: article.url)
                        }
                    }
                } label: {
                    Label("Describe Images", systemImage: "photo")
                }
                .disabled(isThinking)
                .accessibilityHint("Describes the pictures in this article with Apple Intelligence.")
            }
            if #available(iOS 18.1, *) {
                CreateImageButton(title: article.title,
                                  text: bodyBlocks.prefix(20).map(\.text).joined(separator: "\n"))
            }
        }
        HStack(spacing: 12) {
            TextField("Ask about this article", text: $question)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.send)
                .onSubmit { askQuestion(bodyBlocks: bodyBlocks) }
                .accessibilityHint("Type a question, then send. Apple Intelligence answers from this article only.")
            Button("Ask") { askQuestion(bodyBlocks: bodyBlocks) }
                .disabled(isThinking || question.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        if isThinking {
            ProgressView("Apple Intelligence is working")
        }
        if let aiHeading, let aiText {
            Text(aiHeading).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(Array(aiText.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                Text(line).textSelection(.enabled)
            }
        }
    }

    private func askQuestion(bodyBlocks: [ReaderBlock]) {
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty, !isThinking else { return }
        Task { await runAppleIntelligence(.question(asked), bodyBlocks: bodyBlocks) }
    }

    /// Feeds often send only a teaser, so the full article is recovered
    /// first (and shown); YouTube videos add their transcript.
    private func runAppleIntelligence(_ request: AppleIntelligence.Request, bodyBlocks: [ReaderBlock]) async {
        await showResult(heading: request.heading) {
            var text = bodyBlocks.map(\.text).joined(separator: "\n")
            if fullText == nil, !showTranslation {
                text = await AppleIntelligence.readableText(of: article)
                fullText = FullTextCache.shared.blocks(for: article.id)
            }
            if let youTubeID, transcript == nil {
                transcript = await YouTubeService.transcriptParagraphs(videoID: youTubeID)
            }
            if let transcript, !transcript.isEmpty {
                text += "\nTranscript:\n" + transcript.joined(separator: "\n")
            }
            return try await AppleIntelligence.run(request, title: article.title, text: text)
        }
    }

    /// Runs one Apple Intelligence task: progress while it works, then
    /// the result under its heading, spoken when it arrives.
    private func showResult(heading: String, _ work: () async throws -> String) async {
        guard !isThinking else { return }
        isThinking = true
        defer { isThinking = false }
        Announcer.announce("Apple Intelligence is working.")
        do {
            let result = try await work()
            aiHeading = heading
            aiText = result
            Announcer.announce("\(heading). \(result)")
        } catch is CancellationError {
        } catch {
            aiHeading = "Apple Intelligence"
            aiText = error.localizedDescription
            Announcer.announce(error.localizedDescription)
        }
    }

    /// Resolves the video's stream and plays it in the app player on a
    /// detached copy of the article, so resume state stays keyed to
    /// the real article; SponsorBlock segments load alongside.
    private func playStream(videoID: String) async {
        isResolvingStream = true
        guard let url = await YouTubeStreamResolver.playbackURL(videoID: videoID) else {
            isResolvingStream = false
            Announcer.announce("Could not resolve a playable stream for this video.")
            return
        }
        let copy = Article(id: article.id, title: article.title, url: article.url,
                           content: "", mediaURL: url.absoluteString)
        player.play(article: copy)
        isResolvingStream = false
        if player.skipSponsorSegments {
            player.sponsorSegments = await SponsorBlockService.segments(videoID: videoID)
        }
    }

    private func downloadStream(videoID: String) async {
        isResolvingStream = true
        if let url = await YouTubeStreamResolver.playbackURL(videoID: videoID) {
            try? await DownloadService.downloadStream(url: url, for: article)
        } else {
            Announcer.announce("Could not resolve a downloadable stream for this video.")
        }
        isResolvingStream = false
    }
}

/// Image Playground (iOS 18.1; Apple's new Private Cloud Compute image
/// model on iOS 27): an illustration from the article's ideas, kept in
/// the reader with a description and a Share button.
@available(iOS 18.1, *)
private struct CreateImageButton: View {
    @Environment(\.supportsImagePlayground) private var supportsImagePlayground
    @State private var showingPlayground = false
    @State private var createdImage: URL?
    let title: String
    let text: String

    var body: some View {
        if supportsImagePlayground {
            Button {
                showingPlayground = true
            } label: {
                Label("Create Image", systemImage: "photo.badge.plus")
            }
            .accessibilityHint("Opens Image Playground with ideas from this article.")
            .imagePlaygroundSheet(isPresented: $showingPlayground,
                                  concepts: [.extracted(from: text, title: title)]) { url in
                createdImage = url
                Announcer.announce("Image created. Share Created Image is below.")
            }
            if let createdImage {
                ShareLink(item: createdImage) {
                    Label("Share Created Image", systemImage: "square.and.arrow.up")
                }
            }
        }
    }
}

/// One article's text derivations for the reader, computed once and
/// kept: the feed text (the content's HTML stripped, the summary when
/// the content is empty), the reader blocks built from it, and the
/// chapters listed in the description. A plain class, deliberately not
/// @Observable: filling it during a body pass must never invalidate
/// the view. The reader gets a fresh identity per article (ContentView
/// tags it with the article id), so the memo starts empty for each new
/// article; the stored id also covers reuse without a new identity.
private final class ReaderTextMemo {
    private var articleID: String?
    private(set) var feedText = ""
    private(set) var feedBlocks: [ReaderBlock] = []
    private(set) var descriptionChapters: [Chapter] = []

    @discardableResult
    func prepare(for article: Article) -> ReaderTextMemo {
        guard articleID != article.id else { return self }
        articleID = article.id
        let plainContent = HTMLText.plainText(from: article.content)
        feedText = plainContent.isEmpty ? HTMLText.plainText(from: article.summary) : plainContent
        feedBlocks = HTMLText.blocks(fromPlainText: feedText)
        descriptionChapters = YouTubeService.chapters(fromDescription: plainContent)
        return self
    }
}

extension View {
    /// Onscreen awareness (iOS 18.4): this view shows that article, so
    /// Siri and Apple Intelligence can act on "this one" in a list too.
    @ViewBuilder
    func annotatesArticle(_ id: String) -> some View {
        if #available(iOS 18.4, *) {
            appEntityIdentifier(EntityIdentifier(for: ArticleEntity.self, identifier: id))
        } else {
            self
        }
    }

    /// Full Apple Intelligence Writing Tools on this view's text (iOS 18).
    @ViewBuilder
    func writingTools() -> some View {
        if #available(iOS 18, *) {
            writingToolsBehavior(.complete)
        } else {
            self
        }
    }
}
