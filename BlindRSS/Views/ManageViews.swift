// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import AuthenticationServices
import AVKit
import SwiftData
import SwiftUI
import UIKit

/// Deleted Articles view (desktop Deleted Articles): restore or purge.
/// Every row mirrors touch swipes with VoiceOver actions.
struct DeletedArticlesView: View {
    @Environment(\.modelContext) private var context
    // Permanently deleted rows stay in the store as refresh tombstones
    // (#9); the recoverable bin shows only soft deletes.
    @Query(filter: #Predicate<DeletedArticle> { $0.purged == false },
           sort: \DeletedArticle.deletedAt, order: .reverse) private var deleted: [DeletedArticle]
    @State private var store = LibraryStore()

    var body: some View {
        Group {
            if deleted.isEmpty {
                ContentUnavailableView("No Deleted Articles", systemImage: "trash",
                                       description: Text("Deleted articles appear here and can be restored."))
            } else {
                List(deleted) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title ?? "Untitled")
                        Text(item.deletedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(item.title ?? "Untitled")
                    .accessibilityValue("Deleted \(item.deletedAt.formatted(date: .abbreviated, time: .shortened))")
                    .accessibilityHint("Shows restore options.")
                    .touchSwipeActions(edge: .trailing) {
                        Button(role: .destructive) { store.purgeDeleted(item, in: context) } label: { Label("Delete Permanently", systemImage: "trash.fill") }
                        Button { store.restoreDeleted(item, in: context) } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
                    }
                    .accessibilityAction { store.restoreDeleted(item, in: context) } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
                    .accessibilityAction { store.purgeDeleted(item, in: context) } label: { Label("Delete Permanently", systemImage: "trash.fill") }
                }
            }
        }
        .navigationTitle("Deleted Articles")
    }
}

/// Smart Folders (desktop Smart Folders): rule-based virtual folders.
struct SmartFoldersView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \SmartFolder.position) private var folders: [SmartFolder]
    @State private var name = ""
    @State private var readState = "unread"
    @State private var titleContains = ""
    @State private var hasMediaOnly = false

    var body: some View {
        List {
            Section {
                ForEach(folders) { folder in
                    NavigationLink(folder.name) {
                        SmartFolderArticlesView(folder: folder)
                    }
                    .accessibilityLabel(folder.name)
                    .touchSwipeActions(edge: .trailing) {
                        Button(role: .destructive) { context.delete(folder); try? context.save() } label: { Label("Delete", systemImage: "trash") }
                    }
                    .accessibilityAction { context.delete(folder); try? context.save() } label: { Label("Delete Smart Folder", systemImage: "trash") }
                }
            } header: { Text("Folders").accessibilityAddTraits(.isHeader) }

            Section {
                TextField("Folder name", text: $name).accessibilityLabel("Folder name")
                Picker("Articles", selection: $readState) {
                    Text("All").tag("all"); Text("Unread").tag("unread"); Text("Favorites").tag("favorites")
                }
                .accessibilityElement(children: .contain).accessibilityLabel("Articles")
                TextField("Title contains", text: $titleContains).accessibilityLabel("Title contains")
                Toggle("With audio or video only", isOn: $hasMediaOnly)
                Button("Create Smart Folder") {
                    guard !name.isEmpty else { return }
                    context.insert(SmartFolder(name: name, readState: readState, titleContains: titleContains, hasMediaOnly: hasMediaOnly, position: folders.count))
                    try? context.save()
                    Announcer.announce("Created smart folder \(name).")
                    name = ""; titleContains = ""
                }
                .accessibilityHint("Creates a folder that collects matching articles automatically.")
            } header: { Text("New Folder").accessibilityAddTraits(.isHeader) }
        }
        .navigationTitle("Smart Folders")
    }
}

