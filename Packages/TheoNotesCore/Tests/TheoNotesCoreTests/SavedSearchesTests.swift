// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import Testing
@testable import TheoNotesCore

@Suite struct SavedSearchesTests {
    let db: AppDatabase
    let saved: SavedSearches

    init() throws {
        db = try AppDatabase.inMemory()
        saved = SavedSearches(db: db)
    }

    @Test func testAddRenameDeleteKeepOrder() throws {
        #expect(try saved.list().isEmpty)
        let a = try saved.add(name: "  Open work \n", query: " #work @todo ")
        let b = try saved.add(name: "Ideas", query: "#idea")
        #expect(a.name == "Open work" && a.query == "#work @todo")
        #expect(try saved.list().map(\.id) == [a.id, b.id])
        try saved.rename(id: a.id, to: "Work todos")
        #expect(try saved.list().first?.name == "Work todos")
        try saved.delete(id: a.id)
        #expect(try saved.list() == [b])
    }

    @Test func testRejectsBlankAndUnknown() throws {
        #expect(throws: SavedSearchError.emptyName) { try saved.add(name: "  ", query: "x") }
        #expect(throws: SavedSearchError.emptyQuery) { try saved.add(name: "x", query: " \n") }
        let a = try saved.add(name: "A", query: "a")
        #expect(throws: SavedSearchError.emptyName) { try saved.rename(id: a.id, to: "") }
        #expect(throws: SavedSearchError.notFound("nope")) { try saved.delete(id: "nope") }
        #expect(throws: SavedSearchError.notFound("nope")) { try saved.rename(id: "nope", to: "B") }
    }

    @Test func testFindByIdOrNameAndPersistsInTheSettingTable() throws {
        let a = try saved.add(name: "Café notes", query: "cafe")
        #expect(try saved.find(a.id) == a)
        #expect(try saved.find("cafe notes") == a)  // case and diacritics
        #expect(try saved.find("missing") == nil)
        // A second handle on the same database sees it (a relaunch reads the same row).
        #expect(try SavedSearches(db: db).list() == [a])
        // A damaged value reads as no saved searches instead of failing.
        try db.pool.write { try $0.execute(sql: "UPDATE setting SET value = 'oops' WHERE key = 'savedSearches'") }
        #expect(try saved.list().isEmpty)
    }
}
