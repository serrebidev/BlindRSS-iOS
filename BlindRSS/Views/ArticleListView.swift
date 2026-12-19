// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftData
import SwiftUI
import UIKit

/// Article list (desktop article list). This view carries the port's core
/// VoiceOver pattern, from ios-swiftui-accessibility-techniques:
///
/// - Each row is one combined element: title, feed, date, read and favorite
///   state, and "has audio" are spoken once, in that order.
/// - Every touch swipe action is also a VoiceOver action with a Label icon
///   on the same row. Neither user group gets an action the other cannot
///   reach. Swipes are touch-only (`touchSwipeActions`): VoiceOver would
///   otherwise list them too, first, out of the chosen order.
/// - A hint is present because swipe actions exist; it names the result,
///   never the gesture.
/// - Custom Rotors (Unread, Favorites, With Audio) use `.accessibilityRotor`
///   so rotate-plus-swipe jumps between matching articles.
/// - `.isHeader` traits on section headers enable Rotor heading navigation.
struct ArticleListView: View {
    @Environment(\.modelContext) private var context
    @Environment(AudioPlayer.self) private var player
    @Query private var allArticles: [Article]
    @State private var store = LibraryStore()
    @State private var searchText = ""
    @State private var articleToShare: Article?
    /// Desktop article filters and sorting (Ctrl+1..6 views, Sort menu).
    @State private var mediaFilter = "all"
    /// The persisted sort choice (issue #14): field and direction,
    /// defaulting to newest first so nothing changes until the user
    /// picks another order. Stored raw keys feed the shared
    /// ArticleSortPreference, decoded with a safe fallback.
    @AppStorage(ArticleSortPreference.fieldStorageKey) private var sortFieldRaw = ArticleSortField.date.rawValue
    @AppStorage(ArticleSortPreference.directionStorageKey) private var sortDirectionRaw = ArticleSortDirection.descending.rawValue

    private var sortPreference: ArticleSortPreference {
        ArticleSortPreference(storedField: sortFieldRaw, storedDirection: sortDirectionRaw)
    }
    @AppStorage(ArticleAction.storageKey) private var storedActionOrder = ""
    @AppStorage(ArticleTitleCollapse.storageKey) private var collapseDuplicateTitles = false
    @AppStorage("appleIntelligence.enabled") private var appleIntelligenceEnabled = true
    @State private var showingBriefing = false

    let selection: LibrarySelection
    let feed: Feed?
    /// Persistent-search and category browsing (desktop Searches and
    /// Categories in the feed tree). When either is set it replaces the
    /// library/feed scope.
    var savedSearch: SavedSearch? = nil
    var categoryName: String? = nil
    @Binding var selectedArticle: Article?

    init(selection: LibrarySelection, feed: Feed?, savedSearch: SavedSearch? = nil,
         categoryName: String? = nil, selectedArticle: Binding<Article?>) {
        self.selection = selection
        self.feed = feed
        self.savedSearch = savedSearch
        self.categoryName = categoryName
        _selectedArticle = selectedArticle
        // The query is scoped to what this list can show, and fetches only
        // the columns the rows and the in-memory filter touch. The old
        // query pulled every article in the library — full text included —
        // into memory at first render, a main-thread stall at open that
        // grew with the library. Article text faults in per row, only for
        // rows on screen, when one is opened, searched, or matched by a
        // saved search.
        var descriptor = FetchDescriptor<Article>(
            sortBy: [SortDescriptor(\Article.date, order: .reverse)])
        descriptor.propertiesToFetch = [\.title, \.date, \.author, \.isRead, \.isFavorite,
                                        \.mediaURL, \.mediaType, \.labels, \.movedCategory,
                                        \.hiddenFromFeed, \.feed]
        if savedSearch == nil, categoryName == nil {
            if let feedID = feed?.id {
                switch selection {
                case .all:
                    descriptor.predicate = #Predicate { $0.feed?.id == feedID && !$0.hiddenFromFeed }
                case .unread:
                    descriptor.predicate = #Predicate { $0.feed?.id == feedID && !$0.isRead && !$0.hiddenFromFeed }
                case .read:
                    descriptor.predicate = #Predicate { $0.feed?.id == feedID && $0.isRead && !$0.hiddenFromFeed }
                case .favorites:
                    descriptor.predicate = #Predicate { $0.feed?.id == feedID && $0.isFavorite && !$0.hiddenFromFeed }
                case .errors:
                    descriptor.predicate = #Predicate { _ in false }
                }
            } else {
                switch selection {
                case .all:
                    descriptor.predicate = #Predicate { !$0.hiddenFromFeed }
                case .unread:
                    descriptor.predicate = #Predicate { !$0.isRead && !$0.hiddenFromFeed }
                case .read:
                    descriptor.predicate = #Predicate { $0.isRead && !$0.hiddenFromFeed }
                case .favorites:
                    descriptor.predicate = #Predicate { $0.isFavorite && !$0.hiddenFromFeed }
                case .errors:
                    descriptor.predicate = #Predicate { _ in false }
                }
            }
        }
        _allArticles = Query(descriptor)
    }

