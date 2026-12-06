// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import TheoNotesCore

/// What the system actions (Shortcuts, Siri) may do with a library. Writes are the commands the CLI and MCP use;
/// locked notes and the Trash stay invisible. The host app checks App Lock before it asks.
public struct IntentLibrary: Sendable {
    public enum Failure: LocalizedError, Equatable {
        case noteUnavailable, readOnly, noSuchTag, noRecentNote, noTags
        case refused(String)
        public var errorDescription: String? {
            switch self {
            case .noteUnavailable: "This note is unavailable to Shortcuts. It may have been deleted, moved to Trash or password protected."
            case .readOnly: "Restore this note to Notes and turn off read-only mode before changing it."
            case .noSuchTag: "No note carries this tag."
            case .noRecentNote: "No unprotected note has been viewed yet."
            case .noTags: "Enter at least one tag."
            case .refused(let message): message
            }
        }
    }

    private let library: AutomationLibrary
    private let service: AutomationService

    public init(library: AutomationLibrary, context: AutomationContext = .live) {
        self.library = library
        service = AutomationService(library: library, context: context)
    }

    public func note(id: String) throws -> Note {
        guard let note = try library.store.note(id: id), !note.isLocked, note.location != .trash, note.deletedAt == nil else {
            throw Failure.noteUnavailable
        }
        return note
    }

    public func find(query: String, limit: Int = 50) throws -> [Note] {
        try Self.find(query: query, limit: limit, database: library.database)
    }

    /// The shared parser handles tags, phrases and search operators over Notes and Archive. Privacy filters apply
    /// before LIMIT so protected results cannot hide eligible notes or escape through entities.
    public static func find(query: String, limit: Int = 50, database: AppDatabase) throws -> [Note] {
        let limit = min(100, max(0, limit))
        guard limit > 0 else { return [] }
        let expression = SearchParser.parse(query)
        let notes = SearchCompiler.compile(expression, scope: .notes, sort: .modifiedDescending, now: .now, calendar: .current)
        let archive = SearchCompiler.compile(expression, scope: .archive, sort: .modifiedDescending, now: .now, calendar: .current)
        return try database.pool.read { db in
            try Note.fetchAll(db, sql: """
                SELECT n.* FROM note n
                WHERE n.id IN (SELECT id FROM (\(notes.sql)) UNION SELECT id FROM (\(archive.sql)))
                  AND NOT n.isLocked AND n.location != 'trash' AND n.deletedAt IS NULL
                ORDER BY n.modifiedAt DESC, n.id DESC LIMIT ?
                """, arguments: notes.arguments + archive.arguments + StatementArguments([limit]))
        }
    }

    /// The tag as the library spells it, from `tag`, `#tag` or `#two words#`.
    public static func tagPath(_ tag: String, database: AppDatabase) throws -> String {
        var name = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix("#") { name.removeFirst() }
        while name.hasSuffix("#") { name.removeLast() }
        let key = Workspace(path: name).key
        guard !key.isEmpty, let path = try database.pool.read({
            try String.fetchOne($0, sql: "SELECT displayPath FROM tag WHERE pathKey = ?", arguments: [key])
        }) else { throw Failure.noSuchTag }
        return path
    }

    public func tagPath(_ tag: String) throws -> String { try Self.tagPath(tag, database: library.database) }

    /// The unprotected note an editor showed last, outside the Trash.
    public func lastViewedNote() throws -> Note {
        guard let id = try library.database.pool.read({ try LibraryQueries.lastViewedNoteId(db: $0) }) else {
            throw Failure.noRecentNote
        }
        return try note(id: id)
    }

    public func create(text: String, title: String?) throws -> Note {
        let record = try run { () throws(AutomationError) in
            try service.create(title: title, content: text, tags: [], ifNotExists: false, template: nil)
        }
        return try note(id: record.id)
    }

    /// Appends exactly `text`: no line break is added.
    public func append(text: String, to id: String) throws -> Note {
        _ = try editable(id)
        _ = try run { () throws(AutomationError) in
            try service.mutate(.id(id), preservingModifiedDate: false) { note, _ throws(AutomationError) in note.text + text }
        }
        return try note(id: id)
    }

    /// Adds the file to the note and its link on a new line at the end.
    public func appendFile(data: Data, filename: String, to id: String) throws -> Note {
        _ = try editable(id)
        _ = try run { () throws(AutomationError) in
            try service.addAttachment(.id(id), data: data, filename: filename, preservingModifiedDate: false) { link, note, _ throws(AutomationError) in
                note.text + (note.text.isEmpty || note.text.hasSuffix("\n") ? "" : "\n") + link
            }
        }
        return try note(id: id)
    }

    public func addTags(_ tags: [String], to id: String) throws -> Note {
        let names = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !names.isEmpty else { throw Failure.noTags }
        _ = try editable(id)
        _ = try run { () throws(AutomationError) in try service.addTags(.id(id), tags: names) }
        return try note(id: id)
    }

    /// The note as it is after the move; it is no longer reachable through `note(id:)`.
    public func trash(id: String) throws -> Note {
        _ = try note(id: id)
        _ = try run { () throws(AutomationError) in try service.trash(.id(id)) }
        return try stored(id)
    }

    public func archive(id: String) throws -> Note {
        _ = try note(id: id)
        _ = try run { () throws(AutomationError) in try service.archive(.id(id)) }
        return try note(id: id)
    }

    /// Pins at the top of the note list (the global pin), or unpins.
    public func setPinned(_ pinned: Bool, id: String) throws -> Note {
        _ = try note(id: id)
        _ = try run { () throws(AutomationError) in
            pinned ? try service.addPins(.id(id), targets: ["global"]) : try service.removePins(.id(id), targets: ["global"])
        }
        return try note(id: id)
    }

    private func editable(_ id: String) throws -> Note {
        let note = try note(id: id)
        guard note.location == .notes, !note.isReadOnly else { throw Failure.readOnly }
        return note
    }

    private func stored(_ id: String) throws -> Note {
        guard let note = try library.store.note(id: id) else { throw Failure.noteUnavailable }
        return note
    }

    private func run<T>(_ body: () throws(AutomationError) -> T) throws -> T {
        do { return try body() } catch { throw Failure.refused(error.message) }
    }
}