private struct SmartFolderArticlesView: View {
    @Query(sort: \Article.date, order: .reverse) private var all: [Article]
    let folder: SmartFolder
    var body: some View {
        List(all.filter { folder.matches($0) }) { article in
            VStack(alignment: .leading, spacing: 4) {
                Text(article.title)
                Text(article.feed?.title ?? "").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(article.title)
            .accessibilityValue(article.isRead ? "read" : "unread")
        }
        .navigationTitle(folder.name)
    }
}

/// Filter Rules (desktop Filter Rules): act on articles as they arrive.
/// A rule can combine the desktop's actions — mark read, favorite,
/// delete, skip notification, move to a category, label — and can stop
/// the pipeline so later rules do not run for that article.
struct FilterRulesView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \FilterRule.position) private var rules: [FilterRule]
    @State private var name = ""
    @State private var field = "title"
    @State private var contains = ""
    @State private var doMarkRead = true
    @State private var doFavorite = false
    @State private var doDelete = false
    @State private var skipNotification = false
    @State private var moveCategory = ""
    @State private var labelCategory = ""
    @State private var stop = false

    static func actionsSummary(_ rule: FilterRule) -> String {
        let actions = rule.effectiveActions
        var parts: [String] = []
        if actions.markRead { parts.append("mark read") }
        if actions.favorite { parts.append("favorite") }
        if actions.delete { parts.append("delete") }
        if rule.skipNotification { parts.append("skip notification") }
        if !rule.moveCategory.isEmpty { parts.append("move to \(rule.moveCategory)") }
        if !rule.labelCategory.isEmpty { parts.append("label \(rule.labelCategory)") }
        if rule.stop { parts.append("stop") }
        return parts.isEmpty ? "no actions" : parts.joined(separator: ", ")
    }

    var body: some View {
        List {
            Section {
                ForEach(rules) { rule in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(rule.name)
                            Text("\(rule.field) contains \(rule.contains): \(Self.actionsSummary(rule))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("Enabled", isOn: Binding(get: { rule.enabled }, set: { rule.enabled = $0; try? context.save() }))
                            .labelsHidden().accessibilityLabel("Enabled")
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(rule.name)
                    .accessibilityHint("Shows rule actions.")
                    .touchSwipeActions(edge: .trailing) {
                        Button(role: .destructive) { context.delete(rule); try? context.save() } label: { Label("Delete", systemImage: "trash") }
                    }
                    .accessibilityAction { context.delete(rule); try? context.save() } label: { Label("Delete Rule", systemImage: "trash") }
                }
            } header: { Text("Rules").accessibilityAddTraits(.isHeader) }

            Section {
                TextField("Rule name", text: $name).accessibilityLabel("Rule name")
                Picker("Field", selection: $field) {
                    Text("Title").tag("title"); Text("Content").tag("content"); Text("Feed").tag("feed"); Text("Author").tag("author")
                }.accessibilityElement(children: .contain).accessibilityLabel("Field")
                TextField("Contains", text: $contains).accessibilityLabel("Contains")
                Toggle("Mark as Read", isOn: $doMarkRead).accessibilityLabel("Mark as Read")
                Toggle("Mark as Favorite", isOn: $doFavorite).accessibilityLabel("Mark as Favorite")
                Toggle("Delete Article", isOn: $doDelete).accessibilityLabel("Delete Article")
                Toggle("Do Not Notify", isOn: $skipNotification).accessibilityLabel("Do Not Notify")
                TextField("Move to Category (optional)", text: $moveCategory).accessibilityLabel("Move to Category")
                TextField("Label (optional)", text: $labelCategory).accessibilityLabel("Label")
                Toggle("Stop Processing Further Rules", isOn: $stop).accessibilityLabel("Stop Processing Further Rules")
                Button("Create Filter Rule") {
                    guard !name.isEmpty, !contains.isEmpty else { return }
                    // The legacy single action mirrors the toggles; with
                    // none of the three chosen it stays empty, so a
                    // move/label-only rule gains no phantom action from
                    // the pre-0.1.12 fallback in effectiveActions.
                    let legacy = doDelete ? "delete" : (doFavorite ? "favorite" : (doMarkRead ? "markRead" : ""))
                    let rule = FilterRule(name: name, field: field, contains: contains, action: legacy, position: rules.count)
                    rule.doMarkRead = doMarkRead
                    rule.doFavorite = doFavorite
                    rule.doDelete = doDelete
                    rule.skipNotification = skipNotification
                    rule.moveCategory = moveCategory.trimmingCharacters(in: .whitespaces)
                    rule.labelCategory = labelCategory.trimmingCharacters(in: .whitespaces)
                    rule.stop = stop
                    context.insert(rule)
                    try? context.save()
                    Announcer.announce("Created filter rule \(name).")
                    name = ""; contains = ""; moveCategory = ""; labelCategory = ""
                }
                .accessibilityHint("Applies this rule to new articles as feeds refresh.")
            } header: { Text("New Rule").accessibilityAddTraits(.isHeader) }
        }
        .navigationTitle("Filter Rules")
    }
}

/// Unified discovery (desktop Finding Podcasts, Detecting Feeds on a
/// Page, and the podcast directories in one place). One search field:
/// type a name to search Apple Podcasts and gPodder together, or paste
/// a site or feed URL to detect its feeds via the page itself and
/// feedsearch.dev. Every result subscribes with one tap.
struct DiscoverView: View {
    @Environment(\.modelContext) private var context
    @State private var store = LibraryStore()
    @State private var query = ""
    @State private var podcasts: [PodcastService.SearchResult] = []
    @State private var feeds: [PodcastService.FeedResult] = []
    @State private var videos: [YouTubeService.VideoResult] = []
    @State private var sourceFailures: [SourceFailure] = []
    @State private var youtubeAccount = YouTubeAccount.shared
    @State private var isSearching = false
    @State private var hasSearched = false
    // Persisted discovery choices (#19), desktop discovery_country and
    // discovery_language equivalents. Empty means the device locale.
    @AppStorage("discoverSource") private var discoverSourceRaw = DiscoverSource.all.rawValue
    @AppStorage("discoverCountry") private var discoverCountry = ""
    @AppStorage("discoverLanguage") private var discoverLanguage = ""

