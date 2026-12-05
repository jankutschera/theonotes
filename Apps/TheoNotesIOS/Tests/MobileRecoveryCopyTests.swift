// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import Testing
import TheoNotesCore
@testable import BaerchenIOS

@MainActor @Suite struct MobileRecoveryCopyTests {
    /// G29 (N6): the orphan gate's save and the later journal pass keep one recovery copy.
    @Test func orphanGateAndJournalPassMakeOneCopy() async throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let library = try MobileLibrary(paths: paths)
        defer { try? library.close() }
        let note = try library.store.create(text: "Original")
        let session = try library.session(for: note.id)
        for (index, insert) in ["!", "?"].enumerated() {
            let change = ChangeSet(sections: [.retain(8 + index), .replace(deleteLength: 0, insert: insert)])
            #expect(session.apply(txId: "\(index)", baseRevision: index, changeSet: change, origin: nil) == .acked(revision: index + 1))
        }
        let id = note.id
        try await library.database.pool.writeWithoutTransaction { try $0.execute(sql: "DELETE FROM note WHERE id=?", arguments: [id]) }
        try library.requireNoOrphanSessionsBeforeEviction()
        try session.invalidate()
        _ = try JournalRecoveryCoordinator.recover(store: library.store, access: nil, liveSessionIDs: [], dirtyLiveSessionIDs: [])
        #expect(try library.store.allNotes().filter { $0.text.hasPrefix("Original") }.map(\.text) == ["Original!?"])
    }
}
