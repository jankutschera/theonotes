// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import SwiftUI
import TheoNotesCore

/// Settings ▸ Folder Sync.
struct FolderSyncSettingsView: View {
    let controller: FolderSyncController

    /// A folder that already holds Markdown files, waiting for the person to confirm the import.
    @State private var proposed: (folder: URL, files: Int, notes: Int)?
    @State private var choosing = false

    var body: some View {
        Form {
            Section {
                Toggle("Sync with a folder", isOn: Binding(get: { controller.config.enabled }, set: setEnabled))
                    .disabled(choosing)
                LabeledContent("Folder") {
                    HStack(spacing: 8) {
                        Text(controller.config.folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "None")
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(controller.config.folder == nil ? .secondary : .primary)
                            .help(controller.config.folder ?? "")
                        Button("Choose…", action: choose).disabled(choosing)
                    }
                }
            } footer: {
                Text("Your notes become Markdown files that Obsidian or any editor can open, and edits made there come back. Nothing is deleted, and when both sides change both versions are kept. Turn it on for a folder on one Mac only.")
                    .foregroundStyle(.secondary)
            }
            if controller.config.enabled {
                Section("Status") {
                    HStack(spacing: 8) {
                        Text(statusLine).foregroundStyle(.secondary)
                        Spacer()
                        if controller.isRunning { ProgressView().controlSize(.small).accessibilityLabel("Syncing") }
                        Button("Sync Now") { Task { await controller.run() } }.disabled(controller.isRunning)
                    }
                    if let confirmation = controller.confirmation {
                        Label(confirmation, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        Button("Sync Anyway") { Task { await controller.run(allowingLargeChanges: true) } }
                            .disabled(controller.isRunning)
                    }
                    if let error = controller.errorMessage {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                    let warnings = controller.lastReport?.warnings ?? []
                    ForEach(Array(warnings.prefix(5).enumerated()), id: \.offset) { _, warning in
                        Text(warning).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if warnings.count > 5 {
                        Text("\(warnings.count - 5) more: theonotes sync-folder status --fields warnings")
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .alert(
            "Import \(Self.count(proposed?.files ?? 0, "Markdown file"))?",
            isPresented: Binding(get: { proposed != nil }, set: { if !$0 { proposed = nil } }),
            presenting: proposed
        ) { choice in
            Button("Import and Sync") { turnOn(choice.folder) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Each file in this folder becomes a note, and a theo-id line is added at the top of each file so it stays linked to its note. \(Self.count(proposed?.notes ?? 0, "note")) from Theo Notes will be written into the folder as files.")
        }
    }

    private var statusLine: String {
        if controller.isRunning { return "Syncing…" }
        guard let date = controller.lastRun else { return "Not synced yet" }
        let when = date.formatted(.relative(presentation: .named))
        guard let report = controller.lastReport, report.changes > 0 else { return "Up to date, synced \(when)" }
        var parts: [String] = []
        if report.filesCreated + report.filesUpdated > 0 { parts.append(Self.count(report.filesCreated + report.filesUpdated, "file") + " written") }
        if report.notesCreated + report.notesUpdated > 0 { parts.append(Self.count(report.notesCreated + report.notesUpdated, "note") + " updated") }
        if report.conflicts > 0 { parts.append("both versions kept for " + Self.count(report.conflicts, "note")) }
        if report.notesTrashed + report.filesTrashed > 0 { parts.append(Self.count(report.notesTrashed + report.filesTrashed, "item") + " moved to a trash") }
        return "Synced \(when): " + parts.joined(separator: ", ")
    }

    static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    private func setEnabled(_ on: Bool) {
        if !on {
            try? controller.disable()
        } else if let folder = controller.folderURL {
            consider(folder)
        } else {
            choose()
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose a folder for your notes as Markdown files, such as an Obsidian vault."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        consider(folder)
    }

    /// An empty folder is used at once; one with Markdown files asks first.
    private func consider(_ folder: URL) {
        choosing = true
        Task {
            defer { choosing = false }
            switch await controller.preview(folder: folder) {
            case let .success(report) where report.notesCreated > 0:
                proposed = (folder, report.notesCreated, report.filesCreated)
            case .success:
                turnOn(folder)
            case let .failure(error):
                NSAlert(error: error).runModal()
            }
        }
    }

    private func turnOn(_ folder: URL) {
        do {
            try controller.enable(folder: folder)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
