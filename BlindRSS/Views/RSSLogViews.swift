// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftUI
import UniformTypeIdentifiers

/// Settings, Diagnostics, RSS Log: what importing, refreshing, and
/// full-text recovery did, newest first, grouped under day headings
/// so the VoiceOver rotor can jump a day at a time. Every row is one
/// element labelled with its time, category, outcome, feed, reason,
/// and address, because the person reading this is usually the
/// person a feed just failed for. Filter, share or export the whole
/// text for a bug report, or clear it behind a confirmation.
struct RSSLogView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all, failures, feedImport, refresh, fullText
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return "Everything"
            case .failures: return "Failures only"
            case .feedImport: return "Import"
            case .refresh: return "Refresh"
            case .fullText: return "Full text"
            }
        }
        func keeps(_ entry: RSSLogEntry) -> Bool {
            switch self {
            case .all: return true
            case .failures: return entry.failed
            case .feedImport: return entry.category == .feedImport
            case .refresh: return entry.category == .refresh
            case .fullText: return entry.category == .fullText
            }
        }
    }

    @State private var entries: [RSSLogEntry] = []
    @State private var filter: Filter = .all
    @State private var confirmingClear = false
    @State private var showingExporter = false

    private var shown: [RSSLogEntry] { entries.filter(filter.keeps) }

    /// Day groups in log order (newest first), each a rotor heading.
    private var days: [(day: Date, entries: [RSSLogEntry])] {
        let calendar = Calendar.current
        var groups: [(day: Date, entries: [RSSLogEntry])] = []
        for entry in shown {
            let day = calendar.startOfDay(for: entry.date)
            if groups.last?.day == day {
                groups[groups.count - 1].entries.append(entry)
            } else {
                groups.append((day, [entry]))
            }
        }
        return groups
    }

    var body: some View {
        List {
            Section {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .accessibilityHint("Narrows the log to failures, or to import, refresh, or full-text entries.")
                ShareLink(item: RSSLogStore.shared.exportText(shown)) {
                    Label("Share Log", systemImage: "square.and.arrow.up")
                }
                .disabled(shown.isEmpty)
                .accessibilityHint("Shares the entries now shown as plain text, for a bug report. Passwords and tokens were removed before anything was logged.")
                Button {
                    showingExporter = true
                } label: {
                    Label("Export Log as Text", systemImage: "doc.text")
                }
                .disabled(shown.isEmpty)
                .accessibilityHint("Saves the entries now shown as a text file.")
                Button(role: .destructive) {
                    confirmingClear = true
                } label: {
                    Label("Clear Log", systemImage: "trash")
                }
                .disabled(entries.isEmpty)
                .accessibilityHint("Deletes every log entry, after asking first.")
            } header: {
                Text("Filter and Actions")
                    .accessibilityAddTraits(.isHeader)
            } footer: {
                Text("The log keeps the newest 500 entries and 30 days. A feed failing on every refresh is one counted line per day, not hundreds. Passwords, tokens, signed parameters, and cookies are removed before anything is logged, and nothing leaves this device unless you share it.")
            }

            if shown.isEmpty {
                Section {
                    Text(entries.isEmpty
                         ? "Nothing logged yet. Import results, refresh failures, and full-text failures will appear here."
                         : "No entries match this filter.")
                }
            }

            ForEach(days, id: \.day) { group in
                Section {
                    ForEach(group.entries) { entry in
                        row(entry)
                    }
                } header: {
                    Text(group.day.formatted(date: .complete, time: .omitted))
                        .accessibilityAddTraits(.isHeader)
                }
            }
        }
        .navigationTitle("RSS Log")
        .onAppear { entries = RSSLogStore.shared.entries() }
        .refreshable { entries = RSSLogStore.shared.entries() }
        .confirmationDialog("Clear the RSS log?", isPresented: $confirmingClear,
                            titleVisibility: .visible) {
            Button("Clear Log", role: .destructive) {
                RSSLogStore.shared.clear()
                entries = []
                Announcer.announce("RSS log cleared.")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every import, refresh, and full-text entry is deleted. Your feeds and articles are not touched.")
        }
        .fileExporter(isPresented: $showingExporter,
                      document: RSSLogTextDocument(text: RSSLogStore.shared.exportText(shown)),
                      contentType: .plainText, defaultFilename: "blindrss-rss-log") { result in
            if case .success = result { Announcer.announce("RSS log exported.") }
        }
    }

    private func row(_ entry: RSSLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(entry.feedTitle.isEmpty ? entry.category.title : entry.feedTitle)
                .font(.headline)
            Text(entry.message)
            Text(detail(entry))
                .font(.caption)
                .foregroundStyle(.secondary)
            if !entry.url.isEmpty {
                Text(entry.url)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.spokenSummary)
    }

    private func detail(_ entry: RSSLogEntry) -> String {
        var parts = [entry.date.formatted(date: .omitted, time: .shortened),
                     entry.category.title,
                     entry.failed ? "Failed" : "Succeeded"]
        if entry.repeats > 1 { parts.append("Repeated \(entry.repeats) times") }
        return parts.joined(separator: " · ")
    }
}

struct RSSLogTextDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String

    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
