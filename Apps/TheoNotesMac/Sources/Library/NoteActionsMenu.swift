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

        let send = sendEntries(
            id: id, hasText: hasText, canExport: !window.isExportBlocked, settings: window.settings,
            export: { window.exportNote(id, as: $0) }, share: { window.shareNote(id, as: $0) },
            copyAs: { CopyAsRunner.start(window.makeCopyAs(), $0, target: .notes([id])) })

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
        let facts = model.noteActionFacts(for: item, listed: listed)
        let archived = facts.isArchived

        return send + [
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
            NoteActionEntry(title: NoteCommandMenu.copyWikiLink, isEnabled: facts.hasWikiLink) {
                model.copyToPasteboard(model.wikiLinkText(noteId: id).map { [$0] } ?? [])
            },
            NoteActionEntry(title: NewNoteFromSelection.title, isEnabled: NewNoteFromSelection.hasSelection(in: window.editor)) {
                window.newNoteFromSelection()
            },
        ]
    }

    /// Export Note, Copy As and Share, the same in both kinds of window.
    private static func sendEntries(
        id: String, hasText: Bool, canExport: Bool, settings: SettingsModel,
        export: @escaping (ExportFormat) -> Void, share: @escaping (ExportFormat) -> Void,
        copyAs: @escaping (CopyAsFormat) -> Void
    ) -> [NoteActionEntry] {
        let copyEntries = CopyAsFormat.allCases.map { format in NoteActionEntry(title: format.title) { copyAs(format) } }
            + [.divider, NoteActionEntry(title: CopyAsKeepTags.title, isChecked: settings.snapshot.keepTagsOnExport) {
                settings.set(.keepTagsOnExport, !settings.snapshot.keepTagsOnExport)
            }]
        return [
            NoteActionEntry(
                title: exportTitle, isEnabled: hasText && canExport,
                children: ExportFormat.allCases.map { format in NoteActionEntry(title: format.title) { export(format) } }),
            NoteActionEntry(title: CopyAsMenuPlacement.title, isEnabled: hasText, children: copyEntries),
            NoteActionEntry(
                title: ShareNote.menuTitle, isEnabled: hasText,
                children: ExportFormat.allCases.map { format in NoteActionEntry(title: format.title) { share(format) } }),
        ]
    }

    /// The ⋯ menu of a separate note window. Lock Note is not in it: the password sheets belong to
    /// a main window's note list.
    static func entries(for window: NoteWindowState) -> [NoteActionEntry] {
        let id = window.noteId
        guard window.noteExists, let note = (try? window.environment.store.note(id: id)) ?? nil else { return [] }
        let environment = window.environment, store = environment.store
        let editable = note.location != .trash
        let send = sendEntries(
            id: id, hasText: !note.isLocked, canExport: !window.isExportBlocked, settings: window.settings,
            export: { window.exportNote(id, as: $0) }, share: { window.shareNote(id, as: $0) },
            copyAs: { CopyAsRunner.start(window.makeCopyAs(), $0, target: .notes([id])) })
        return send + [
            .divider,
            NoteActionEntry(title: note.isPinnedGlobal ? "Unpin" : "Pin", isEnabled: editable) {
                window.change("pin") { try store.setPinned([id], pinned: !note.isPinnedGlobal) }
            },
            NoteActionEntry(title: note.isReadOnly ? NoteCommandMenu.allowEditing : NoteCommandMenu.makeReadOnly, isEnabled: editable) {
                environment.flushAll()
                window.change("read-only") { try store.setReadOnly(id, readOnly: !note.isReadOnly) }
            },
            NoteActionEntry(title: "Archive", isEnabled: note.location == .notes) {
                window.change("archive") { try store.archive([id]) }
            },
            .divider,
            NoteActionEntry(title: NoteCommandMenu.copyLink) {
                window.pasteboard.clearContents()
                window.pasteboard.setString(NoteLink.url(id: id).absoluteString, forType: .string)
            },
            NoteActionEntry(title: NoteCommandMenu.copyWikiLink, isEnabled: wikiLink(id, in: store) != nil) {
                guard let link = wikiLink(id, in: store) else { return }
                window.pasteboard.clearContents()
                window.pasteboard.setString(link, forType: .string)
            },
            NoteActionEntry(title: NewNoteFromSelection.title, isEnabled: NewNoteFromSelection.hasSelection(in: window.editor)) {
                window.newNoteFromSelection()
            },
        ]
    }

    private static func wikiLink(_ id: String, in store: NoteStore) -> String? {
        if case .success(let link)? = try? store.wikiLink(noteId: id) { return link }
        return nil
    }
}

extension NoteWindowState {
    /// A note window has no note list to run changes through, so it writes to the store itself.
    func change(_ name: String, _ body: () throws -> Void) {
        do { try body() } catch { appLogger.error("\(name, privacy: .public) from a note window failed: \(error)") }
        noteDidChange()
    }

    var isExportBlocked: Bool { exporter.isRunning || exporter.isChoosing || environment.operations.isBusy }

    func exportNote(_ id: String, as format: ExportFormat) {
        guard !isExportBlocked else { return }
        exporter.exportNote(id, as: format)
    }

    func shareNote(_ id: String, as format: ExportFormat) {
        ShareNote.start(
            noteId: id, format: format, keepTags: settings.snapshot.keepTagsOnExport,
            environment: environment, window: hostWindow, failed: { NSSound.beep() })
    }

    func makeCopyAs() -> CopyAs { TheoNotes.makeCopyAs(environment: environment, settings: settings) }

    func newNoteFromSelection() {
        guard let id = try? NewNoteFromSelection.create(from: editor, in: environment) else { return NSSound.beep() }
        openNote(id)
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
    let entries: () -> [NoteActionEntry]

    init(state: MainWindowState) { entries = { NoteActions.entries(for: state) } }
    init(state: NoteWindowState) {
        entries = {
            _ = state.changeCount // read, so a pin or read-only change from anywhere rebuilds the menu
            return NoteActions.entries(for: state)
        }
    }

    var body: some View {
        let entries = entries()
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
