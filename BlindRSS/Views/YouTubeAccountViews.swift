// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftUI

/// YouTube sign-in (0.1.14): the TV device-code flow. The app shows a
/// short code; the user enters it on the activation page (on any
/// device, including this one through the link) and the app polls
/// until YouTube confirms. No password is ever typed into the app.
struct YouTubeSignInView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var account = YouTubeAccount.shared
    @State private var userCode: YouTubeTVAuth.UserCode?
    @State private var status = "Contacting YouTube for a sign-in code."
    @State private var isWorking = true
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Open the YouTube activation page, sign in with your YouTube account if asked, and enter this code:")
                        .accessibilityLabel("Open the YouTube activation page, sign in with your YouTube account if asked, and enter this code.")
                    if let userCode {
                        Text(userCode.userCode)
                            .font(.title.bold())
                            .accessibilityLabel("Sign-in code: \(userCode.userCode)")
                        Link("Open Activation Page", destination: URL(string: userCode.verificationURL)!)
                            .accessibilityHint("Opens the page where the code is entered.")
                    }
                    Text(status)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(status)
                    if isWorking { ProgressView("Waiting").accessibilityLabel("Waiting for sign-in") }
                } header: {
                    Text("Sign In to YouTube").accessibilityAddTraits(.isHeader)
                }
            }
            .navigationTitle("YouTube Sign-In")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        pollTask?.cancel()
                        dismiss()
                    }
                }
            }
            .task { await begin() }
            .onDisappear { pollTask?.cancel() }
        }
    }

    private func begin() async {
        guard userCode == nil else { return }
        let code = await YouTubeTVAuth.requestUserCode()
        guard let code else {
            status = "YouTube did not answer. Check the connection and try again."
            isWorking = false
            return
        }
        userCode = code
        status = "Waiting for you to enter the code. It expires in \(code.expiresIn / 60) minutes."
        Announcer.announce("Your YouTube sign-in code is \(code.userCode). Enter it on the activation page.")
        pollTask = Task { await poll(deviceCode: code.deviceCode, interval: code.interval, expiresIn: code.expiresIn) }
    }

    /// Polls the token endpoint at the server's interval until the
    /// user confirms, the code expires, or the view goes away.
    private func poll(deviceCode: String, interval: Int, expiresIn: Int) async {
        var waited = 0
        while !Task.isCancelled, waited < expiresIn {
            try? await Task.sleep(for: .seconds(interval))
            waited += interval
            switch await YouTubeTVAuth.exchangeDeviceCode(deviceCode) {
            case .pending:
                continue
            case .success(_, let refreshToken, _):
                guard let refreshToken else {
                    status = "Sign-in finished without a refresh token. Please try again."
                    isWorking = false
                    return
                }
                account.completeSignIn(refreshToken: refreshToken)
                Announcer.announce("Signed in to YouTube. Subscriptions and Recommendations are in Search Feeds and Podcasts.")
                dismiss()
                return
            case .failed(let error):
                status = error == "expired_token" || error == "access_denied"
                    ? "That code was not confirmed in time, or was declined. Close this and try again for a new code."
                    : "Sign-in failed (\(error)). Close this and try again."
                isWorking = false
                return
            }
        }
        if !Task.isCancelled {
            status = "That code expired. Close this and try again for a new code."
            isWorking = false
        }
    }
}

/// A signed-in YouTube feed — Subscriptions or Recommendations —
/// as a video list; each video opens with its player, stream
/// playback, and transcript.
struct YouTubeFeedView: View {
    enum Kind {
        case subscriptions, recommendations
        var title: String { self == .subscriptions ? "YouTube Subscriptions" : "YouTube Recommendations" }
    }

    @State private var account = YouTubeAccount.shared
    @State private var videos: [YouTubeService.VideoResult] = []
    @State private var loadError: String?
    @State private var isLoading = true
    let kind: Kind

