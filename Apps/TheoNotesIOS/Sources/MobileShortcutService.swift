// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import TheoNotesCore
import Foundation
import GRDB
import UniformTypeIdentifiers

/// App Intents use the current app library supplied by their host, never an independent store.
/// Protected notes stay outside automation even while their interactive vault is unlocked.
@MainActor
final class MobileShortcutService {
    enum Failure: LocalizedError, Equatable {
        case accessDenied, noteUnavailable, readOnly, noSuchTag, noRecentNote, noTags
        var errorDescription: String? {
            switch self {
            case .accessDenied: "Open and unlock Theo Notes before running this shortcut."
            case .noteUnavailable: "This note is unavailable to Shortcuts. It may have been deleted, moved to Trash or password protected."
            case .readOnly: "Restore this note to Notes and turn off read-only mode before changing it."
            case .noSuchTag: "No note carries this tag."
            case .noRecentNote: "No unprotected note has been viewed yet."
            case .noTags: "Enter at least one tag."
            }
        }
    }

    private let library: MobileLibrary
    init(library: MobileLibrary) { self.library = library }

    func create(text: String, title: String?) throws -> Note {
        try prepare()
        let source = title.map { "# " + $0 + "\n" + text } ?? text
        let note = try library.store.create(text: source)
        try library.refreshSessions()
        try library.reveal(note.id)
        return note
    }

    func append(text: String, to id: String) throws -> Note {
        try prepare()
        let current = try editableNote(id)
        let note = try library.store.updateText(id: id, text: current.text + text, expectedRevision: current.revision)
        try library.refreshSessions()
        return note
    }

    /// Adds the file to the note and its link on a new line at the end.
    func appendFile(data: Data, filename: String, to id: String) throws -> Note {
        try prepare()
        let current = try editableNote(id)
        let name = try library.addAttachment(data: data, filename: filename, noteID: id)
        let separator = current.text.isEmpty || current.text.hasSuffix("\n") ? "" : "\n"
        let note = try library.store.updateText(
            id: id, text: current.text + separator + AttachmentMarkdown.link(for: name), expectedRevision: current.revision)
        try library.refreshSessions()
        return note
    }

    func addTags(_ tags: [String], to id: String) throws -> Note {
        try prepare()
        let names = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !names.isEmpty else { throw Failure.noTags }
        _ = try editableNote(id)
        try library.store.addTags(names, to: [id], position: library.settings.tagPosition)
        return try changed(id)
    }

    func trash(id: String) throws -> Note {
        try prepare()
        _ = try accessibleNote(id)
        try library.store.trash([id])
        return try changed(id)
    }

    func archive(id: String) throws -> Note {
        try prepare()
        _ = try accessibleNote(id)
        try library.store.archive([id])
        return try changed(id)
    }

    /// Pins at the top of the note list (the global pin), or unpins.
    func setPinned(_ pinned: Bool, id: String) throws -> Note {
        try prepare()
        _ = try accessibleNote(id)
        try library.store.setPinned([id], pinned: pinned)
        return try changed(id)
    }

    func openTag(_ tag: String) throws {
        try prepare()
        let path = try existingTag(tag)
        if library.workspace != nil { try library.enterWorkspace(nil) }
        library.scope = .tag(path)
        library.query = ""
        library.selectedID = nil
    }

    func openWorkspace(_ tag: String) throws {
        try prepare()
        try library.enterWorkspace(try existingTag(tag))
    }

    func closeWorkspace() throws {
        try prepare()
        try library.enterWorkspace(nil)
    }

    /// The unprotected note an editor showed last, outside the Trash.
    func lastViewedNote() throws -> Note {
        try prepare()
        guard let id = try library.database.pool.read({ try LibraryQueries.lastViewedNoteId(db: $0) }) else {
            throw Failure.noRecentNote
        }
        return try accessibleNote(id)
    }

    /// One note as a single file in `format`; a TextBundle is a folder and is not offered.
    func export(id: String, format: MobileExportFormat) async throws -> (data: Data, filename: String, type: UTType) {
        try prepare()
        let note = try accessibleNote(id)
        guard format != .textBundle else { throw CocoaError(.featureUnsupported) }
        let access = try MobileExportAccess(library: library, ids: [id])
        let wrapper = try await access.document(format: format, preferences: library.preferences, dark: false)
        guard let data = wrapper.regularFileContents else { throw CocoaError(.fileReadUnknown) }
        return (data, ExportNaming.stem(forTitle: note.title) + "." + format.fileExtension, format.contentType)
    }

    /// A fresh backup of the library, copied under its export name into a temporary folder.
    func backup() async throws -> URL {
        try prepare()
        return try MobileBackupExportFile.make(from: try await library.makeBackup())
    }

    func note(id: String) throws -> Note {
        try prepare()
        return try accessibleNote(id)
    }

    /// The shared parser handles tags, phrases and Bear search operators. Apply privacy filters
    /// before LIMIT so protected results cannot hide eligible notes or escape through entities.
    func find(query: String, limit: Int = 50) throws -> [Note] {
        try prepare()
        let limit = min(100, max(0, limit))
        guard limit > 0 else { return [] }
        let expression = SearchParser.parse(query)
        let notes = SearchCompiler.compile(expression, scope: .notes, sort: .modifiedDescending, now: .now, calendar: .current)
        let archive = SearchCompiler.compile(expression, scope: .archive, sort: .modifiedDescending, now: .now, calendar: .current)
        return try library.database.pool.read { db in
            try Note.fetchAll(db, sql: """
                SELECT n.* FROM note n
                WHERE n.id IN (SELECT id FROM (\(notes.sql)) UNION SELECT id FROM (\(archive.sql)))
                  AND NOT n.isLocked AND n.location != 'trash' AND n.deletedAt IS NULL
                ORDER BY n.modifiedAt DESC, n.id DESC LIMIT ?
                """, arguments: notes.arguments + archive.arguments + StatementArguments([limit]))
        }
    }

    func open(id: String) throws {
        try prepare()
        let note = try accessibleNote(id)
        try library.reveal(note.id)
    }

    private func prepare() throws {
        guard !library.appLocked, !library.isClosed, !library.isClosing, !library.libraryOperationBusy else { throw Failure.accessDenied }
        try library.flush()
    }

    private func editableNote(_ id: String) throws -> Note {
        let note = try accessibleNote(id)
        guard note.location == .notes, !note.isReadOnly else { throw Failure.readOnly }
        return note
    }

    private func changed(_ id: String) throws -> Note {
        try library.refreshSessions()
        guard let note = try library.store.note(id: id) else { throw Failure.noteUnavailable }
        return note
    }

    /// The tag as the library spells it, from `tag`, `#tag` or `#two words#`.
    private func existingTag(_ tag: String) throws -> String {
        var name = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix("#") { name.removeFirst() }
        while name.hasSuffix("#") { name.removeLast() }
        let key = Workspace(path: name).key
        guard !key.isEmpty, let path = try library.database.pool.read({
            try String.fetchOne($0, sql: "SELECT displayPath FROM tag WHERE pathKey = ?", arguments: [key])
        }) else { throw Failure.noSuchTag }
        return path
    }

    private func accessibleNote(_ id: String) throws -> Note {
        guard let note = try library.store.note(id: id), !note.isLocked, note.location != .trash, note.deletedAt == nil else {
            throw Failure.noteUnavailable
        }
        return note
    }
}
