// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import Testing
@testable import TheoNotesCore

@Suite struct LibraryAttachmentsTests {
    @Test func listsLinkedFilesOfReadableNotesNewestFirst() throws {
        let tmp = try TempPaths()
        let db = try AppDatabase.inMemory()
        let store = NoteStore(db: db, notifier: nil, paths: tmp.paths)
        func note(_ title: String, _ file: String) throws -> String {
            try store.create(text: "# \(title)\n" + AttachmentMarkdown.link(for: file)).id
        }
        let old = try note("Old", "map.pdf")
        let new = try note("New", "photo.png")
        let archived = try note("Archived", "bill.pdf")
        let trashed = try note("Trashed", "gone.pdf")
        let locked = try note("Locked", "secret.pdf")
        // A file is dated when its note first links it: make the order explicit.
        try db.pool.write { db in
            for (id, seconds) in [(old, 100.0), (new, 200), (archived, 150), (trashed, 300), (locked, 400)] {
                try db.execute(sql: "UPDATE attachment SET createdAt = ? WHERE noteId = ?", arguments: [Date(timeIntervalSince1970: seconds), id])
            }
        }
        try store.archive([archived])
        try store.trash([trashed])
        try db.pool.write { try $0.execute(sql: "UPDATE note SET isLocked = 1 WHERE id = ?", arguments: [locked]) }

        let files = try db.pool.read { try LibraryQueries.libraryAttachments(db: $0) }
        #expect(files.map(\.noteId) == [new, archived, old])
        #expect(files.map(\.filename) == ["photo.png", "bill.pdf", "map.pdf"])
        #expect(files.first?.noteTitle == "New")
    }
}
