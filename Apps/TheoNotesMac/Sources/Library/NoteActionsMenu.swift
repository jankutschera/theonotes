// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore

/// One entry of the ⋯ menu on the open note. The menu is data so tests can read its structure.
struct NoteActionEntry {
    var title: String
    var isEnabled = true
    var isChecked: Bool?
    var children: [NoteActionEntry] = []
    var run: @MainActor () -> Void = {}

    static let dividerTitle = "-"
    static let divider = NoteActionEntry(title: dividerTitle)
}

/// The ⋯ menu on the open note: what it offers for the note the editor shows, whatever the list
/// has selected.
@MainActor
enum NoteActions {
    static let title = "Note Actions"
    static let exportTitle = "Export Note"

    /// The note the editor shows, as the list (or, once it left the list, the library) has it.
    static func openItem(in window: MainWindowState) -> NoteListItem? {
        guard let id = window.model.focusedNoteID else { return nil }
        return window.model.items.first { $0.id == id } ?? window.model.unlistedFocusedItem
    }

    static func entries(for window: MainWindowState) -> [NoteActionEntry] {
        guard let item = openItem(in: window) else { return [] }
        let model = window.model, id = item.id
        let listed = model.items.contains { $0.id == id }
        // A note that left the list is in Notes or Archive (`LibraryQueries.item` skips the Trash).
        let inTrash = model.scope == .trash && listed
        let hasText = !item.isLocked

        let export = ExportFormat.allCases.map { format in
            NoteActionEntry(title: format.title) { window.exportNote(id, as: format) }
        }
        let copyAs = CopyAsFormat.allCases.map { format in
            NoteActionEntry(title: format.title) {
                CopyAsRunner.start(window.makeCopyAs(), format, target: .notes([id]))
            }
        } + [.divider, NoteActionEntry(title: CopyAsKeepTags.title, isChecked: window.settings.snapshot.keepTagsOnExport) {
            window.settings.set(.keepTagsOnExport, !window.settings.snapshot.keepTagsOnExport)
        }]
        let share = ExportFormat.allCases.map { format in
            NoteActionEntry(title: format.title) { window.shareNote(id, as: format) }
        }

        // Removing a lock works on the list's selection: a note that left the list is shown there first.
        let lock = item.isLocked
            ? NoteActionEntry(title: NotePrivacyMenu.removeLock, isEnabled: !inTrash) {
                if !listed { model.reveal(noteId: id) }
                if model.selectedNoteIDs != [id] { model.selectNotes([id]) }
                Task { await window.privacy.removeLockFromSelectedNote() }
            }
            : NoteActionEntry(title: NotePrivacyMenu.lockNote, isEnabled: !inTrash) {
                Task { await window.privacy.lock(ids: [id]) }
            }
        let archived = model.isArchived(id)

        return [
            NoteActionEntry(title: exportTitle, isEnabled: hasText && !window.isExportBlocked, children: export),
            NoteActionEntry(title: CopyAsMenuPlacement.title, isEnabled: hasText, children: copyAs),
            NoteActionEntry(title: ShareNote.menuTitle, isEnabled: hasText, children: share),
            .divider,
            NoteActionEntry(title: item.isPinned ? "Unpin" : "Pin", isEnabled: !inTrash) {
                model.setPinned(noteId: id, !item.isPinned)
            },
            NoteActionEntry(title: item.isReadOnly ? NoteCommandMenu.allowEditing : NoteCommandMenu.makeReadOnly, isEnabled: !inTrash) {
                model.setReadOnly(noteId: id, !item.isReadOnly)
            },
            NoteActionEntry(title: "Archive", isEnabled: !inTrash && !archived) {
                model.archiveWithUndo([id], undoManager: model.undoManager)
            },
            lock,
            .divider,
            NoteActionEntry(title: NoteCommandMenu.copyLink) { model.copyLink(noteId: id) },
            NoteActionEntry(title: NewNoteFromSelection.title, isEnabled: NewNoteFromSelection.hasSelection(in: window.editor)) {
                window.newNoteFromSelection()
            },
        ]
    }
}

extension MainWindowState {
    /// Export Note ▸ <format> (Note menu and ⋯): the format is chosen, the folder panel follows.
    func exportNote(_ id: String, as format: ExportFormat) {
        guard !isExportBlocked else { return }
        exporter.exportNote(id, as: format)
    }

    /// Share ▸ <format> (Note menu and ⋯).
    func shareNote(_ id: String, as format: ExportFormat) {
        let model = model
        ShareNote.start(
            noteId: id, format: format, keepTags: settings.snapshot.keepTagsOnExport,
            environment: model.environment, window: window,
            failed: { model.banner = .commandFailed(action: "share") })
    }
}

/// The ⋯ toolbar button of the editor column. Its own view, so that moving the caret re-evaluates
/// this and not the window.
struct NoteActionsToolbarMenu: View {
    let state: MainWindowState

    var body: some View {
        let entries = NoteActions.entries(for: state)
        Menu {
            NoteActionMenuItems(entries: entries)
        } label: {
            Label(NoteActions.title, systemImage: "ellipsis.circle")
        }
        .menuIndicator(.hidden)
        .disabled(entries.isEmpty)
        .help(NoteActions.title)
    }
}

private struct NoteActionMenuItems: View {
    let entries: [NoteActionEntry]

    var body: some View {
        ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
            if entry.title == NoteActionEntry.dividerTitle {
                Divider()
            } else if entry.children.isEmpty {
                NoteActionButton(entry: entry)
            } else {
                // Submenus are one level deep.
                Menu(entry.title) {
                    ForEach(Array(entry.children.enumerated()), id: \.offset) { _, child in
                        if child.title == NoteActionEntry.dividerTitle { Divider() } else { NoteActionButton(entry: child) }
                    }
                }
                .disabled(!entry.isEnabled)
            }
        }
    }
}

private struct NoteActionButton: View {
    let entry: NoteActionEntry

    var body: some View {
        Group {
            if let checked = entry.isChecked {
                Toggle(entry.title, isOn: Binding(get: { checked }, set: { _ in entry.run() }))
            } else {
                Button(entry.title) { entry.run() }
            }
        }
        .disabled(!entry.isEnabled)
    }
}
