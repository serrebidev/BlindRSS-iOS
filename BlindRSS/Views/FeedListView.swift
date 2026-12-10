// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftData
import SwiftUI
import UIKit

/// Feed and folder list (desktop feed tree). Swipe actions for touch are
/// mirrored as VoiceOver custom actions on the same rows, and hints are
/// present because swipe actions exist (techniques: Accessibility Hint).
struct FeedListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Feed.title) private var feeds: [Feed]
    @Query(sort: \SavedSearch.position) private var savedSearches: [SavedSearch]
    @State private var store = LibraryStore()
    @State private var showingAddFeed = false
    @State private var showingSettings = false
    @State private var showingAskLibrary = false
    @AppStorage("appleIntelligence.enabled") private var appleIntelligenceEnabled = true
    @State private var editingFeed: Feed?
    @State private var archiveFeed: Feed?
    @State private var isRefreshing = false
    @AccessibilityFocusState private var addButtonFocused: Bool

    @Binding var selection: SidebarItem?

    /// Unread and favorite counts for the whole library in one pass.
    /// Body computes this once per render and hands it to every row; it
    /// used to be a computed property read three times per row, so 698
    /// feeds meant about 2,000 full-library passes per render.
    private struct Counts {
        var unreadByFeedID: [String: Int] = [:]
        var unread = 0
        var favorites = 0
        var errors = 0
    }

    private func libraryCounts() -> Counts {
        var counts = Counts()
        // Counted in the store, never by walking the object graph: the old
        // loop faulted every article of every feed — full text included —
        // into memory on the main thread at first render, which is what
        // made the app slow to open on a large library.
        counts.favorites = (try? context.fetchCount(
            FetchDescriptor<Article>(predicate: #Predicate { $0.isFavorite }))) ?? 0
        // One light fetch of the unread set (relationship only, no text
        // columns) serves both the total and the per-feed badges.
        var unreadDescriptor = FetchDescriptor<Article>(predicate: #Predicate { !$0.isRead })
        unreadDescriptor.propertiesToFetch = [\.feed]
        let unreadArticles = (try? context.fetch(unreadDescriptor)) ?? []
        counts.unread = unreadArticles.count
        for article in unreadArticles {
            if let feedID = article.feed?.id {
                counts.unreadByFeedID[feedID, default: 0] += 1
            }
        }
        for feed in feeds where feed.lastError != nil { counts.errors += 1 }
        return counts
    }

    var body: some View {
        let counts = libraryCounts()
        let folders = CategoryPath.folders(for: feeds)
        VStack(spacing: 0) {
            if isPhone {
                // iPhone: large Add Feed and More buttons first, then the Feeds
                // heading, so both come before it for VoiceOver and are easy
                // to hit. The navigation bar is hidden here. Outside the List,
                // which left a blank band above its first section.
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Button {
                            showingAddFeed = true
                        } label: {
                            Label("Add Feed", systemImage: "plus")
                                .frame(maxWidth: .infinity, minHeight: 52)
                        }
                        .accessibilityFocused($addButtonFocused)
                        .accessibilityHint("Opens the add feed form.")
                        .keyboardShortcut("n", modifiers: .command)
                        Menu {
                            refreshAllButton
                            if offersLibraryQuestions { askLibraryButton }
                            settingsButton
                        } label: {
                            Label("More", systemImage: "ellipsis.circle")
                                .frame(maxWidth: .infinity, minHeight: 52)
                        }
                        .menuStyle(.button)
                        .accessibilityHint("Refresh All and Settings.")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .font(.title3)
                    Text("Feeds")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.horizontal)
                .padding(.top, 4)
                .background(Color(.systemGroupedBackground))
            }
            // Rows are tagged, not buttons: List selection is what makes the
            // split view open the article list on iPhone.
            List(selection: $selection) {
                Section {
                    ForEach(LibrarySelection.allCases) { view in
                        Label(view.title, systemImage: view.systemImage)
                            .tag(SidebarItem.library(view))
                            .accessibilityLabel(view.title)
                            .accessibilityValue(badgeValue(for: view, counts: counts))
                            .accessibilityAddTraits(.isButton)
                    }
                } header: {
                    Text("Library")
                        .accessibilityAddTraits(.isHeader)
                }

                // Desktop's saved Searches and the article Categories
                // (feed categories, rule moves and labels) are browsable
                // from the tree as well.
                if !savedSearches.isEmpty {
                    Section {
                        ForEach(savedSearches) { search in
                            Label(search.name, systemImage: "magnifyingglass")
                                .tag(SidebarItem.savedSearch(search))
                                .accessibilityLabel("Search: \(search.name)")
                                .accessibilityAddTraits(.isButton)
                        }
                    } header: {
                        Text("Searches")
                            .accessibilityAddTraits(.isHeader)
                    }
                }

                let browsableCategories = articleCategories()
                if !browsableCategories.isEmpty {
                    Section {
                        ForEach(browsableCategories, id: \.self) { name in
                            Label(name, systemImage: "tag")
                                .tag(SidebarItem.category(name))
                                .accessibilityLabel("Category: \(CategoryPath.spoken(name))")
                                .accessibilityAddTraits(.isButton)
                        }
                    } header: {
                        Text("Categories")
                            .accessibilityAddTraits(.isHeader)
                    }
                }

                // The desktop feed tree: nested folders keyed by full
                // path, each expandable, each announced root first so
                // two folders named News can be told apart by ear. A
                // flat library is the same list it always was, one
                // top-level folder per category.
                if !folders.isEmpty {
                    Section {
                        ForEach(folders) { folder in
                            CategoryFolderView(folder: folder) { feed in
                                AnyView(feedRow(feed, unread: counts.unreadByFeedID[feed.id] ?? 0))
                            }
                        }
                    } header: {
                        Text("Folders")
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
            // Library section sits right under the Feeds heading.
            .contentMargins(.top, isPhone ? 0 : nil, for: .scrollContent)
        }
        .listStyle(.sidebar)
        .refreshable {
            await store.refreshAll(feeds: feeds, in: context)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingAddFeed = true
                } label: {
                    Label("Add Feed", systemImage: "plus")
                }
                .accessibilityFocused($addButtonFocused)
                .accessibilityHint("Opens the add feed form.")
                .keyboardShortcut("n", modifiers: .command)
            }
            ToolbarItem(placement: .secondaryAction) { refreshAllButton }
            if offersLibraryQuestions {
                ToolbarItem(placement: .secondaryAction) { askLibraryButton }
            }
            ToolbarItem(placement: .secondaryAction) { settingsButton }
        }
        .toolbar(isPhone ? .hidden : .automatic, for: .navigationBar)
        .sheet(isPresented: $showingAddFeed, onDismiss: { addButtonFocused = true }) {
            AddFeedView()
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
        .sheet(isPresented: $showingAskLibrary) {
            AskLibraryView()
        }
        .sheet(item: $editingFeed) { feed in
            FeedEditView(feed: feed)
        }
        .sheet(item: $archiveFeed) { feed in
            NavigationStack { PodcastArchiveView(feed: feed) }
        }
    }

    /// Every category an article can be browsed under: feed categories
    /// plus rule/delete moves and labels.
    private func articleCategories() -> [String] {
        var names = Set<String>()
        for feed in feeds { names.insert(feed.category) }
        // Moves and labels live on articles, but only those two columns
        // are fetched — the old walk faulted every article's full text
        // into memory on every render, a second full-library pass at open.
        var descriptor = FetchDescriptor<Article>()
        descriptor.propertiesToFetch = [\.movedCategory, \.labels]
        for article in (try? context.fetch(descriptor)) ?? [] {
            if let moved = article.movedCategory { names.insert(moved) }
            names.formUnion(article.labels)
        }
        // Ancestors too: Tech is browsable even when every feed
        // sits in Tech / News, and opening it shows the branch.
        return CategoryPath.allPaths(Array(names))
    }

    /// iPad keeps the toolbar: hiding the sidebar's bar there would also
    /// hide the sidebar button.
    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    private var refreshAllButton: some View {
        Button {
            Task {
                isRefreshing = true
                await store.refreshAll(feeds: feeds, in: context)
                isRefreshing = false
            }
        } label: {
            Label("Refresh All", systemImage: "arrow.clockwise")
        }
        .disabled(isRefreshing)
        .accessibilityHint("Fetches new articles from every feed.")
        .keyboardShortcut("r", modifiers: .command)
    }

    private var offersLibraryQuestions: Bool { appleIntelligenceEnabled && AppleIntelligence.offersIOS27Features }

    private var askLibraryButton: some View {
        Button {
            showingAskLibrary = true
        } label: {
            Label("Ask Your Library", systemImage: "books.vertical")
        }
        .accessibilityHint("Ask Apple Intelligence a question about all your articles.")
    }

    private var settingsButton: some View {
        Button {
            showingSettings = true
        } label: {
            Label("Settings", systemImage: "gear")
        }
    }

    private func badgeValue(for view: LibrarySelection, counts: Counts) -> String {
        switch view {
        case .unread:
            return counts.unread > 0 ? "\(counts.unread) unread" : ""
        case .favorites:
            return "\(counts.favorites) favorites"
        case .errors:
            return counts.errors > 0 ? "\(counts.errors) feeds with errors" : ""
        default: return ""
        }
    }

    @ViewBuilder
    private func feedRow(_ feed: Feed, unread: Int) -> some View {
        HStack {
            Text(feed.title)
            Spacer()
            if unread > 0 {
                Text("\(unread)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if feed.lastError != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .tag(SidebarItem.feed(feed))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(feed.title)
        .accessibilityValue(feedValue(feed, unread: unread))
        .accessibilityHint("Shows feed actions.")
        .accessibilityAddTraits(.isButton)
        // Touch swipe actions.
        .touchSwipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleteFeed(feed)
            } label: { Label("Delete", systemImage: "trash") }
            Button {
                markAllRead(feed)
            } label: { Label("Mark All Read", systemImage: "envelope.open") }
        }
        // VoiceOver custom actions, with icons for the Switch Control
        // and Voice Control actions menus. Per-feed Refresh deliberately
        // lives in Feed Properties, not on Home: it was both a Home row
        // action and an accidental full-swipe target.
        .accessibilityAction { selection = .feed(feed) } label: { Label("Open", systemImage: "doc.text") }
        .accessibilityAction { markAllRead(feed) } label: { Label("Mark All Read", systemImage: "envelope.open") }
        .accessibilityAction { editingFeed = feed } label: { Label("Edit Feed", systemImage: "pencil") }
        .accessibilityAction { archiveFeed = feed } label: { Label("Podcast Archive", systemImage: "archivebox") }
        .accessibilityAction {
            if YouTubeBackfill.channelID(fromFeedURL: feed.url) != nil {
                Task { _ = await YouTubeBackfill.backfill(feed: feed, in: context) }
            } else {
                Announcer.announce("Backfill older videos works on YouTube channel feeds. \(feed.title) is not one.")
            }
        } label: { Label("Backfill Older Videos", systemImage: "clock.arrow.circlepath") }
        .accessibilityAction { deleteFeed(feed) } label: { Label("Delete", systemImage: "trash") }
    }

    /// Clears the selection first so the article list never shows a
    /// deleted feed.
    private func deleteFeed(_ feed: Feed) {
        if selection == .feed(feed) { selection = nil }
        // Hosted feeds unsubscribe on the server first (#8); a failure
        // is announced by the store and the feed stays in the list.
        Task { await store.removeFeed(feed, in: context) }
    }

    private func feedValue(_ feed: Feed, unread: Int) -> String {
        var parts: [String] = []
        parts.append(unread > 0 ? "\(unread) unread" : "no unread")
        if let error = feed.lastError { parts.append("Error: \(error)") }
        return parts.joined(separator: ", ")
    }

    private func markAllRead(_ feed: Feed) {
        store.markAllRead(in: feed.articles, context: context)
    }
}

/// One folder in the feed tree, recursive: an expandable group whose
/// label speaks the full path ("Folder Tech, News", never a bare News
/// that could be either branch), holding a row that opens the whole
/// branch's articles, its subfolders, and the feeds filed directly in
/// it. Feed rows come from the list so their actions and badges are
/// identical at every depth.
private struct CategoryFolderView: View {
    let folder: CategoryFolder
    let feedRow: (Feed) -> AnyView
    @State private var isExpanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Label("All articles in \(CategoryPath.leaf(of: folder.path))", systemImage: "doc.text")
                .tag(SidebarItem.category(folder.path))
                .accessibilityLabel("All articles in folder \(CategoryPath.spoken(folder.path))")
                .accessibilityHint("Shows every article in this folder and the folders under it.")
                .accessibilityAddTraits(.isButton)
            ForEach(folder.children) { child in
                CategoryFolderView(folder: child, feedRow: feedRow)
            }
            ForEach(folder.feeds) { feed in
                feedRow(feed)
            }
        } label: {
            Label(CategoryPath.leaf(of: folder.path), systemImage: "folder")
                .accessibilityLabel("Folder \(CategoryPath.spoken(folder.path))")
                .accessibilityValue(folder.feedCount == 1 ? "1 feed" : "\(folder.feedCount) feeds")
                .accessibilityAddTraits(.isHeader)
        }
    }
}
