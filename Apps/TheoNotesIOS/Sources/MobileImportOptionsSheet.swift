// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore
import UniformTypeIdentifiers

/// What Import Notes or one Import From entry reads. Obsidian, Drafts and Day One each have their own importer.
enum MobileImportSource: Equatable {
    case notes, obsidian, drafts, dayOne

    /// What the file picker offers; `.notes` takes any file as before.
    var allowedTypes: [UTType] {
        switch self {
        case .notes: [.item]
        case .obsidian: [.zip, .folder]
        case .drafts: ["draftsExport", "json"].compactMap { UTType(filenameExtension: $0) }
        // No lone .json: the picker would grant that file only, not the photos folders beside it.
        case .dayOne: [.zip, .folder]
        }
    }

    var title: String {
        switch self {
        case .notes: "Import Notes"
        case .obsidian: "Import From Obsidian"
        case .drafts: "Import From Drafts"
        case .dayOne: "Import From Day One"
        }
    }

    /// Shown under the files, the same words as the Mac panel.
    var message: String? {
        switch self {
        case .notes: nil
        case .obsidian: "Folders become tags and links between notes keep working."
        case .drafts: "A .draftsExport backup, or the JSON file you exported from Drafts."
        case .dayOne: "Choose the zip from Day One's JSON export, or the folder you unpacked it into. Photos and other files come along."
        }
    }

    /// Obsidian notes are titled by their file name, so the first-line switch would do nothing.
    var offersFirstLineTitle: Bool { self != .obsidian }
}

/// Files chosen for Import Notes, waiting for the options step (A14).
struct MobilePendingImport: Identifiable {
    let id = UUID()
    let urls: [URL]
    var source = MobileImportSource.notes
}

/// The step between the file picker and the import: the same two text options as the Mac import sheet.
struct MobileImportOptionsSheet: View {
    let urls: [URL]
    var source = MobileImportSource.notes
    let onImport: (FileImportOptions) -> Void
    let onCancel: () -> Void
    @State private var options = FileImportOptions()

    var body: some View {
        NavigationStack {
            Form {
                // The files as a plain row; Title Case switches on one line, the examples in the footer.
                Section {
                    LabeledContent(urls.count == 1 ? "File" : "Files") {
                        Text(itemsText).lineLimit(3).truncationMode(.middle)
                    }
                }
                Section {
                    if source.offersFirstLineTitle { Toggle("Use First Line as Title", isOn: $options.titleFromFirstLine) }
                    Toggle("Keep Number Tags as Text", isOn: $options.keepHashNumbersAsText)
                } footer: {
                    Text(verbatim: "Words like #3rd or #2026-11 stay plain text, not tags."
                        + (source.message.map { " " + $0 } ?? ""))
                }
            }
            .navigationTitle(source.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) { Button { onImport(options) } label: { MobileProminentLabel("Import") }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction) }
            }
        }
        // iPad: only as tall as three rows need, half of a large screen is mostly empty. Large text scrolls or drags up.
        .presentationDetents([UIDevice.current.userInterfaceIdiom == .pad ? .height(420) : .medium, .large])
        .accessibilityIdentifier("import-options-sheet")
    }

    private var itemsText: String {
        let names = urls.prefix(3).map(\.lastPathComponent)
        return names.joined(separator: ", ") + (urls.count > 3 ? " and \(urls.count - 3) more" : "")
    }
}
