// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

/// B1: "Merge into one file" exports a throwaway merged note and leaves the library alone.
@Suite struct MergedExportTests {
    let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("merged-\(UUID().uuidString)"))

    private func library() throws -> (AppDatabase, NoteStore) {
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        let database = try AppDatabase.inMemory()
        return (database, NoteStore(db: database, notifier: nil, paths: paths))
    }

    private func add(_ text: String, picture: Data? = nil, at time: Double, _ database: AppDatabase, _ store: NoteStore) throws -> Note {
        let note = try store.create(text: text, now: Date(timeIntervalSince1970: time))
        if let picture {
            _ = try AttachmentStore(paths: paths, database: database).add(data: picture, filename: "p.png", to: note.id)
        }
        return note
    }

    @Test func notesBecomeOneNoteInTheGivenOrderWithTheirFiles() throws {
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let (database, store) = try library()
        let first = try add("# First\n\n![](p.png)", picture: Data([1]), at: 100, database, store)
        let second = try add("# Second\n\n![](p.png)", picture: Data([2]), at: 200, database, store)
        let merged = try #require(try MergedExport(ids: [second.id, first.id, second.id], from: store))
        defer { merged.discard() }

        #expect(merged.note.title == "Second")
        #expect(merged.note.text == "# Second\n\n![](p.png)\n\n# First\n\n![](p%202.png)")
        #expect(merged.sourceIDs == [second.id, first.id])
        #expect(merged.note.createdAt == Date(timeIntervalSince1970: 100))
        #expect(merged.note.modifiedAt == Date(timeIntervalSince1970: 200))
        let files = AttachmentStore(paths: merged.paths, database: merged.database)
        let copied = try #require(files.url(for: "p 2.png", noteId: merged.note.id))
        #expect(try Data(contentsOf: copied) == Data([1]))

        // The exporter writes it like any note.
        let out = merged.paths.root.appendingPathComponent("out")
        let written = try NoteExporter(store: merged.store, paths: merged.paths).write(
            ExportItem(noteId: merged.note.id, folder: [], stem: "Second"), format: .markdown, under: out, options: ExportOptions())
        #expect(written.missingAttachments == [])
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.appendingPathComponent("Second").path).sorted() == ["p 2.png", "p.png"])

        // Nothing changed in the user's library, and nothing stays behind.
        #expect(try store.note(id: first.id)?.location == .notes)
        #expect(try store.note(id: second.id)?.text == "# Second\n\n![](p.png)")
        merged.discard()
        #expect(!FileManager.default.fileExists(atPath: merged.paths.root.path))
    }

    @Test func lockedNotesAreLeftOutAndNothingButLockedIsNothing() throws {
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let (database, store) = try library()
        let open = try add("Open", at: 1, database, store)
        let locked = try add("Secret", at: 2, database, store)
        try database.pool.write { try $0.execute(sql: "UPDATE note SET isLocked = 1, text = '', encryptedPayload = x'0102' WHERE id = ?", arguments: [locked.id]) }
        let merged = try #require(try MergedExport(ids: [locked.id, open.id], from: store))
        defer { merged.discard() }
        #expect(merged.note.text == "Open")
        #expect(merged.skippedLocked == [locked.id])
        #expect(try MergedExport(ids: [locked.id], from: store) == nil)
    }
}
