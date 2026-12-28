// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore
import UniformTypeIdentifiers

/// What Import Notes or one Import From entry reads, in the order of the menu. Bear, Evernote and Notion go
/// through the general file importer; Apple Notes exports, Obsidian, Drafts and Day One have their own.
/// Reading the Notes app or Bear's library directly is not possible on iOS, so those two take files.
enum MobileImportSource: Equatable {
    case notes, bear, appleNotesExport, evernote, notion, obsidian, drafts, dayOne

    /// What the file picker offers; `.notes` takes any file as before.
    var allowedTypes: [UTType] {
        switch self {
        case .notes: [.item]
        // Bear's and Evernote's extensions are not declared by this app, so a typed filter could grey out the right file
        // (a dynamic type, or another app's type when that app is installed). Any file is offered; the hint names the right one, and a file type the importer does not read is reported.
        case .bear, .evernote: [.item]
        // No lone .md: the picker would grant that file only, not the Attachments folder beside it.
        case .appleNotesExport: [.zip, .folder]
        case .notion: [.zip, .folder]
        case .obsidian: [.zip, .folder]
        case .drafts: ["draftsExport", "json"].compactMap { UTType(filenameExtension: $0) }
        // No lone .json: the picker would grant that file only, not the photos folders beside it.
        case .dayOne: [.zip, .folder]
        }
    }

    var title: String {
        switch self {
        case .notes: "Import Notes"
        case .bear: "Import From Bear"
        case .appleNotesExport: "Import From Apple Notes Export"
        case .evernote: "Import From Evernote"
        case .notion: "Import From Notion"
        case .obsidian: "Import From Obsidian"
        case .drafts: "Import From Drafts"
        case .dayOne: "Import From Day One"
        }
    }

    /// Shown under the files, the same words as the Mac panel.
    var message: String? {
        switch self {
        case .notes: nil
        case .bear: "A Bear backup (.bear2bk), or notes exported from Bear as TextBundle, TextPack, .bearnote or Markdown."
        case .appleNotesExport: "The folder (or its zip) that holds the Markdown files you exported from the Notes app. Files the notes link, such as PDFs and images, come along."
        case .evernote: "The export files (.enex) that Evernote wrote. A notebook, or the notes you selected, make one file each."
        case .notion: "The zip file Notion made when you exported your workspace, or the folder you unpacked it into."
        case .obsidian: "Folders become tags and links between notes keep working."
        case .drafts: "A .draftsExport backup, or the JSON file you exported from Drafts."
        case .dayOne: "Choose the zip from Day One's JSON export, or the folder you unpacked it into. Photos and other files come along."
        }
    }

    /// Obsidian notes and Apple Notes exports are titled by their file names, so the first-line switch would do nothing.
    var offersFirstLineTitle: Bool { self != .obsidian && self != .appleNotesExport }

    /// Apple Notes exports keep the numbered words as they are; the Mac sheet hides this switch too.
    var offersNumberedTags: Bool { self != .appleNotesExport }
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
                } footer: {
                    // Nothing to switch for an Apple Notes export: the hint sits under the file.
                    if !source.offersNumberedTags, let message = source.message { Text(verbatim: message) }
                }
                if source.offersNumberedTags {
                    Section {
                        if source.offersFirstLineTitle { Toggle("Use First Line as Title", isOn: $options.titleFromFirstLine) }
                        Toggle("Keep Number Tags as Text", isOn: $options.keepHashNumbersAsText)
                    } footer: {
                        Text(verbatim: "Words like #3rd or #2026-11 stay plain text, not tags."
                            + (source.message.map { " " + $0 } ?? ""))
                    }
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
