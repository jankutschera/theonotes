// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CoreSpotlight
import Foundation
import GRDB
import Testing

@testable import TheoNotesCore

@Suite struct NoteIndexItemTests {
    @Test func onlyReadableNotesOutsideTheTrashBecomeItems() throws {
        let tmp = try TempPaths()
        let database = try AppDatabase(path: tmp.paths.database)
        let store = NoteStore(db: database, notifier: ChangeNotifier(), paths: tmp.paths)
        let open = try store.create(text: "# Open\n**bold** words")
        let archived = try store.create(text: "# Archived")
        let trashed = try store.create(text: "# Trashed")
        let locked = try store.create(text: "# Locked")
        try store.archive([archived.id])
        try store.trash([trashed.id])
        try database.pool.write { try $0.execute(sql: "UPDATE note SET isLocked=1, text='' WHERE id=?", arguments: [locked.id]) }

        let items = try NoteIndexItem.load(database: database, paths: tmp.paths)
        #expect(Set(items.map(\.noteID)) == [open.id, archived.id])
        let all = try database.pool.read { try Note.fetchAll($0) }
        #expect(Set(NoteIndexItem.items(notes: all, paths: tmp.paths).map(\.noteID)) == [open.id, archived.id])

        let item = try #require(items.first { $0.noteID == open.id })
        #expect(item.title == "Open")
        #expect(item.text.contains("bold words"))
        #expect(!item.text.contains("**"))
        #expect(NoteIndexItem.noteID(from: item.id, paths: tmp.paths) == open.id)
        #expect(NoteIndexItem.noteID(from: item.id, paths: AppPaths(root: tmp.paths.root.appending(path: "other"))) == nil)

        let searchable = item.searchableItem(lifetime: 3600)
        #expect(searchable.uniqueIdentifier == item.id)
        #expect(searchable.domainIdentifier == item.libraryID)
        #expect(searchable.attributeSet.title == "Open")
        #expect(abs(searchable.expirationDate.timeIntervalSinceNow - 3600) < 60)
    }
}