    /// One filtering pass. Body calls this once per render and shares the
    /// result with the list, rotors, and toolbar; it used to be a computed
    /// property evaluated five times per render, each a full filter and sort.
    private func filteredArticles() -> [Article] {
        // Desktop search scope: titles only, or titles and article text.
        let titlesOnly = UserDefaults.standard.string(forKey: "searchScope") == "titles"
        var scoped = allArticles
        if let savedSearch {
            scoped = allArticles.filter { savedSearch.matches($0, titlesOnly: titlesOnly) }
        } else if let categoryName {
            scoped = allArticles.filter { article in
                // A moved article appears under its new category only;
                // category membership is the feed's category, a rule or
                // delete move, or a label, as on the desktop. Membership
                // is by branch: opening Tech shows Tech / News too, while
                // a flat category still matches only itself.
                if article.hiddenFromFeed,
                   !(article.movedCategory.map { CategoryPath.contains(categoryName, $0) } ?? false) { return false }
                return (article.feed.map { CategoryPath.contains(categoryName, $0.category) } ?? false)
                        || (article.movedCategory.map { CategoryPath.contains(categoryName, $0) } ?? false)
                        || article.labels.contains(where: { CategoryPath.contains(categoryName, $0) })
            }
        }
        // The plain feed/library scope is not re-checked here: the
        // fetch descriptor's predicate already applied the feed, the
        // read-state selection, and the hidden-from-feed rule before
        // these articles were fetched (see init), and walking every
        // result to ask again — a feed relationship read per article —
        // was pure cost on a large backlog (issue #25). What remains is
        // what the query cannot express: the media filter and search.
        var result = scoped.filter { article in
            switch mediaFilter {
            case "with": if !article.hasMedia { return false }
            case "without": if article.hasMedia { return false }
            default: break
            }
            // Raw content search only: stripping HTML for every article
            // on every render was the list's biggest CPU cost.
            if searchText.isEmpty { return true }
            if titlesOnly { return article.title.localizedCaseInsensitiveContains(searchText) }
            return article.title.localizedCaseInsensitiveContains(searchText)
                || article.content.localizedCaseInsensitiveContains(searchText)
                || article.author.localizedCaseInsensitiveContains(searchText)
        }
        if collapseDuplicateTitles {
            result = ArticleTitleCollapse.collapsed(result)
        }
        // One shared sorting function for every scope this list can
        // show (regular feeds, library views, saved searches,
        // categories, smart folders), with a deterministic tie-break
        // (issue #14). The query pre-sorts newest-first only to fetch
        // in a sensible order; this decides the displayed order.
        return ArticleSorting.sorted(result, preference: sortPreference)
    }

