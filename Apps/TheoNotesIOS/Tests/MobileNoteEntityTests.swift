// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppIntents
import TheoNotesCore
import Foundation
import GRDB
import Testing
@testable import BaerchenIOS

/// The note the system knows as being on screen (U4).
@Suite @MainActor struct MobileNoteEntityTests {
    @Test func onlyAReadableNoteIsNamedToTheSystem() throws {
        let library = try MobileLibrary(paths: AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("entity-" + UUID().uuidString)))
        defer {
            try? library.close()
            try? FileManager.default.removeItem(at: library.paths.root)
        }
        let service = MobileShortcutService(library: library)
        let note = try service.create(text: "# On screen", title: nil)
        let shown = try #require(service.noteOnScreen(id: note.id))
        let activity = NSUserActivity(activityType: OpenNoteActivity.type)
        OpenNoteActivity.describe(activity, note: shown)
        #expect(activity.title == "On screen")
        #expect(activity.appEntityIdentifier == EntityIdentifier(for: ShortcutNote(shown)))
        #expect(!activity.isEligibleForSearch)
        try library.database.pool.write { try $0.execute(sql: "UPDATE note SET isLocked=1, text='' WHERE id=?", arguments: [note.id]) }
        #expect(service.noteOnScreen(id: note.id) == nil)
    }
}
