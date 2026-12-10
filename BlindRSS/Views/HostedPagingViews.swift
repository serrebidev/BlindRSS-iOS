// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftData
import SwiftUI

/// "Load older articles" row at the end of a hosted article list
/// (#7): one bounded provider page per tap, appended behind the
/// articles already shown. The row has a stable identity and the
/// article rows above it never change, so VoiceOver focus stays
/// where the user left it while older articles append. A failed
/// page is spoken and the list is left exactly as it was; the
/// provider's end of stream becomes the "No more articles" row.
struct HostedLoadOlderRow: View {
    @Environment(\.modelContext) private var context
    let feed: Feed?
    /// LibrarySelection raw value for a whole-account view page;
    /// ignored when a feed is selected.
    let viewName: String

    @State private var config: HostedConfig?
    @State private var isLoading = false
    @State private var hasMore = true
    @State private var message: String?
    /// Stable VoiceOver focus identity for this row (audit 3298
    /// finding 5): the same key follows the button through its
    /// loading state and onto the "No more articles" text when the
    /// stream ends, so focus is handed to the replacement element
    /// instead of being lost with the disabled button.
    @AccessibilityFocusState private var rowFocused: String?

    private static let rowFocusKey = "hosted-load-older-row"

    private var applicable: Bool {
        guard viewName != "errors", let config else { return false }
        guard let feed else { return true }
        return feed.id.hasPrefix(HostedSync.accountPrefix(for: config))
    }

    private var scopeKey: String? {
        guard let config else { return nil }
        if let feed { return HostedPagingStore.feedKey(kind: config.kind, feedID: feed.id) }
        return HostedPagingStore.viewKey(kind: config.kind, view: viewName)
    }

    var body: some View {
        Group {
            if applicable {
                VStack(alignment: .leading, spacing: 6) {
                    if hasMore {
                        Button(isLoading ? "Loading older articles" : "Load older articles") {
                            loadOlder()
                        }
                        .disabled(isLoading)
                        .id(Self.rowFocusKey)
                        .accessibilityFocused($rowFocused, equals: Self.rowFocusKey)
                        .accessibilityLabel(isLoading ? "Loading older articles" : "Load older articles")
                        .accessibilityHint("Fetches the next page of older articles from \(config?.kind.title ?? "your hosted account").")
                    } else {
                        Text("No more articles")
                            .id(Self.rowFocusKey)
                            .accessibilityFocused($rowFocused, equals: Self.rowFocusKey)
                            .accessibilityLabel("No more articles")
                    }
                    if isLoading {
                        ProgressView("Loading older articles")
                            .accessibilityLabel("Loading older articles")
                    }
                    if let message {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(message)
                    }
                }
            }
        }
        .onAppear {
            config = HostedConfig.load()
            if let scopeKey {
                hasMore = !HostedPagingStore.state(forKey: scopeKey).exhausted
            }
        }
        // When a load finishes, put focus back on this row: the
        // button again, or the "No more articles" text that
        // replaced it (same focus key, so VoiceOver resumes here
        // instead of at the top of the list).
        .onChange(of: isLoading) { _, loading in
            if !loading { rowFocused = Self.rowFocusKey }
        }
    }

    private func loadOlder() {
        guard let config, !isLoading else { return }
        isLoading = true
        message = nil
        Announcer.announce("Loading older articles.")
        Task {
            do {
                let result = try await HostedSync().loadOlder(
                    config: config, feed: feed, view: viewName, in: context)
                hasMore = result.hasMore
                if result.fetched == 0 && !result.hasMore {
                    message = "No more articles."
                } else if result.hasMore {
                    message = result.added == 1
                        ? "Loaded 1 older article."
                        : "Loaded \(result.added) older articles."
                } else {
                    message = result.added == 1
                        ? "Loaded 1 older article. No more articles."
                        : "Loaded \(result.added) older articles. No more articles."
                }
            } catch {
                message = "Could not load older articles. \(error.localizedDescription) Your articles were kept."
            }
            Announcer.announce(message ?? "")
            isLoading = false
        }
    }
}
