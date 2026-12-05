// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB

/// "Merge into one file" (B1): several notes as one note in a throwaway library (the database in
/// memory, the attachment copies in a temporary folder), so every export format writes it the way
/// it writes any note. The user's library is only read. Call `discard` when the export is done.
public struct MergedExport: Sendable {
    public let note: Note
    public let database: AppDatabase
    public let store: NoteStore
    public let paths: AppPaths
    /// The notes in the file, in order.
    public let sourceIDs: [String]
    public let skippedLocked: [String]

    /// The texts and files as `merge` would join them (`NoteMergePlan`), in the order of `ids`.
    /// Locked notes are left out and counted; nil when nothing else is left.
    public init?(ids: [String], from source: NoteStore) throws {
        var notes: [Note] = [], locked: [String] = []
        var seen = Set<String>()
        for id in ids where seen.insert(id).inserted {
            guard let note = try source.note(id: id) else { throw StoreError.noteNotFound(id: id) }
            if note.isLocked { locked.append(id) } else { notes.append(note) }
        }
        guard let first = notes.first else { return nil }
        let sourceFiles = AttachmentFiles(paths: source.paths, database: source.db)
        let plan = NoteMergePlan(notes: notes) { note in
            ((try? FileManager.default.contentsOfDirectory(atPath: sourceFiles.directory(for: note.id).path)) ?? [])
                .filter { !$0.hasPrefix(".") }
        }
        let paths = AppPaths(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("TheoNotesMerge-\(UUID().uuidString)", isDirectory: true))
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        do {
            let database = try AppDatabase.inMemory()
            let store = NoteStore(db: database, notifier: nil, paths: paths)
            let files = AttachmentFiles(paths: paths, database: database)
            let id = UUIDv7.make(now: first.createdAt)
            let sources = Dictionary(uniqueKeysWithValues: plan.files.map {
                ($0.name, sourceFiles.directory(for: $0.noteID).appendingPathComponent($0.source))
            })
            let staged = try files.stageTransformed(plan.files.map(\.name), noteId: id) { name, destination in
                try FileManager.default.copyItem(at: sources[name]!, to: destination)
            }
            let created = notes.map(\.createdAt).min()!, modified = notes.map(\.modifiedAt).max()!
            try database.pool.write { db in
                try AttachmentFiles.record(staged, in: db)
                _ = try NoteStore.insert(id: id, text: plan.text, now: modified, in: db)
                try db.execute(sql: "UPDATE note SET createdAt = ? WHERE id = ?", arguments: [created, id])
            }
            files.install(staged)
            guard let note = try store.note(id: id) else { throw StoreError.noteNotFound(id: id) }
            self.note = note
            self.database = database
            self.store = store
        } catch {
            try? FileManager.default.removeItem(at: paths.root)
            throw error
        }
        self.paths = paths
        sourceIDs = notes.map(\.id)
        skippedLocked = locked
    }

    public func discard() {
        try? FileManager.default.removeItem(at: paths.root)
    }
}
