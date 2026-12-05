// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

@MainActor @Suite struct RecoveryCopyDuplicateTests {
    /// G29: the session save (whatever revision the caller counts in) and the later journal pass
    /// save the same unsaved text of a deleted note once.
    @Test(arguments: [2, 7])
    func sessionSaveAndJournalPassMakeOneCopy(callerRevision: Int) throws {
        let library = try PrivacyTestLibrary(); defer { library.cleanup() }
        let note = try library.store.create(text: "Original")
        let holder = try NoteSession(noteId: note.id, store: library.store, journalDirectory: library.paths.journal, commitDelay: .seconds(60))
        for (index, insert) in ["!", "?"].enumerated() {
            let change = ChangeSet(sections: [.retain(8 + index), .replace(deleteLength: 0, insert: insert)])
            #expect(holder.apply(txId: "\(index)", baseRevision: index, changeSet: change, origin: nil) == .acked(revision: index + 1))
        }
        try library.db.pool.write { try $0.execute(sql: "DELETE FROM note WHERE id=?", arguments: [note.id]) }
        _ = try holder.preserveBrowserRecoveryResult(text: holder.text, baseRevision: callerRevision)
        try holder.invalidate()
        _ = try JournalRecoveryCoordinator.recover(store: library.store, access: nil, liveSessionIDs: [], dirtyLiveSessionIDs: [])
        #expect(try library.store.allNotes().map(\.text) == ["Original!?"])
    }
}
