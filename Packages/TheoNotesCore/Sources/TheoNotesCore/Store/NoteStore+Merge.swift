// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB

public enum NoteMergeError: Error, Equatable {
    case needsTwoNotes
    case noteInTrash(id: String)
}

/// Several notes' texts and attachment files as one: the text of a merged note, or of one
/// exported file.
public struct NoteMergePlan: Equatable, Sendable {
    public struct File: Equatable, Sendable {
        public var noteID: String
        public var source: String
        /// The name the merged text links it by.
        public var name: String
    }

    public var text: String
    public var files: [File]

    /// The texts in the given order, a blank line between them; empty notes add nothing.
    /// `attachmentNames` lists the files of a note; those its text references come along, under
    /// unique names (`photo 2.jpg`), with the links of that note rewritten to match.
    public init(notes: [Note], attachmentNames: (Note) -> [String]) {
        var parts: [String] = []
        var files: [File] = []
        let present = notes.map(attachmentNames)
        // A link whose file is missing keeps its name to itself, so no other note's file is shown there.
        var used = Set(zip(notes, present).flatMap { note, names in
            let found = Set(names.map(AttachmentFiles.fileSystemKey))
            return NoteParser.attachmentOccurrences(in: TextNormalization.normalizeLineEndings(note.text))
                .map { AttachmentFiles.fileSystemKey($0.filename) }
                .filter { !found.contains($0) }
        })
        for (note, names) in zip(notes, present) {
            let references = AttachmentReferences(text: note.text)
            var renamed: [String: String] = [:]
            for source in names.sorted() where references.references(source) {
                guard let name = AttachmentFiles.uniqueCandidates(source).first(where: {
                    !used.contains(AttachmentFiles.fileSystemKey($0))
                }) else { continue }
                used.insert(AttachmentFiles.fileSystemKey(name))
                files.append(File(noteID: note.id, source: source, name: name))
                if name != source { renamed[AttachmentFiles.fileSystemKey(source)] = name }
            }
            var text = TextNormalization.normalizeLineEndings(note.text)
            if text.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
            text = Self.relinking(text, renamed)
            while text.last?.isWhitespace == true { text.removeLast() }
            if !text.isEmpty { parts.append(text) }
        }
        self.text = parts.joined(separator: "\n\n")
        self.files = files
    }

    private static func relinking(_ text: String, _ renamed: [String: String]) -> String {
        guard !renamed.isEmpty else { return text }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { Array($0.unicodeScalars) }
        let occurrences = NoteParser.attachmentOccurrences(in: text)
        for occurrence in occurrences.sorted(by: { ($0.line, $0.range.lowerBound) > ($1.line, $1.range.lowerBound) }) {
            guard let name = renamed[AttachmentFiles.fileSystemKey(occurrence.filename)] else { continue }
            lines[occurrence.line].replaceSubrange(occurrence.range, with: AttachmentLinkRewriter.encode(name).unicodeScalars)
        }
        return lines.map { String(String.UnicodeScalarView($0)) }.joined(separator: "\n")
    }
}

/// What `merge` did: enough to undo it.
public struct NoteMergeResult: Equatable, Sendable {
    public struct Original: Equatable, Sendable {
        public var id: String
        public var location: NoteLocation
        public var trashedAt: Date?
        public var archivedAt: Date?
    }

    public var mergedID: String
    public var mergedRevision: Int
    public var originals: [Original]
}