    var body: some View {
        List {
            ForEach(videos) { video in
                NavigationLink { VideoResultView(video: video) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(video.title)
                        Text([video.channel, video.durationText, video.publishedText]
                            .filter { !$0.isEmpty }.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel(video.title)
                .accessibilityValue([video.channel, video.durationText].filter { !$0.isEmpty }.joined(separator: ", "))
                .accessibilityHint("Opens this video with its player and transcript.")
            }
            if !isLoading, let loadError {
                // A failed browse is not an empty feed (#4 audit):
                // say which happened instead of one vague message.
                Text(loadError)
                    .accessibilityLabel(loadError)
            }
            if !isLoading, loadError == nil, videos.isEmpty {
                Text("No videos were returned. Pull to refresh, or check that you are signed in.")
                    .accessibilityLabel("No videos were returned.")
            }
        }
        .overlay { if isLoading { ProgressView("Loading").accessibilityLabel("Loading") } }
        .navigationTitle(kind.title)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        isLoading = true
        let result = kind == .subscriptions ? await account.subscriptionsResult() : await account.recommendationsResult()
        switch result {
        case .success(let loaded):
            videos = loaded
            loadError = nil
            Announcer.announce("\(videos.count) videos in \(kind.title).")
        case .failure(let error):
            loadError = "\(error.message) Pull to refresh to try again."
            Announcer.announce(loadError ?? error.message)
        }
        isLoading = false
    }
}

/// Opt-in YouTube subscription sync settings (#4): the toggle, the
/// category new channel feeds land in, a manual Sync Now, and the
/// last-sync status — every control labeled for VoiceOver, and
/// turning sync on syncs once right away.
struct YouTubeSyncSettingsView: View {
    @Environment(\.modelContext) private var context
    @State private var account = YouTubeAccount.shared
    @AppStorage(YouTubeSyncSettings.enabledKey) private var syncEnabled = false
    @AppStorage(YouTubeSyncSettings.categoryKey) private var syncCategory = YouTubeSyncSettings.defaultCategory
    @State private var isSyncing = false

    var body: some View {
        Form {
            Section {
                Toggle("Sync YouTube subscriptions to my library", isOn: $syncEnabled)
                    .accessibilityLabel("Sync YouTube subscriptions to my library")
                    .accessibilityHint("When on, channels you subscribe to on YouTube are added as feeds in the category below, and recommendations appear as a feed in your normal article list. Syncing runs every 15 minutes and whenever you choose Sync Now.")
                    .onChange(of: syncEnabled) { _, enabled in
                        if enabled {
                            Announcer.announce("YouTube subscription sync on.")
                            Task { await syncNow() }
                        } else {
                            Announcer.announce("YouTube subscription sync off. Your existing feeds are unchanged.")
                        }
                    }
                TextField("Sync category", text: $syncCategory)
                    .accessibilityLabel("Sync category")
                    .accessibilityHint("Folder new channel feeds are filed under. Use a nested path like Video, space, slash, space, YouTube for a subfolder.")
                    .onChange(of: syncCategory) { _, newValue in
                        YouTubeSyncSettings.category = newValue
                    }
                Button(isSyncing ? "Syncing" : "Sync Now") {
                    Task { await syncNow() }
                }
                .disabled(isSyncing || !account.isSignedIn)
                .accessibilityLabel(isSyncing ? "Syncing YouTube subscriptions" : "Sync Now")
                .accessibilityHint("Adds new subscribed channels to the sync category and updates YouTube Recommendations now. A failure changes nothing in your library.")
                if isSyncing { ProgressView("Syncing").accessibilityLabel("Syncing YouTube subscriptions") }
            } header: {
                Text("Subscription Sync").accessibilityAddTraits(.isHeader)
            }
            Section {
                Text(lastSyncText)
                    .accessibilityLabel(lastSyncText)
            } header: {
                Text("Last Sync").accessibilityAddTraits(.isHeader)
            }
            Section {
                Text("Channel feeds created by sync are normal feeds. Signing out removes the YouTube Recommendations feed and these sync settings, and keeps those channel feeds.")
                    .accessibilityLabel("Channel feeds created by sync are normal feeds. Signing out removes the YouTube Recommendations feed and these sync settings, and keeps those channel feeds.")
            } header: {
                Text("Signing Out").accessibilityAddTraits(.isHeader)
            }
        }
        .navigationTitle("YouTube Subscription Sync")
        .onAppear {
            syncCategory = YouTubeSyncSettings.category
        }
    }

    private var lastSyncText: String {
        let status = YouTubeSyncSettings.lastStatus
        if let last = YouTubeSyncSettings.lastSyncAt {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .full
            return "Last synced \(formatter.localizedString(for: last, relativeTo: Date())). \(status)"
        }
        return status.isEmpty ? "Not synced yet." : status
    }

    private func syncNow() async {
        guard !isSyncing else { return }
        isSyncing = true
        _ = await YouTubeLibrarySync.syncNow(in: context)
        isSyncing = false
    }
}
