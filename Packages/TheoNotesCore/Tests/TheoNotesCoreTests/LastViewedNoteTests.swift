// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

@Suite struct LastViewedNoteTests {
    @Test func theLatestOpenOutsideTheTrashAnswers() throws {
        let tmp = try TempPaths()
        let db = try AppDatabase.inMemory()
        let store = NoteStore(db: db, notifier: nil, paths: tmp.paths)
        let a = try store.create(text: "a"), b = try store.create(text: "b")
        func last() throws -> String? { try db.pool.read { try LibraryQueries.lastViewedNoteId(db: $0) } }
        #expect(try last() == nil)
        try store.recordOpened(noteId: a.id, now: Date(timeIntervalSince1970: 1))
        try store.recordOpened(noteId: b.id, now: Date(timeIntervalSince1970: 2))
        #expect(try last() == b.id)
        try store.trash([b.id])
        #expect(try last() == a.id)
    }
}