    var body: some View {
        let articles = filteredArticles()
        // Checked once per render, not per row.
        let offersAppleIntelligence = appleIntelligenceEnabled && AppleIntelligence.isCapable
        // Parsed once per render and shared by every row.
        let actionOrder = ArticleAction.order(from: storedActionOrder)
            .filter { $0 != .summarize || offersAppleIntelligence }
        Group {
            if articles.isEmpty {
                VStack(spacing: 12) {
                    ContentUnavailableView("No Articles", systemImage: "doc.text",
                                           description: Text("Pull to refresh, or choose another view."))
                    // Hosted paging (#7, audit 3298 finding 5): an
                    // empty filtered view (e.g. Unread with every
                    // held article already read) must still offer
                    // Load Older, so the row lives here too, not
                    // only at the end of a non-empty list.
                    if savedSearch == nil, categoryName == nil, selection != .errors {
                        HostedLoadOlderRow(feed: feed, viewName: selection.rawValue)
                    }
                }
            } else {
                // Rows are tagged, not buttons, so the list selection
                // pushes the reader on iPhone.
                List(selection: $selectedArticle) {
                    ForEach(articles) { article in
                        // Keep this HStack. The row's own shape is dynamic
                        // (annotatesArticle checks the iOS version), and
                        // without one fixed container per row the list
                        // builds every article's row before it can open.
                        HStack {
                            ArticleRow(article: article, actionOrder: actionOrder) {
                                selectedArticle = article
                            }
                        }
                        .tag(article)
                    }
                    // Hosted paging (#7): older pages append at the
                    // list end without touching the rows above.
                    if savedSearch == nil, categoryName == nil, selection != .errors {
                        HostedLoadOlderRow(feed: feed, viewName: selection.rawValue)
                    }
                }
                .onChange(of: selectedArticle) { _, article in
                    guard let article else { return }
                    // Opening a podcast plays it, as activating one does on
                    // the desktop; the reader still opens with its notes.
                    if article.hasMedia, player.currentArticle?.id != article.id {
                        player.play(article: article)
                    }
                    // Opening marks read quietly: the reader appearing is the feedback.
                    store.markOpenedRead(article, in: context)
                }
                // Custom Rotors: two-finger rotate, then swipe to jump
                // between matching articles (technique: Rotor).
                .accessibilityRotor("Unread") {
                    ForEach(articles.filter { !$0.isRead }) { article in
                        AccessibilityRotorEntry(article.title, id: article.id)
                    }
                }
                .accessibilityRotor("Favorites") {
                    ForEach(articles.filter { $0.isFavorite }) { article in
                        AccessibilityRotorEntry(article.title, id: article.id)
                    }
                }
                .accessibilityRotor("With Audio") {
                    ForEach(articles.filter { $0.hasMedia }) { article in
                        AccessibilityRotorEntry(article.title, id: article.id)
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Search articles")
        // Speaking the new order (issue #14): the list re-sorts at
        // once, and the change is announced because the rows under
        // VoiceOver focus have just been reordered.
        .onChange(of: sortPreference) { _, newPreference in
            Announcer.announce(newPreference.spokenLabel)
        }
        // A search Siri or Apple Intelligence sent (SearchArticlesIntent).
        .task(id: AppNavigator.shared.searchText) {
            guard let term = AppNavigator.shared.searchText else { return }
            AppNavigator.shared.searchText = nil
            searchText = term
            Announcer.announce("Searching for \(term).")
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.markAllRead(in: articles, context: context)
                } label: {
                    Label("Mark All Read", systemImage: "envelope.open")
                }
                .accessibilityHint("Marks every article in this list as read.")
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }
            ToolbarItem(placement: .secondaryAction) {
                Menu {
                    Picker("Media", selection: $mediaFilter) {
                        Text("Media and Non-media").tag("all")
                        Text("With Media Only").tag("with")
                        Text("Without Media Only").tag("without")
                    }
                    Picker("Sort By", selection: $sortFieldRaw) {
                        ForEach(ArticleSortField.allCases) { field in
                            Text(field.title).tag(field.rawValue)
                        }
                    }
                    Picker("Sort Order", selection: $sortDirectionRaw) {
                        ForEach(ArticleSortDirection.allCases) { direction in
                            Text(direction.title).tag(direction.rawValue)
                        }
                    }
                } label: {
                    Label("Filter and Sort", systemImage: "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel("Filter and Sort")
                .accessibilityValue(sortPreference.spokenLabel)
                .accessibilityHint("Filters by media and chooses the article sort field and order. \(sortPreference.spokenLabel)")
            }
            if offersAppleIntelligence, !articles.isEmpty {
                ToolbarItem(placement: .secondaryAction) {
                    Button {
                        showingBriefing = true
                    } label: {
                        Label("Brief Me", systemImage: "newspaper")
                    }
                    .accessibilityHint("Apple Intelligence sums up the newest unread articles in this list.")
                }
            }
        }
        .sheet(isPresented: $showingBriefing) {
            // The newest unread articles here, or the newest of any when
            // everything is read.
            let unread = articles.filter { !$0.isRead }
            let chosen = Array((unread.isEmpty ? articles : unread).prefix(30))
            AppleIntelligenceSheet(title: "Briefing") {
                try await AppleIntelligence.briefing(of: chosen)
            }
        }
    }
}

/// Ask Your Library (iOS 27): a question about every article, answered
/// by Apple Intelligence searching the library through Spotlight.
struct AskLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var lines: [String] = []
    @State private var isThinking = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Question", text: $question, axis: .vertical)
                        .submitLabel(.send)
                        .onSubmit(ask)
                        .accessibilityHint("For example: what did my feeds say about the election this week?")
                    Button("Ask", action: ask)
                        .disabled(isThinking || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if isThinking {
                        ProgressView("Apple Intelligence is searching your articles")
                    }
                }
                if !lines.isEmpty {
                    Section {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(line).textSelection(.enabled)
                        }
                    } header: {
                        Text("Answer").accessibilityAddTraits(.isHeader)
                    }
                }
            }
            .writingTools()
            .navigationTitle("Ask Your Library")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func ask() {
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty, !isThinking else { return }
        isThinking = true
        Announcer.announce("Searching your articles.")
        Task {
            let answer: String
            do { answer = try await AppleIntelligence.askLibrary(asked) } catch { answer = error.localizedDescription }
            lines = answer.components(separatedBy: "\n")
            isThinking = false
            Announcer.announce(answer)
        }
    }
}

/// An Apple Intelligence result in a sheet: progress while the model
/// works, then the answer one line per paragraph or point, spoken when
/// it arrives.
struct AppleIntelligenceSheet: View {
    let title: String
    let work: @MainActor () async throws -> String
    @State private var lines: [String]?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let lines {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(line).textSelection(.enabled)
                        }
                    } else {
                        ProgressView("Apple Intelligence is working")
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .writingTools()
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                let result: String
                do { result = try await work() } catch { result = error.localizedDescription }
                lines = result.components(separatedBy: "\n")
                Announcer.announce(result)
            }
        }
    }
}

