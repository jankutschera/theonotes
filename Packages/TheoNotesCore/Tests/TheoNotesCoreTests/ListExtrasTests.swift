// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

@Suite struct ListExtrasTests {
    let tmp: TempPaths
    let db: AppDatabase
    let store: NoteStore
    let settings: Settings
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        tmp = try TempPaths()
        db = try AppDatabase.inMemory()
        store = NoteStore(db: db, notifier: nil, paths: tmp.paths)
        settings = Settings(db: db)
    }

    private func snapshot(_ scope: SidebarScope) throws -> LibrarySnapshot {
        try db.pool.read { try LibraryQueries.snapshot(scope: scope, now: t0, calendar: .current, db: $0) }
    }

    @Test func bothSettingsAreOffByDefault() throws {
        #expect(!settings.hideSubtagNotes)
        #expect(!settings.hideAttachmentPreviews)
        let state = try settings.snapshot()
        #expect(!state.hideSubtagNotes && !state.hideAttachmentPreviews)
    }

    @Test func hidingSubtagNotesKeepsOnlyNotesTaggedWithTheTagItself() throws {
        let direct = try store.create(text: "Direct #work", now: t0)
        let nested = try store.create(text: "Nested #work/sub", now: t0)
        let both = try store.create(text: "Both #work #work/sub", now: t0)
        #expect(Set(try snapshot(.tag("work")).items.map(\.id)) == [direct.id, nested.id, both.id])
        settings.hideSubtagNotes = true
        let hidden = try snapshot(.tag("work"))
        #expect(Set(hidden.items.map(\.id)) == [direct.id, both.id])
        // Only the list narrows: the subtag, the counts and other scopes are unchanged.
        #expect(Set(try snapshot(.tag("work/sub")).items.map(\.id)) == [nested.id, both.id])
        #expect(try snapshot(.notes).items.count == 3)
        #expect(hidden.tagTree.first?.noteCount == 3)
    }

    @Test func hidingAttachmentPreviewsRemovesImageAndMarkerFromListRows() throws {
        _ = try store.create(text: "Pictures\n![](a.png)", now: t0)
        let shown = try #require(try snapshot(.notes).items.first)
        #expect(shown.firstImageFilename == "a.png" && shown.hasAttachments)
        settings.hideAttachmentPreviews = true
        let hidden = try #require(try snapshot(.notes).items.first)
        #expect(hidden.firstImageFilename == nil && !hidden.hasAttachments)
        #expect(hidden == shown.withoutAttachmentPreview)
    }
}
