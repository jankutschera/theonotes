// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import TheoNotesCore

enum DailyNoteMenu {
    static let title = "Open Daily Note"
}

extension AppModel {
    /// File ▸ Open Daily Note (⇧⌘D): today's note, made first from Settings' daily template (or empty)
    /// when the day has none. It opens where the command was used: the main window's editor, the note
    /// window, or a new window when none is in front.
    func openDailyNote(main: MainWindowState?, noteWindow: NoteWindowState?) {
        guard !isLocked else { return }
        do {
            let template = try TheoNotesCore.Settings(db: environment.database).value(.dailyNoteTemplate)
            guard let result = try environment.store.dailyNote(templateId: template) else { return }
            let source: QuickOpenSource? = main.map { .main($0) } ?? noteWindow.map { .note($0) }
            showFromQuickOpen(noteId: result.note.id, caret: result.caretOffset, newWindow: false, in: source)
        } catch {
            appLogger.error("could not open the daily note: \(error)")
            NSSound.beep()
        }
    }
}