/// One article row. Touch swipes and VoiceOver actions are kept in sync here:
/// adding an action means adding it in both places.
private struct ArticleRow: View {
    @Environment(\.modelContext) private var context
    @Environment(AudioPlayer.self) private var player
    @Environment(\.openURL) private var openURL
    @State private var store = LibraryStore()
    @State private var showingShare = false
    @State private var showingSummary = false
    @State private var confirmingDelete = false
    @AccessibilityFocusState private var voFocused: Bool
    @AppStorage("confirmDeleteArticles") private var confirmDelete = true
    @AppStorage("articlePreviews") private var showPreviews = true
    /// The row's preview of the article, derived once when the row
    /// appears (see the onAppear below); empty until then, and while
    /// previews are turned off in Settings.
    @State private var preview = ""

    /// The article's recovered full text, once the shared cache has it.
    private var spokenFullText: String? { FullTextCache.shared.spokenText(for: article.id) }

    let article: Article
    let actionOrder: [ArticleAction]
    let onOpen: () -> Void

    /// Desktop asks before deleting articles by default (confirm delete
    /// setting); Settings can turn the confirmation off.
    private func requestDelete() {
        if confirmDelete { confirmingDelete = true }
        else { store.deleteArticle(article, in: context) }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: statusImage)
                .foregroundStyle(article.isRead ? Color.secondary : Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(article.title)
                    .font(article.isRead ? .body : .body.bold())
                    .foregroundStyle(.primary)
                HStack(spacing: 8) {
                    if let feedTitle = article.feed?.title {
                        Text(feedTitle).font(.caption).foregroundStyle(.secondary)
                    }
                    if let date = article.date {
                        Text(date, style: .date).font(.caption).foregroundStyle(.secondary)
                    }
                    if article.isFavorite {
                        Image(systemName: "star.fill").foregroundStyle(.yellow).accessibilityHidden(true)
                    }
                    if article.hasMedia {
                        Image(systemName: "play.circle").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                if showPreviews, !preview.isEmpty {
                    Text(preview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        // One VoiceOver element per row, spoken once in a fixed order.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(article.title)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(article.hasMedia ? "Plays the episode and opens its notes. Shows article actions."
                                            : "Shows article actions.")
        .accessibilityAddTraits(.isButton)
        .accessibilityFocused($voFocused)
        .annotatesArticle(article.id)
        .onAppear {
            // Text articles prefetch their full text as rows appear, so
            // it is ready to be read at the end of the row's announcement.
            // The cache check comes first: rows re-appear every time the
            // list comes back (leaving the reader, scrolling), and the
            // strip below faults in the article's full text — content is
            // not among the query's fetched properties — and strips its
            // HTML on the main thread. Once the cache holds the article
            // there is nothing to prefetch, so skip the strip entirely;
            // every visible row paying it again on the way back from the
            // reader was a felt lag on the Back button.
            // The row's preview shares this one strip (see
            // ArticlePreviewMemo): when the cache holds the article,
            // the preview comes from the cached text and nothing is
            // stripped at all.
            if FullTextCache.shared.blocks(for: article.id) == nil {
                // With previews off, media rows pay no strip at all,
                // exactly as before previews existed.
                let wantsPreview = showPreviews && preview.isEmpty
                if wantsPreview || !article.hasMedia {
                    let content = HTMLText.plainText(from: article.content, url: article.url)
                    let feedText = content.isEmpty ? HTMLText.plainText(from: article.summary, url: article.url) : content
                    if wantsPreview {
                        preview = ArticlePreviewMemo.shared.preview(for: article.id) {
                            ArticlePreview.text(fullText: nil, feedText: feedText)
                        }
                    }
                    if !article.hasMedia {
                        FullTextCache.shared.prefetch(articleID: article.id, url: article.url, feedText: feedText)
                    }
                }
            } else if showPreviews, preview.isEmpty {
                preview = ArticlePreviewMemo.shared.preview(for: article.id) {
                    ArticlePreview.text(fullText: FullTextCache.shared.spokenText(for: article.id), feedText: "")
                }
            }
        }
        .onChange(of: showPreviews) { _, on in
            // Turned on while the list is already on screen: a row that
            // already appeared takes its preview from the cache when
            // it has the article, without faulting the text in again.
            guard on, preview.isEmpty,
                  let fullText = FullTextCache.shared.spokenText(for: article.id) else { return }
            preview = ArticlePreviewMemo.shared.preview(for: article.id) {
                ArticlePreview.text(fullText: fullText, feedText: "")
            }
        }
        .onChange(of: spokenFullText) { _, newText in
            // The fetch finished while this row holds VoiceOver focus:
            // read the full text now, after the row's own announcement.
            if voFocused, let newText, !newText.isEmpty { Announcer.announce(newText) }
        }
        // Touch swipe actions (sighted and low-vision path).
        .touchSwipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                requestDelete()
            } label: { Label("Delete", systemImage: "trash") }
            Button {
                store.toggleFavorite(article, in: context)
            } label: { Label(article.isFavorite ? "Unfavorite" : "Favorite",
                            systemImage: article.isFavorite ? "star.slash" : "star") }
                .tint(.yellow)
            Button {
                store.setRead(article, read: !article.isRead, in: context)
            } label: { Label(article.isRead ? "Mark Unread" : "Mark Read",
                            systemImage: article.isRead ? "envelope.badge" : "envelope.open") }
        }
        .touchSwipeActions(edge: .leading, allowsFullSwipe: false) {
            if article.hasMedia {
                Button {
                    player.play(article: article)
                } label: { Label("Play", systemImage: "play.fill") }
                    .tint(.green)
            }
            Button {
                showingShare = true
            } label: { Label("Share", systemImage: "square.and.arrow.up") }
        }
        // VoiceOver custom actions: the touch set plus more, in the order
        // chosen in Settings, Article Actions. Label icons are included for
        // Switch Control and Voice Control ("Show actions for ...").
        .accessibilityActions {
            ForEach(actionOrder) { action in
                if let label = label(for: action) {
                    Button { perform(action) } label: { Label(label, systemImage: action.systemImage) }
                }
            }
        }
        .shareSheet(isPresented: $showingShare, urlString: article.url)
        .sheet(isPresented: $showingSummary) {
            AppleIntelligenceSheet(title: "Summary") {
                try await AppleIntelligence.run(.summary, title: article.title,
                                                text: await AppleIntelligence.readableText(of: article))
            }
        }
        .confirmationDialog("Delete Article", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { store.deleteArticle(article, in: context) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(article.title)
        }
    }

    /// The action's name for this article, or nil when it does not apply
    /// (media actions on an article without audio, links without a URL).
    private func label(for action: ArticleAction) -> String? {
        switch action {
        case .openInBrowser, .copyLink, .share:
            return URL(string: article.url) == nil ? nil : action.title
        case .download, .play, .addToQueue:
            return article.hasMedia ? action.title : nil
        case .toggleRead:
            return article.isRead ? "Mark Unread" : "Mark Read"
        case .favorite:
            return article.isFavorite ? "Remove Favorite" : "Favorite"
        case .read, .delete, .summarize:
            return action.title
        }
    }

    private func perform(_ action: ArticleAction) {
        switch action {
        case .openInBrowser: if let url = URL(string: article.url) { openURL(url) }
        case .download: Task { try? await DownloadService.download(article: article) }
        case .read: onOpen()
        case .toggleRead: store.setRead(article, read: !article.isRead, in: context)
        case .favorite: store.toggleFavorite(article, in: context)
        case .play: player.play(article: article)
        case .addToQueue: player.enqueue(article)
        case .copyLink:
            UIPasteboard.general.string = article.url
            Announcer.announce("Link copied.")
        case .share: showingShare = true
        case .delete: requestDelete()
        case .summarize: showingSummary = true
        }
    }

    private var statusImage: String {
        if article.hasMedia { return "play.circle.fill" }
        return article.isRead ? "envelope.open" : "envelope.fill"
    }

    /// Spoken after the label: feed, date, then state, so a blind user hears
    /// the same scan pattern on every row.
    private var accessibilityValue: String {
        var parts: [String] = []
        if let feedTitle = article.feed?.title { parts.append(feedTitle) }
        if let date = article.date {
            parts.append(date.formatted(date: .abbreviated, time: .shortened))
        }
        parts.append(article.isRead ? "read" : "unread")
        if article.isFavorite { parts.append("favorite") }
        if article.hasMedia { parts.append("has audio") }
        // The preview goes after the article's info, so it is heard
        // in the same order it is shown. When the full text is in the
        // cache it takes the preview's place — it starts with the
        // same text and goes on from there — and goes last: VoiceOver
        // reads the label, then the value, so it is heard at the end
        // of the row's announcement.
        if let fullText = spokenFullText, !fullText.isEmpty {
            parts.append(fullText)
        } else if showPreviews, !preview.isEmpty {
            parts.append(preview)
        }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Article actions order

/// Article row actions, in the order VoiceOver offers them. Open in Browser,
/// Download, and Copy Link come first by default; Settings, Article Actions
/// reorders.
enum ArticleAction: String, CaseIterable, Identifiable {
    case openInBrowser, download, copyLink, read, toggleRead, favorite, play, addToQueue, share, delete, summarize

    static let storageKey = "articleActionOrder"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openInBrowser: return "Open in Browser"
        case .download: return "Download Media"
        case .read: return "Read"
        case .toggleRead: return "Mark Read or Unread"
        case .favorite: return "Favorite"
        case .play: return "Play"
        case .addToQueue: return "Add to Play Queue"
        case .copyLink: return "Copy Link"
        case .share: return "Share"
        case .delete: return "Delete"
        case .summarize: return "Summarize with Apple Intelligence"
        }
    }

    var systemImage: String {
        switch self {
        case .openInBrowser: return "safari"
        case .download: return "arrow.down.circle"
        case .read: return "doc.text"
        case .toggleRead: return "envelope.open"
        case .favorite: return "star"
        case .play: return "play.fill"
        case .addToQueue: return "list.bullet"
        case .copyLink: return "doc.on.doc"
        case .share: return "square.and.arrow.up"
        case .delete: return "trash"
        case .summarize: return "text.append"
        }
    }

    /// The saved order. Unknown names are dropped and actions added in a
    /// later version go at the end, so an old setting never hides one.
    static func order(from stored: String) -> [ArticleAction] {
        var order: [ArticleAction] = []
        for name in stored.split(separator: ",") {
            if let action = ArticleAction(rawValue: String(name)), !order.contains(action) { order.append(action) }
        }
        return order + allCases.filter { !order.contains($0) }
    }

    static func stored(_ order: [ArticleAction]) -> String {
        order.map(\.rawValue).joined(separator: ",")
    }
}

/// Settings, Article Actions: the order of the article actions VoiceOver
/// offers. Reorder by dragging in Edit mode, or with each row's Move actions.
struct ArticleActionOrderView: View {
    @AppStorage(ArticleAction.storageKey) private var stored = ""

    var body: some View {
        let order = ArticleAction.order(from: stored)
        List {
            Section {
                ForEach(Array(order.enumerated()), id: \.element) { index, action in
                    Label(action.title, systemImage: action.systemImage)
                        .accessibilityLabel("\(action.title), \(index + 1) of \(order.count)")
                        .accessibilityHint("Shows move actions.")
                        .accessibilityAction { move(action, to: index - 1, in: order) } label: {
                            Label("Move Up", systemImage: "arrow.up")
                        }
                        .accessibilityAction { move(action, to: index + 1, in: order) } label: {
                            Label("Move Down", systemImage: "arrow.down")
                        }
                        .accessibilityAction { move(action, to: 0, in: order) } label: {
                            Label("Move to Top", systemImage: "arrow.up.to.line")
                        }
                }
                .onMove { source, destination in
                    var reordered = order
                    reordered.move(fromOffsets: source, toOffset: destination)
                    stored = ArticleAction.stored(reordered)
                }
            } footer: {
                Text("VoiceOver offers article actions in this order. Actions that do not apply to an article, such as Play on an article without audio, are left out.")
            }
            Section {
                Button("Reset to Default Order") {
                    stored = ""
                    Announcer.announce("Default order restored.")
                }
            }
        }
        .navigationTitle("Article Actions")
        .toolbar { EditButton() }
    }

    private func move(_ action: ArticleAction, to target: Int, in order: [ArticleAction]) {
        guard order.indices.contains(target), let index = order.firstIndex(of: action), index != target else { return }
        var reordered = order
        reordered.remove(at: index)
        reordered.insert(action, at: target)
        stored = ArticleAction.stored(reordered)
        Announcer.announce("\(action.title) moved to position \(target + 1).")
    }
}

// MARK: - Touch swipe actions

/// Swipe actions for touch only. SwiftUI also lists a row's swipe actions
/// in the VoiceOver Actions rotor, ahead of the row's own accessibility
/// actions, so every action was offered twice and the order chosen in
/// Settings, Article Actions was lost behind Delete, Favorite, and Mark
/// Read. While VoiceOver runs, rows offer only their accessibility actions.
private struct TouchSwipeActions<Actions: View>: ViewModifier {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    let edge: HorizontalEdge
    let allowsFullSwipe: Bool
    let actions: Actions

    func body(content: Content) -> some View {
        if voiceOverEnabled {
            content
        } else {
            content.swipeActions(edge: edge, allowsFullSwipe: allowsFullSwipe) { actions }
        }
    }
}

extension View {
    func touchSwipeActions<Actions: View>(edge: HorizontalEdge = .trailing, allowsFullSwipe: Bool = true,
                                          @ViewBuilder content: () -> Actions) -> some View {
        modifier(TouchSwipeActions(edge: edge, allowsFullSwipe: allowsFullSwipe, actions: content()))
    }
}

// MARK: - Share sheet bridge

private struct ShareSheetModifier: ViewModifier {
    @Binding var isPresented: Bool
    let urlString: String

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            if let url = URL(string: urlString) {
                ShareSheet(items: [url])
            }
        }
    }
}

private extension View {
    func shareSheet(isPresented: Binding<Bool>, urlString: String) -> some View {
        modifier(ShareSheetModifier(isPresented: isPresented, urlString: urlString))
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