extension NoteStore {
    /// Makes one new note of `ids` (in that order, see `NoteMergePlan`) and moves the originals to
    /// the Trash, in one transaction. The new note is pinned where any original was, and lands in
    /// the Archive when all of them were there. Locked and trashed notes are refused. Open editor
    /// sessions must be flushed first: the stored text is what gets merged.
    public func merge(_ ids: [String], now: Date = .now) throws -> NoteMergeResult {
        let ids = Self.unique(ids)
        guard ids.count > 1 else { throw NoteMergeError.needsTwoNotes }
        let notes = try db.pool.read { db in
            try ids.map { id in
                let note = try Self.require(id, in: db)
                guard !note.isLocked else { throw StoreError.noteLocked(id: id) }
                guard note.location != .trash, note.deletedAt == nil else { throw NoteMergeError.noteInTrash(id: id) }
                return note
            }
        }
        let files = AttachmentFiles(paths: paths, database: db)
        let plan = NoteMergePlan(notes: notes) { note in
            ((try? FileManager.default.contentsOfDirectory(atPath: files.directory(for: note.id).path)) ?? [])
                .filter { !$0.hasPrefix(".") }
        }
        let newID = UUIDv7.make(now: now)
        let sources = Dictionary(uniqueKeysWithValues: plan.files.map {
            ($0.name, files.directory(for: $0.noteID).appendingPathComponent($0.source))
        })
        let staged = try files.stageTransformed(plan.files.map(\.name), noteId: newID) { name, destination in
            try FileManager.default.copyItem(at: sources[name]!, to: destination)
        }
        let result: NoteMergeResult
        do {
            result = try write { db in
                var originals: [NoteMergeResult.Original] = []
                var pinned = false
                for note in notes {
                    try NotePrivacy.requireNoPendingTransition(note.id, in: db)
                    let current = try Self.require(note.id, in: db)
                    guard current.revision == note.revision else { throw StoreError.revisionConflict(current: current.revision) }
                    pinned = pinned || current.isPinnedGlobal
                    originals.append(.init(id: current.id, location: current.location,
                                           trashedAt: current.trashedAt, archivedAt: current.archivedAt))
                }
                try AttachmentFiles.record(staged, in: db)
                _ = try Self.insert(id: newID, text: plan.text, now: now, in: db)
                let archived = originals.allSatisfy { $0.location == .archive }
                try db.execute(
                    sql: "UPDATE note SET isPinnedGlobal = ?, location = ?, archivedAt = ? WHERE id = ?",
                    arguments: [pinned, archived ? NoteLocation.archive : .notes,
                                archived ? Self.roundedToMillis(now) : nil, newID])
                for original in originals {
                    try db.execute(
                        sql: """
                            INSERT OR IGNORE INTO note_pin (noteId, tagId)
                            SELECT ?, tagId FROM note_pin
                            WHERE noteId = ? AND tagId IN (SELECT tagId FROM note_tag WHERE noteId = ?)
                            """,
                        arguments: [newID, original.id, newID])
                    try db.execute(
                        sql: "UPDATE note SET location = 'trash', trashedAt = ?, revision = revision + 1 WHERE id = ?",
                        arguments: [Self.roundedToMillis(now), original.id])
                }
                return NoteMergeResult(mergedID: newID, mergedRevision: try Self.require(newID, in: db).revision,
                                       originals: originals)
            }
        } catch {
            files.discard(staged)
            throw error
        }
        files.install(staged)
        return result
    }

    /// Puts the originals back where they were (those still in the Trash). The merged note is
    /// removed only when nothing could be lost with it: it is untouched and every original still
    /// exists. Otherwise it goes to the Trash.
    public func undoMerge(_ result: NoteMergeResult, now: Date = .now) throws {
        let removed = try write { db -> Bool in
            var complete = true
            for original in result.originals {
                guard let note = try Note.fetchOne(db, key: original.id) else { complete = false; continue }
                guard note.location == .trash else { continue }
                try db.execute(
                    sql: "UPDATE note SET location = ?, trashedAt = ?, archivedAt = ?, revision = revision + 1 WHERE id = ?",
                    arguments: [original.location, original.trashedAt, original.archivedAt, original.id])
            }
            guard let merged = try Note.fetchOne(db, key: result.mergedID) else { return false }
            if complete, merged.revision == result.mergedRevision {
                try Self.delete([merged.id], in: db)
                return true
            }
            try db.execute(
                sql: "UPDATE note SET location = 'trash', trashedAt = ?, revision = revision + 1 WHERE id = ?",
                arguments: [Self.roundedToMillis(now), merged.id])
            return false
        }
        if removed { _ = try removeFilesIfDeleted(noteId: result.mergedID) }
    }
}
