// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Back up or restore the whole local library (#18). Export goes
/// through the Files app; restore reads the chosen file, validates
/// it completely, shows what is in it, and only replaces the library
/// after an explicit destructive confirmation. Every step speaks.
struct BackupView: View {
    @Environment(\.modelContext) private var context
    @State private var showingExporter = false
    @State private var showingImporter = false
    @State private var exportDocument: BackupDocument?
    @State private var pendingBackup: LibraryBackup?
    @State private var statusMessage: String?

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }

    var body: some View {
        Form {
            Section {
                Button {
                    exportBackup()
                } label: {
                    Label("Export Library Backup", systemImage: "square.and.arrow.up")
                }
                .accessibilityLabel("Export library backup")
                .accessibilityHint("Saves feeds, articles with read and favorite state, deleted articles, categories, chapters, playback positions, smart folders, filter rules, saved searches, and settings as one backup file you choose where to save.")
                Button {
                    showingImporter = true
                } label: {
                    Label("Restore Library Backup", systemImage: "square.and.arrow.down")
                }
                .accessibilityLabel("Restore library backup")
                .accessibilityHint("Chooses a backup file, checks it, then asks before replacing the current library.")
            } header: {
                Text("Library Backup").accessibilityAddTraits(.isHeader)
            } footer: {
                Text("A backup never includes passwords, account tokens, YouTube sign-in details, site cookies, or downloaded episode files. Hosted feeds come back as they were, but you will need to sign in to that account again here for them to refresh. Restoring replaces everything in the current library, including downloaded files' records, with what is in the backup file.")
                    .accessibilityLabel("A backup never includes passwords, account tokens, YouTube sign-in details, site cookies, or downloaded episode files. Hosted feeds come back as they were, but you will need to sign in to that account again here for them to refresh. Restoring replaces everything in the current library with what is in the backup file.")
            }

            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .accessibilityLabel(statusMessage)
                } header: {
                    Text("Status").accessibilityAddTraits(.isHeader)
                }
            }
        }
        .navigationTitle("Back Up or Restore Library")
        .fileExporter(isPresented: $showingExporter, document: exportDocument ?? BackupDocument(data: Data()),
                      contentType: .json, defaultFilename: defaultBackupFilename) { result in
            switch result {
            case .success:
                announce("Library backup saved.")
            case .failure(let error):
                announce("The backup could not be saved. \(error.localizedDescription)")
            }
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json, .data]) { result in
            importBackup(result)
        }
        .confirmationDialog("Replace the current library?",
                            isPresented: confirmationBinding,
                            presenting: pendingBackup) { backup in
            Button("Replace Library with This Backup", role: .destructive) {
                restore(backup)
            }
            .accessibilityLabel("Replace library with this backup")
            .accessibilityHint("Deletes the current feeds, articles, and settings, then restores what is in the backup file. This cannot be undone.")
            Button("Cancel", role: .cancel) {
                pendingBackup = nil
                announce("Restore cancelled. Nothing was changed.")
            }
            .accessibilityLabel("Cancel restore")
        } message: { backup in
            Text("Backup from \(backup.createdAt.formatted(date: .abbreviated, time: .shortened)), made by BlindRSS \(backup.appVersion). It contains \(backup.summaryText) \(retentionWarning(backup))")
        }
    }

    /// The dialog's presentation follows whether a validated backup
    /// is waiting for confirmation; dismissing it any other way also
    /// drops the pending backup so a stale confirmation cannot fire.
    private var confirmationBinding: Binding<Bool> {
        Binding(get: { pendingBackup != nil },
                set: { if !$0 { pendingBackup = nil } })
    }

    private var defaultBackupFilename: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return "blindrss-backup-\(formatter.string(from: Date()))"
    }

    /// Restoring an old library with retention on would purge its
    /// older non-favorite articles at the next refresh, so the
    /// confirmation says so when the backup turns retention on.
    private func retentionWarning(_ backup: LibraryBackup) -> String {
        for setting in backup.settings where setting.key == "retentionDays" {
            if case .int(let days) = setting.value, days > 0 {
                return "This backup turns on removing old articles after \(days) days, so restored articles older than that, except favorites, will be removed at the next refresh."
            }
        }
        return ""
    }

    private func exportBackup() {
        announce("Preparing library backup.")
        do {
            let data = try LibraryBackupService.makeData(in: context, appVersion: appVersion)
            exportDocument = BackupDocument(data: data)
            showingExporter = true
        } catch {
            announce("The backup could not be prepared. \(error.localizedDescription)")
        }
    }

    private func importBackup(_ result: Result<URL, Error>) {
        guard let url = try? result.get(),
              url.startAccessingSecurityScopedResource() else {
            announce("No backup file was chosen. Nothing was changed.")
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        announce("Checking backup file.")
        guard let data = try? Data(contentsOf: url) else {
            announce("The backup file could not be read. Nothing was changed.")
            return
        }
        do {
            // Decode and validate fully before anything is replaced:
            // a corrupt or wrong-version file leaves the library
            // exactly as it is.
            let backup = try LibraryBackupService.decode(data)
            pendingBackup = backup
            announce("Backup checked. \(backup.summaryText) It was made \(backup.createdAt.formatted(date: .abbreviated, time: .shortened)).")
        } catch {
            announce(error.localizedDescription)
        }
    }

    private func restore(_ backup: LibraryBackup) {
        pendingBackup = nil
        announce("Restoring library backup.")
        do {
            try LibraryBackupService.restore(backup, in: context)
            announce("Library restored. \(backup.summaryText)")
        } catch {
            announce("The library was not restored. \(error.localizedDescription)")
        }
    }

    private func announce(_ message: String) {
        statusMessage = message
        Announcer.announce(message)
    }
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
