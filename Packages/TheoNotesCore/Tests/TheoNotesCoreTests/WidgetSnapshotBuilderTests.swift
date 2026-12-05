// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

@Suite struct WidgetSnapshotBuilderTests {
    @Test func publicationShowsReadableNotesAndNothingWhileAppLockIsOn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root)
        try paths.createDirectories()
        let database = try AppDatabase(path: paths.database)
        let store = NoteStore(db: database, notifier: nil, paths: paths)
        let inbox = try store.create(text: "# Inbox note\n\nVisible line")
        let tagged = try store.create(text: "# Tagged\n\n#work")
        let trashed = try store.create(text: "# Gone\n\nSecret line")
        try store.recordOpened(noteId: tagged.id)

        let snapshot = try WidgetSnapshotBuilder.make(store: store, database: database, paths: paths, appLockEnabled: false)
        #expect(snapshot.inbox.map(\.id).contains(inbox.id))
        #expect(snapshot.tags.first { $0.id == "work" }?.notes.map(\.id) == [tagged.id])
        #expect(snapshot.lastOpened?.id == tagged.id)
        #expect(snapshot.libraryID == WidgetSnapshotBuilder.libraryID(for: paths))
        #expect(try WidgetSnapshotBuilder.isStillEligible(snapshot, database: database))

        try store.trash([trashed.id])
        #expect(try !WidgetSnapshotBuilder.isStillEligible(snapshot, database: database))

        let locked = try WidgetSnapshotBuilder.make(store: store, database: database, paths: paths, appLockEnabled: true)
        #expect(locked.redacted)
        #expect(!String(decoding: try locked.encoded(), as: UTF8.self).contains("Visible line"))
    }
}
