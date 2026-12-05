// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore

/// Note ▸ New Note from Selection: the editor's selected Markdown in a new note. The source note keeps it.
@MainActor
enum NewNoteFromSelection {
    static let title = "New Note from Selection"
    static let shortcut = KeyboardShortcut("n", modifiers: [.command, .option, .shift])

    static func hasSelection(in editor: EditorBridgeController) -> Bool {
        guard editor.status.showsNote, let selection = editor.status.selection else { return false }
        return selection.anchor != selection.head
    }

    /// The selected text of the note `editor` shows; nil without a note or a selection.
    static func text(in editor: EditorBridgeController) -> String? {
        guard hasSelection(in: editor), let text = editor.session?.text, let selection = editor.status.selection else { return nil }
        return InfoPanelModel.selectedText(in: text, selection: selection)
    }

    static func isDisabled(app: AppModel?, hasSelection: Bool) -> Bool {
        guard let app, !app.isLocked else { return true }
        return !hasSelection
    }
}

/// Publishes whether the window's editor has a selection. Its own modifier, so that moving the caret
/// re-evaluates this and not the whole window.
struct SelectionCommandState: ViewModifier {
    let editor: EditorBridgeController

    func body(content: Content) -> some View {
        content.focusedSceneValue(\.hasEditorSelection, NewNoteFromSelection.hasSelection(in: editor))
    }
}

extension AppModel {
    /// Shows the new note where the selection was made: in that main window, or in a new note window.
    /// A locked source makes a locked note. Returns the new note's id.
    @discardableResult
    func newNoteFromSelection(main: MainWindowState?, noteWindow: NoteWindowState?) -> String? {
        guard !isLocked, let editor = main?.editor ?? noteWindow?.editor else { return nil }
        // The copy takes the attachments of the stored note, so what was typed is saved first.
        environment.flushAll()
        guard let sourceID = editor.session?.noteId, let text = NewNoteFromSelection.text(in: editor) else {
            beep()
            return nil
        }
        do {
            let copy = try environment.store.note(id: sourceID)?.isLocked == true
                ? environment.vault.requireAccess().createFromSelection(of: sourceID, text: text)
                : environment.store.createFromSelection(of: sourceID, text: text)
            if let main { main.showNewNote(copy.id, caret: nil) } else { openNoteInNewWindow(id: copy.id) }
            return copy.id
        } catch {
            appLogger.error("could not create a note from the selection: \(error)")
            if let main { main.model.banner = .commandFailed(action: "new note") } else { beep() }
            return nil
        }
    }
}
