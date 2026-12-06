// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import Testing

@testable import TheoNotesCore

@Suite struct LinkPreviewMigrationTests {
    @Test func lockingANoteForgetsOnlyThePreviewsOfItsLinks() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "link-preview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root)
        try paths.createDirectories()
        let database = try AppDatabase(path: paths.database)
        let store = NoteStore(db: database, notifier: ChangeNotifier(), paths: paths)
        let note = try store.create(text: "# A\nhttps://example.com/plain and [w](https://example.com/wiki_(x))")
        let other = "https://example.com/other"
        try database.pool.write { db in
            for url in ["https://example.com/plain", "https://example.com/wiki_%28x%29", other] {
                try db.execute(sql: "INSERT INTO link_preview (url, fetched_at, status) VALUES (?, ?, 'ok')", arguments: [url, Date.now])
            }
            try db.execute(sql: "UPDATE note SET isLocked = 1, text = '' WHERE id = ?", arguments: [note.id])
        }
        #expect(try database.pool.read { try String.fetchAll($0, sql: "SELECT url FROM link_preview") } == [other])
    }
}