    private var selectedSource: DiscoverSource {
        DiscoverSource(rawValue: discoverSourceRaw) ?? .all
    }

    private var resolvedLocale: DiscoverLocale {
        DiscoverLocale.resolve(storedCountry: discoverCountry, storedLanguage: discoverLanguage)
    }

    var body: some View {
        List {
            Section {
                Picker("Discovery source", selection: $discoverSourceRaw) {
                    ForEach(DiscoverSource.allCases) { source in
                        Text(source.title).tag(source.rawValue)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Discovery source")
                .accessibilityValue(selectedSource.title)
                .accessibilityHint("Chooses which directories to search. All sources searches every directory at once.")
                if selectedSource.selectionSupportsLocale {
                    Picker("Discovery country", selection: $discoverCountry) {
                        Text("Device default (\(DiscoverLocale.device.country))").tag("")
                        ForEach(DiscoverLocale.countryChoices, id: \.code) { choice in
                            Text("\(choice.name) (\(choice.code))").tag(choice.code)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Discovery country")
                    .accessibilityValue(discoverCountry.isEmpty
                                        ? "Device default, \(DiscoverLocale.device.country)"
                                        : (DiscoverLocale.countryChoices.first { $0.code == discoverCountry }?.name ?? discoverCountry))
                    .accessibilityHint("Scopes Apple Podcasts and Google News results to this country's storefront and edition. Other directories have no country setting.")
                    Picker("Discovery language", selection: $discoverLanguage) {
                        Text("Device default (\(DiscoverLocale.device.language))").tag("")
                        ForEach(DiscoverLocale.languageChoices, id: \.code) { choice in
                            Text(choice.name).tag(choice.code)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Discovery language")
                    .accessibilityValue(discoverLanguage.isEmpty
                                        ? "Device default, \(DiscoverLocale.device.language)"
                                        : (DiscoverLocale.languageChoices.first { $0.code == discoverLanguage }?.name ?? discoverLanguage))
                    .accessibilityHint("Sets the language for Apple Podcasts and Google News results. Other directories have no language setting.")
                    Text("Country and language apply to Apple Podcasts and Google News only.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Country and language apply to Apple Podcasts and Google News. Choose All sources, All podcast sources, All RSS feed sources, Apple Podcasts, or Google News to use them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Country and language apply to Apple Podcasts and Google News only.")
                }
            } header: {
                Text("Discovery Options").accessibilityAddTraits(.isHeader)
            }
            Section {
                NavigationLink { AwesomeRSSView() } label: {
                    Label("Browse Awesome RSS Catalogue", systemImage: "books.vertical")
                }
                .accessibilityHint("Opens curated feed lists by country and topic.")
            }
            if youtubeAccount.isSignedIn {
                Section {
                    NavigationLink { YouTubeFeedView(kind: .subscriptions) } label: {
                        Label("YouTube Subscriptions", systemImage: "play.square.stack")
                    }
                    .accessibilityHint("Latest videos from your YouTube subscriptions.")
                    NavigationLink { YouTubeFeedView(kind: .recommendations) } label: {
                        Label("YouTube Recommendations", systemImage: "sparkles.rectangle.stack")
                    }
                    .accessibilityHint("Videos YouTube recommends for your account.")
                    NavigationLink { YouTubeSyncSettingsView() } label: {
                        Label("YouTube Subscription Sync", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .accessibilityLabel("YouTube Subscription Sync settings")
                    .accessibilityHint("Adds your YouTube subscriptions to a chosen category and shows recommendations in your article list.")
                } header: { Text("YouTube Account").accessibilityAddTraits(.isHeader) }
            }
            if !sourceFailures.isEmpty {
                Section {
                    ForEach(sourceFailures) { failure in
                        Text("\(failure.source.title): \(failure.message)")
                            .foregroundStyle(.secondary)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(failure.source.title) could not be searched. \(failure.message)")
                            .accessibilityHint("Results from the other sources are still shown below.")
                    }
                } header: { Text("Sources That Could Not Be Searched").accessibilityAddTraits(.isHeader) }
            }
            if !videos.isEmpty {
                Section {
                    ForEach(videos) { video in
                        NavigationLink { VideoResultView(video: video) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(video.title)
                                Text([video.channel, video.durationText].filter { !$0.isEmpty }.joined(separator: ", "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityLabel(video.title)
                        .accessibilityValue([video.channel, video.durationText].filter { !$0.isEmpty }.joined(separator: ", "))
                        .accessibilityHint("Opens this video with its player and transcript.")
                    }
                } header: { Text("Videos").accessibilityAddTraits(.isHeader) }
            }
            if !podcasts.isEmpty {
                Section {
                    ForEach(podcasts) { result in
                        subscribeButton(title: result.title,
                                        detail: "Apple Podcasts, \(result.artistName ?? "Podcast")",
                                        feedURL: result.feedUrl)
                    }
                } header: { Text("Podcasts").accessibilityAddTraits(.isHeader) }
            }
            // Directory results group under their source, the way the
            // desktop's directory search lists each directory's hits.
            ForEach(groupedFeeds, id: \.source) { group in
                Section {
                    ForEach(group.results) { result in
                        subscribeButton(title: result.title,
                                        detail: "\(group.source), \(result.website ?? "RSS feed")",
                                        feedURL: result.url)
                    }
                } header: { Text(group.source).accessibilityAddTraits(.isHeader) }
            }
            if hasSearched, podcasts.isEmpty, feeds.isEmpty, videos.isEmpty, !isSearching {
                Text("No feeds or podcasts found.")
                    .accessibilityLabel("No feeds or podcasts found.")
            }
        }
        .searchable(text: $query, prompt: "Search feeds and podcasts, or paste a URL")
        .onSubmit(of: .search) { Task { await runSearch() } }
        .overlay { if isSearching { ProgressView("Searching").accessibilityLabel("Searching") } }
        .navigationTitle("Search Feeds and Podcasts")
    }

    private var groupedFeeds: [(source: String, results: [PodcastService.FeedResult])] {
        var order: [String] = []
        var bySource: [String: [PodcastService.FeedResult]] = [:]
        for result in feeds {
            let key = result.source.isEmpty ? "gPodder" : result.source
            if bySource[key] == nil { order.append(key) }
            bySource[key, default: []].append(result)
        }
        return order.map { (source: $0, results: bySource[$0] ?? []) }
    }

    private func subscribeButton(title: String, detail: String, feedURL: String?) -> some View {
        Button {
            Task {
                if let feedURL { _ = try? await store.addFeed(urlString: feedURL, in: context) }
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
        .accessibilityHint("Subscribes to this feed.")
    }

    private func runSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        hasSearched = true
        podcasts = []
        feeds = []
        videos = []
        sourceFailures = []
        // One search across the chosen sources (#19): a pasted URL uses
        // Feedsearch and the website scan; a name uses the selected
        // directories, with the chosen locale applied only where a
        // provider takes one. Failures are labelled per source and
        // never discard the successful results.
        let outcome = await DiscoverySearch.search(
            term: trimmed, selection: selectedSource, locale: resolvedLocale)
        podcasts = outcome.podcasts
        feeds = outcome.feeds
        videos = outcome.videos
        sourceFailures = outcome.failures
        isSearching = false
        var announcement = "\(outcome.resultCount) results found."
        if !outcome.failures.isEmpty {
            let names = outcome.failures.map(\.source.title).joined(separator: ", ")
            announcement += " \(names) could not be searched."
        }
        Announcer.announce(announcement)
    }
}

/// Podcast Archive (desktop Podcast Archive): back catalogue from the
/// Wayback Machine, with batch download.
struct PodcastArchiveView: View {
    @Environment(\.modelContext) private var context
    @State private var store = LibraryStore()
    @State private var filter = ""
    @AppStorage(ArticleSortPreference.fieldStorageKey) private var sortFieldRaw = ArticleSortField.date.rawValue
    @AppStorage(ArticleSortPreference.directionStorageKey) private var sortDirectionRaw = ArticleSortDirection.descending.rawValue
    /// Bumped after a recovery run so the status section re-reads.
    @State private var statusRevision = 0
    @Bindable var feed: Feed

    private var archiveStatus: PodcastArchiveStatus {
        _ = statusRevision
        return PodcastArchiveStatusStore.load(feedID: feed.id)
    }

    private var episodes: [Article] {
        // The shared article sort (issue #14), defaulting to the
        // newest-first order this list always used.
        let preference = ArticleSortPreference(storedField: sortFieldRaw, storedDirection: sortDirectionRaw)
        return ArticleSorting.sorted(feed.articles.filter { $0.hasMedia }
            .filter { filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter) },
            preference: preference)
    }

    var body: some View {
        List {
            Section {
                Text(archiveStatus.spokenSummary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Archive recovery status")
                    .accessibilityValue(archiveStatus.spokenSummary)
                    .accessibilityHint("When recovery last ran, how many episodes it recovered, and any last error.")
                Button("Recover Now") {
                    Task {
                        await store.recoverArchive(feed: feed, in: context)
                        statusRevision += 1
                    }
                }
                .accessibilityLabel("Recover Now")
                .accessibilityHint("Scans archived feed snapshots now and adds older episodes, marked read.")
                if archiveStatus.lastError != nil {
                    Button("Retry Archive Recovery") {
                        Task {
                            await store.recoverArchive(feed: feed, in: context)
                            statusRevision += 1
                        }
                    }
                    .accessibilityLabel("Retry Archive Recovery")
                    .accessibilityHint("Tries archive recovery again after the last error.")
                }
                Button("Download All") {
                    Task {
                        for episode in episodes where episode.localFileName == nil {
                            try? await DownloadService.download(article: episode)
                        }
                        Announcer.announce("Batch download finished.")
                    }
                }
                .accessibilityHint("Downloads every episode in this list.")
            }
            Section {
                ForEach(episodes) { episode in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(episode.title)
                            if let date = episode.date {
                                Text(date, style: .date).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if episode.localFileName != nil {
                            Image(systemName: "arrow.down.circle.fill").accessibilityHidden(true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(episode.title)
                    .accessibilityValue(episode.localFileName != nil ? "downloaded" : "not downloaded")
                    .accessibilityHint("Shows episode actions.")
                    .accessibilityAction {
                        Task { try? await DownloadService.download(article: episode) }
                    } label: { Label("Download", systemImage: "arrow.down.circle") }
                }
            } header: { Text("Episodes").accessibilityAddTraits(.isHeader) }
        }
        .searchable(text: $filter, prompt: "Filter episodes")
        .navigationTitle("Podcast Archive")
    }
}

/// Hosted provider account (desktop Online Accounts and Providers).
struct ProviderSettingsView: View {
    @Environment(\.modelContext) private var context
    @State private var kind: HostedProviderKind = .miniflux
    @State private var baseURL = ""
    @State private var username = ""
    @State private var token = ""
    /// Email/password sign-in for The Old Reader and BazQux (#13).
    /// Memory only: exchanged once for an auth token, never saved.
    @State private var password = ""
    /// Inoreader's own app credentials (#6), from the user's Inoreader
    /// app registration. The app key is a secret: Keychain only.
    @State private var inoreaderAppID = ""
    @State private var inoreaderAppKey = ""
    @State private var isSyncing = false
    @State private var isOAuthSigningIn = false
    @State private var oauthState: String?
    @State private var authSession: ASWebAuthenticationSession?
    @State private var oauthPresenter: InoreaderOAuthPresenter?
    @State private var statusMessage: String?
    /// Set while onAppear restores a saved account, so restoring its
    /// provider does not wipe the fields being restored with it.
    @State private var restoringSavedAccount = false

    var body: some View {
        Form {
            Section {
                Picker("Provider", selection: $kind) {
                    ForEach(HostedProviderKind.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityElement(children: .contain).accessibilityLabel("Provider")
                .onChange(of: kind) { _, new in
                    if restoringSavedAccount { restoringSavedAccount = false; return }
                    // Provider-specific fields never carry over (#13): the
                    // old code kept the token and only filled an empty URL,
                    // so one service's token could be saved against the
                    // previous service's host.
                    baseURL = new.defaultBaseURL; username = ""; token = ""; password = ""
                    inoreaderAppID = ""; inoreaderAppKey = ""
                }
                TextField("Server URL", text: $baseURL).keyboardType(.URL).autocapitalization(.none)
                    .accessibilityLabel("Server URL").accessibilityHint("Required for Miniflux. Prefilled for other providers.")
                TextField(kind.supportsCredentialLogin ? "Email" : "Username", text: $username)
                    .autocapitalization(.none)
                    .keyboardType(kind.supportsCredentialLogin ? .emailAddress : .default)
                    .textContentType(kind.supportsCredentialLogin ? .username : nil)
                    .accessibilityLabel(kind.supportsCredentialLogin ? "Email" : "Username")
                if kind.supportsCredentialLogin {
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .accessibilityLabel("Password")
                        .accessibilityHint("Used once to sign in to \(kind.title) and never saved. Leave blank to use the auth token below instead.")
                }
                SecureField("API token", text: $token).accessibilityLabel("API token")
                    .accessibilityHint(kind.supportsCredentialLogin
                        ? "Optional when signing in with an email and password above."
                        : kind.supportsOAuth
                            ? "Only needed to paste a Google Login token instead of signing in below."
                            : "Miniflux API token, or Google Reader auth token for other providers.")
                if kind.supportsOAuth {
                    TextField("Inoreader App ID", text: $inoreaderAppID)
                        .autocapitalization(.none)
                        .accessibilityLabel("Inoreader App ID")
                        .accessibilityHint("From your own Inoreader app registration.")
                    SecureField("Inoreader App Key", text: $inoreaderAppKey)
                        .accessibilityLabel("Inoreader App Key")
                        .accessibilityHint("From your own Inoreader app registration. Stored in the Keychain, never shown again.")
                    Text("Register this exact redirect in your Inoreader app: \(InoreaderOAuth.redirectURI)")
                        .font(.caption)
                        .accessibilityLabel("Register this exact redirect in your Inoreader app: \(InoreaderOAuth.redirectURI)")
                    Button(isOAuthSigningIn ? "Signing in to Inoreader, please wait" : "Sign in with Inoreader") {
                        signInWithInoreader()
                    }
                    .disabled(isOAuthSigningIn || isSyncing
                              || inoreaderAppID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || inoreaderAppKey.isEmpty)
                    .accessibilityHint("Opens Inoreader sign-in in a secure browser window, then returns here.")
                }
            } header: { Text("Account").accessibilityAddTraits(.isHeader) }

            Section {
                Button(isSyncing ? "Syncing, please wait" : "Save and Sync Now") {
                    let candidate = HostedConfig(
                        kind: kind, baseURL: HostedSync.normalizedBaseURL(baseURL),
                        username: username,
                        token: token.trimmingCharacters(in: .whitespacesAndNewlines),
                        inoreaderAppID: kind.supportsOAuth
                            ? inoreaderAppID.trimmingCharacters(in: .whitespacesAndNewlines) : "",
                        inoreaderAppKey: kind.supportsOAuth
                            ? inoreaderAppKey.trimmingCharacters(in: .whitespacesAndNewlines) : "")
                    guard HostedSync.requestBaseURL(for: candidate) != nil else {
                        statusMessage = "Server URL must be an https address without a user name or password in it. Nothing was saved."
                        Announcer.announce(statusMessage ?? "")
                        return
                    }
                    Task {
                        isSyncing = true
                        statusMessage = "Connecting."
                        do {
                            var candidate = candidate
                            if candidate.kind.supportsOAuth,
                               let saved = HostedConfig.load(), saved.kind == .inoreader,
                               saved.inoreaderAppID == candidate.inoreaderAppID,
                               candidate.token.isEmpty || candidate.token == saved.token {
                                // Save and Sync on the stored OAuth
                                // account: carry its refresh token
                                // (and expiry) over, whether the
                                // access token field was left blank
                                // or untouched, so saving never
                                // erases the refresh token or fails
                                // validation on an expired access
                                // token it could have refreshed.
                                candidate.inoreaderRefreshToken = saved.inoreaderRefreshToken
                                candidate.inoreaderTokenExpiresAt = saved.inoreaderTokenExpiresAt
                            }
                            let hosted = HostedSync()
                            if candidate.kind.supportsCredentialLogin, !password.isEmpty {
                                // One exchange, password never stored
                                // (#13); the token it returns goes
                                // through the same validate-then-save
                                // path as a pasted token.
                                statusMessage = "Signing in to \(candidate.kind.title)."
                                candidate.token = try await hosted.loginWithCredentials(
                                    kind: candidate.kind, email: candidate.username,
                                    password: password)
                            }
                            // Validate before saving (#13): a failed login
                            // must not overwrite a previously working
                            // account, so the candidate syncs first and is
                            // only committed once the provider accepts it.
                            let added = try await hosted.sync(config: candidate, in: context, pushChanges: false)
                            if candidate.save() {
                                token = candidate.token; password = ""
                                statusMessage = "Sync complete. \(added) new articles."
                            } else {
                                statusMessage = "Sync complete, but the token could not be stored in the Keychain, so the account was not saved."
                            }
                        } catch {
                            statusMessage = "Sign-in or sync failed: \(error.localizedDescription) The previously saved account, if any, was kept."
                            Announcer.announce(statusMessage ?? "Sign-in or sync failed.")
                        }
                        isSyncing = false
                    }
                }
                .disabled(isSyncing || isOAuthSigningIn || (token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !(kind.supportsCredentialLogin
                         && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         && !password.isEmpty)
                    && !(kind.supportsOAuth
                         && !inoreaderAppID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         && !inoreaderAppKey.isEmpty)))
                .accessibilityHint("Saves the account and pulls feeds and articles into this device.")
                if isSyncing {
                    ProgressView("Syncing feeds and articles")
                        .accessibilityLabel("Syncing feeds and articles")
                }
                if let statusMessage {
                    Text(statusMessage)
                        .accessibilityLabel(statusMessage)
                }
                Button("Remove Account", role: .destructive) {
                    HostedConfig.clear()
                    baseURL = kind.defaultBaseURL; username = ""; token = ""; password = ""
                    inoreaderAppID = ""; inoreaderAppKey = ""
                    Announcer.announce("Hosted account removed from this device.")
                }
            }
        }
        .navigationTitle("Online Account")
        .onAppear {
            if let config = HostedConfig.load() {
                restoringSavedAccount = config.kind != kind
                kind = config.kind; baseURL = config.baseURL; username = config.username; token = config.token
                inoreaderAppID = config.inoreaderAppID; inoreaderAppKey = config.inoreaderAppKey
            }
        }
    }

    /// Inoreader OAuth sign-in (#6): a web session to Inoreader's
    /// authorization page, back through blindrss://inoreader/oauth.
    /// The state value ties the answer to this attempt; the code is
    /// exchanged, validated by a sync, and only then saved, exactly
    /// like the credential and pasted-token paths above.
    private func signInWithInoreader() {
        let appID = inoreaderAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        let appKey = inoreaderAppKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appID.isEmpty, !appKey.isEmpty else {
            statusMessage = HostedLoginError.missingAppCredentials("Inoreader").localizedDescription
            Announcer.announce(statusMessage ?? "")
            return
        }
        let state = UUID().uuidString
        oauthState = state
        guard let url = InoreaderOAuth.authorizationURL(appID: appID, state: state) else {
            statusMessage = "Inoreader sign-in could not start. Nothing was saved."
            Announcer.announce(statusMessage ?? "")
            return
        }
        isOAuthSigningIn = true
        statusMessage = "Signing in to Inoreader."
        Announcer.announce("Signing in to Inoreader.")
        let presenter = InoreaderOAuthPresenter()
        oauthPresenter = presenter
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: InoreaderOAuth.callbackScheme) { callbackURL, error in
            Task { @MainActor in
                isOAuthSigningIn = false
                authSession = nil
                oauthPresenter = nil
                if let error {
                    if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                        statusMessage = HostedLoginError.cancelled("Inoreader").localizedDescription
                    } else {
                        statusMessage = "Inoreader sign-in failed. Nothing was saved."
                    }
                    Announcer.announce(statusMessage ?? "")
                    return
                }
                guard let callbackURL, let expectedState = oauthState else {
                    statusMessage = "Inoreader sign-in answer was not understood. Nothing was saved."
                    Announcer.announce(statusMessage ?? "")
                    return
                }
                switch InoreaderOAuth.parseRedirect(callbackURL, expectedState: expectedState) {
                case .failure(let loginError):
                    statusMessage = loginError.localizedDescription
                    Announcer.announce(statusMessage ?? "")
                case .success(let code):
                    await completeInoreaderSignIn(code: code, appID: appID, appKey: appKey)
                }
            }
        }
        session.prefersEphemeralWebBrowserSession = false
        session.presentationContextProvider = presenter
        authSession = session
        session.start()
    }

    private func completeInoreaderSignIn(code: String, appID: String, appKey: String) async {
        isSyncing = true
        statusMessage = "Connecting."
        do {
            let tokens = try await HostedSync().exchangeInoreaderCode(
                code: code, appID: appID, appKey: appKey)
            var candidate = HostedConfig(
                kind: .inoreader, baseURL: HostedProviderKind.inoreader.defaultBaseURL,
                username: "", token: tokens.accessToken,
                inoreaderAppID: appID, inoreaderAppKey: appKey,
                inoreaderRefreshToken: tokens.refreshToken ?? "",
                inoreaderTokenExpiresAt: tokens.expiresAt)
            if candidate.inoreaderRefreshToken.isEmpty,
               let saved = HostedConfig.load(), saved.kind == .inoreader,
               saved.inoreaderAppID == appID {
                candidate.inoreaderRefreshToken = saved.inoreaderRefreshToken
            }
            let added = try await HostedSync().sync(config: candidate, in: context, pushChanges: false)
            if candidate.save() {
                token = candidate.token
                statusMessage = "Signed in to Inoreader. Sync complete. \(added) new articles."
            } else {
                statusMessage = "Sync complete, but the tokens could not be stored in the Keychain, so the account was not saved."
            }
        } catch {
            statusMessage = "\(error.localizedDescription) The previously saved account, if any, was kept."
        }
        Announcer.announce(statusMessage ?? "")
        isSyncing = false
    }
}

/// Presentation anchor for the Inoreader web sign-in session: the
/// key window of the active scene.
private final class InoreaderOAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow })
        return keyWindow ?? scenes.first?.windows.first ?? UIWindow(frame: UIScreen.main.bounds)
    }
}

/// Feed properties (desktop Feed Properties): rename, recategorize,
/// per-feed notifications and refresh, the feed's own description, and
/// reset title. Per-feed Refresh lives here, one deliberate step in from
/// Home. The description and notifications are stored on the feed; the
/// rest were already here.
struct FeedEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Bindable var feed: Feed
    @Query private var allFeeds: [Feed]
    @State private var store = LibraryStore()
    @State private var title: String = ""
    @State private var category: String = ""
    @State private var isRefreshing = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Feed title", text: $title).accessibilityLabel("Feed title")
                    Button("Reset Title") {
                        // Desktop Feed Properties: restore the title the
                        // feed publishes and let refresh maintain it.
                        Task {
                            if let url = URL(string: feed.url),
                               let parsed = try? await LibraryStore().fetchFeed(at: url) {
                                title = parsed.title
                                if feed.isHosted {
                                    // The server owns this title (#8):
                                    // Save sends it, a local write here
                                    // would be undone by the next sync.
                                    Announcer.announce("Title reset to \(parsed.title). Save to send it to the server.")
                                } else {
                                    feed.titleIsCustom = false
                                    feed.title = parsed.title
                                    try? context.save()
                                    Announcer.announce("Title reset to \(parsed.title).")
                                }
                            }
                        }
                    }
                    .accessibilityHint("Restores the title published by the feed.")
                    TextField("Category", text: $category)
                        .accessibilityLabel("Category")
                        .accessibilityHint("A folder name, or a nested path like Tech slash News, written Tech, space, slash, space, News.")
                    // Every existing folder by full path, ancestors
                    // included, so either of two folders named News can
                    // be picked unambiguously by ear.
                    let folderPaths = CategoryPath.allPaths(allFeeds.map(\.category))
                    if !folderPaths.isEmpty {
                        Menu {
                            ForEach(folderPaths, id: \.self) { path in
                                Button(path) { category = path }
                                    .accessibilityLabel("Move to folder \(CategoryPath.spoken(path))")
                            }
                        } label: {
                            Label("Move to Folder", systemImage: "folder")
                        }
                        .accessibilityHint("Lists every folder by its full path. Choosing one fills in the category; Save moves the feed.")
                    }
                    Toggle("Notifications for This Feed", isOn: $feed.notificationsEnabled)
                        .accessibilityLabel("Notifications for This Feed")
                        .accessibilityHint("When off, new articles from this feed never raise a notification.")
                }
                Section {
                    Button {
                        Task {
                            isRefreshing = true
                            await store.refresh(feed: feed, in: context)
                            isRefreshing = false
                        }
                    } label: {
                        Label(isRefreshing ? "Refreshing Feed" : "Refresh Feed", systemImage: "arrow.clockwise")
                    }
                    .disabled(isRefreshing)
                    .accessibilityLabel(isRefreshing ? "Refreshing \(feed.title)" : "Refresh \(feed.title)")
                    .accessibilityHint("Fetches new articles from this feed.")
                    if YouTubeBackfill.channelID(fromFeedURL: feed.url) != nil {
                        Button {
                            Task { _ = await YouTubeBackfill.backfill(feed: feed, in: context) }
                        } label: {
                            Label("Backfill Older Videos", systemImage: "clock.arrow.circlepath")
                        }
                        .disabled(isRefreshing)
                        .accessibilityLabel("Backfill older videos for \(feed.title)")
                        .accessibilityHint("Fetches older uploads beyond the recent feed window and adds them as read, without duplicates. Run it again to continue or retry after a failure.")
                    }
                } header: { Text("Feed Actions").accessibilityAddTraits(.isHeader) }
                if let description = feed.feedDescription, !description.isEmpty {
                    Section {
                        Text(description)
                            .accessibilityLabel("Feed description: \(description)")
                    } header: { Text("Description").accessibilityAddTraits(.isHeader) }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .accessibilityLabel("Error: \(errorMessage)")
                    }
                }
                Section {
                    Text(feed.url).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .accessibilityLabel("Feed URL \(feed.url)")
                }
            }
            .navigationTitle("Feed Properties")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving" : "Save") {
                        Task {
                            isSaving = true
                            errorMessage = nil
                            do {
                                // Hosted feeds save on the server first
                                // (#8); on failure this screen stays
                                // open with the library unchanged.
                                try await store.updateFeed(feed, title: title,
                                                           category: category, in: context)
                                Announcer.announce("Saved \(feed.title).")
                                dismiss()
                            } catch {
                                errorMessage = error.localizedDescription
                                Announcer.announce("Could not save. \(error.localizedDescription)")
                            }
                            isSaving = false
                        }
                    }
                    .disabled(isSaving)
                }
            }
            .onAppear { title = feed.title; category = feed.category }
        }
    }
}

/// Downloads list (desktop Downloading Media). Downloads play in the mini
/// player, which has the equalizer and silence skipping for every episode.
struct DownloadsView: View {
    @Environment(AudioPlayer.self) private var player
    // Only rows with a download: this used to load every article and
    // check the disk for each one, twice per render.
    @Query(filter: #Predicate<Article> { $0.localFileName != nil },
           sort: \Article.date, order: .reverse) private var all: [Article]

    var body: some View {
        let downloaded = all.filter { DownloadService.localURL(for: $0) != nil }
        Group {
            if downloaded.isEmpty {
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                       description: Text("Download an episode from an article to listen offline."))
            } else {
                List(downloaded) { article in
                    Button(article.title) { player.play(article: article) }
                        .frame(minHeight: 44)
                        .accessibilityHint("Plays this download in the player.")
                }
            }
        }
        .navigationTitle("Downloads")
    }
}

/// AirPlay route picker (desktop casting covers AirPlay natively).
struct AirPlayRouteView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.activeTintColor = .systemBlue
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
