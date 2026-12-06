// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import TheoNotesCore

/// Note History, reminders and the Next Up card (C4).
extension MobileLibrary {
    /// Turns reminders on for this library. Only the app's own launch calls it with the live center.
    func startReminders(center: any MobileNotificationCenterClient) {
        let scheduler = MobileNotificationScheduler(library: self, center: center)
        reminders = scheduler
        scheduler.start()
        refreshNextUp()
        Task { await scheduler.catchUp() }
    }

    // MARK: Note History

    /// Earlier versions of a note, newest first. A locked note's history needs the open vault.
    func history(of noteID: String) throws -> [NoteSnapshot] {
        guard !isClosed, !appLocked, let note = try store.note(id: noteID), canRead(note) else { return [] }
        if note.isLocked {
            guard let privateAccess else { return [] }
            return try privateAccess.snapshots(noteId: noteID)
        }
        return try store.snapshots(noteId: noteID)
    }

    func historyText(_ snapshotID: String, of noteID: String) throws -> String {
        guard !appLocked, let note = try store.note(id: noteID), canRead(note) else { throw NotePrivacyError.accessRevoked }
        if note.isLocked, let privateAccess { return try privateAccess.snapshotText(id: snapshotID) }
        return try store.snapshotText(id: snapshotID)
    }

    /// Whether a version may replace the note: the same rule as editing it.
    func canRestoreVersion(of noteID: String) -> Bool {
        guard let note = (try? store.note(id: noteID)) ?? nil else { return false }
        return canRead(note) && !note.isReadOnly && note.location == .notes && note.deletedAt == nil
    }

    /// Writes an earlier version into the note. What was typed is saved first, and the current text
    /// becomes a version of its own in the same transaction.
    func restoreVersion(_ snapshotID: String, of noteID: String, in navigation: MobileSceneNavigation) async throws {
        try await changeNotesAfterDraining(in: navigation) {
            try self.cachedSession(for: noteID)?.flush()
            guard self.canRestoreVersion(of: noteID), let note = try self.store.note(id: noteID) else { throw MobileEditorDrainError.busy }
            if note.isLocked, let access = self.privateAccess {
                _ = try access.replaceNote(withSnapshot: snapshotID, expectedRevision: note.revision)
            } else {
                _ = try self.store.replaceNote(withSnapshot: snapshotID, expectedRevision: note.revision)
            }
            _ = try self.cachedSession(for: noteID)?.handleExternalChange()
        }
    }

    // MARK: Reminders

    /// What a reminder from this caret would be about. What was typed is saved first, so the
    /// line's hash is the stored line's.
    func reminderTarget(noteID: String, caret: Int?) throws -> MobileReminderTarget {
        try cachedSession(for: noteID)?.flush()
        guard let note = try store.note(id: noteID), canRead(note) else { throw StoreError.noteNotFound(id: noteID) }
        return MobileReminderTarget.resolve(note: note, caret: caret)
    }

    // MARK: Next Up

    func refreshNextUp() {
        guard !isClosed, !isClosing, !libraryOperationBusy else { return }
        guard !appLocked else { if nextUp != nil { nextUp = nil }; return }
        let candidate = (try? FocusCard(store: store).next(now: .now)) ?? nil
        if candidate != nextUp { nextUp = candidate }
    }

    /// Opens the card's note at its line; a reminder is handled by being opened.
    func openNextUp(in navigation: MobileSceneNavigation) throws {
        guard let candidate = nextUp else { return }
        nextUpAwaitingEditor = nil
        let caret: Int? = switch candidate {
        case .reminder(let reminder): reminder.caretOffset
        case .todo(let todo): todo.caretOffset
        case .capture: nil
        }
        if let caret { navigation.pendingCaret[candidate.noteId] = caret }
        try reveal(candidate.noteId, in: navigation)
        if let caret { placeCaretInOpenEditor(candidate.noteId, caret: caret, in: navigation) }
        // A note that is already on screen counts at once; otherwise the editor says so when it has loaded the note,
        // so a reminder is never dropped without being shown.
        if openEditor(for: candidate.noteId, in: navigation) != nil { try FocusCard(store: store).opened(candidate); refreshNextUp() }
        else { nextUpAwaitingEditor = candidate }
    }

    /// The editor has loaded `noteId`: a tapped Next Up card for it is handled now.
    func finishNextUpOpen(noteId: String) {
        guard let candidate = nextUpAwaitingEditor, candidate.noteId == noteId else { return }
        nextUpAwaitingEditor = nil
        do { try FocusCard(store: store).opened(candidate) } catch { errorMessage = error.localizedDescription }
        refreshNextUp()
    }

    func nextUpLater() throws {
        guard let candidate = nextUp else { return }
        try FocusCard(store: store).later(candidate, now: .now)
        refreshNextUp()
    }

    func nextUpNotToday() throws {
        try FocusCard(store: store).notToday(now: .now)
        refreshNextUp()
    }

    /// Checks the card's one box, with its pages drained first.
    func nextUpDone(in navigation: MobileSceneNavigation) async throws {
        guard case .todo(let todo)? = nextUp, !todo.isReadOnly else { return }
        try await changeNotesAfterDraining(in: navigation) {
            try self.cachedSession(for: todo.noteId)?.flush()
            self.todoUndo = try FocusCard(store: self.store).done(todo)
            _ = try self.cachedSession(for: todo.noteId)?.handleExternalChange()
        }
        refreshNextUp()
    }

    /// Only while the note still reads what Done wrote; a later edit keeps the person's text.
    func undoNextUpDone(in navigation: MobileSceneNavigation) async throws {
        guard let toggle = todoUndo else { return }
        try await changeNotesAfterDraining(in: navigation) {
            try self.cachedSession(for: toggle.noteId)?.flush()
            _ = try FocusCard(store: self.store).undo(toggle)
            self.todoUndo = nil
            _ = try self.cachedSession(for: toggle.noteId)?.handleExternalChange()
        }
        refreshNextUp()
    }
}
