// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
import GRDB
@testable import TheoNotesCore

@Suite struct NoteMergeTests {
    let tmp: TempPaths
    let db: AppDatabase
    let store: NoteStore
    let attachments: AttachmentStore
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let t1 = Date(timeIntervalSince1970: 1_800_000_100)

    init() throws {
        tmp = try TempPaths()
        db = try AppDatabase.inMemory()
        store = NoteStore(db: db, notifier: nil, paths: tmp.paths)
        attachments = AttachmentStore(paths: tmp.paths, database: db)
    }

    private func reload(_ id: String) throws -> Note? { try store.note(id: id) }

    @Test func textFollowsTheGivenOrderAndTagsAreUnited() throws {
        let a = try store.create(text: "Alpha\none #work\n\n", now: t0)
        let b = try store.create(text: "Beta\ntwo #home", now: t0)
        let result = try store.merge([b.id, a.id], now: t1)
        let merged = try #require(try reload(result.mergedID))
        #expect(merged.text == "Beta\ntwo #home\n\nAlpha\none #work")
        #expect(merged.location == .notes)
        #expect(merged.createdAt == t1)
        #expect(NoteParser.metadata(for: merged.text).tags == ["home", "work"])
    }

    @Test func emptyNotesAddNothing() throws {
        let a = try store.create(text: "A", now: t0)
        let empty = try store.create(text: "\n", now: t0)
        let b = try store.create(text: "\u{FEFF}B", now: t0)
        let result = try store.merge([a.id, empty.id, b.id], now: t1)
        #expect(try reload(result.mergedID)?.text == "A\n\nB")
    }

    @Test func originalsGoToTheTrashUnchanged() throws {
        let a = try store.create(text: "A", now: t0)
        let b = try store.create(text: "B", now: t0)
        _ = try store.merge([a.id, b.id], now: t1)
        for note in [a, b] {
            let after = try #require(try reload(note.id))
            #expect(after.location == .trash)
            #expect(after.text == note.text)
            #expect(after.modifiedAt == note.modifiedAt)
        }
    }

    @Test func attachmentsAreCopiedAndClashingNamesRenamed() throws {
        let a = try store.create(text: "A", now: t0)
        let b = try store.create(text: "B", now: t0)
        _ = try attachments.add(data: Data("one".utf8), filename: "pic.png", to: a.id)
        _ = try attachments.add(data: Data("two".utf8), filename: "pic.png", to: b.id)
        _ = try store.updateText(id: a.id, text: "A\n![](pic.png)", expectedRevision: a.revision, now: t0)
        _ = try store.updateText(id: b.id, text: "B\n![](pic.png) and ![](pic.png)", expectedRevision: b.revision, now: t0)
        let result = try store.merge([a.id, b.id], now: t1)
        let merged = try #require(try reload(result.mergedID))
        #expect(merged.text == "A\n![](pic.png)\n\nB\n![](pic%202.png) and ![](pic%202.png)")
        let first = try #require(attachments.url(for: "pic.png", noteId: merged.id))
        let second = try #require(attachments.url(for: "pic 2.png", noteId: merged.id))
        #expect(try Data(contentsOf: first) == Data("one".utf8))
        #expect(try Data(contentsOf: second) == Data("two".utf8))
        // The originals keep their files.
        #expect(attachments.url(for: "pic.png", noteId: b.id) != nil)
    }

    /// A link whose file is missing must not start showing another note's file of the same name.
    @Test(arguments: [false, true]) func aMissingFileKeepsItsNameToItself(missingFirst: Bool) throws {
        let a = try store.create(text: "A\n![](pic.png)", now: t0)
        let b = try store.create(text: "B", now: t0)
        _ = try attachments.add(data: Data("two".utf8), filename: "pic.png", to: b.id)
        _ = try store.updateText(id: b.id, text: "B\n![](pic.png)", expectedRevision: b.revision, now: t0)
        let result = try store.merge(missingFirst ? [a.id, b.id] : [b.id, a.id], now: t1)
        let merged = try #require(try reload(result.mergedID))
        let parts = ["A\n![](pic.png)", "B\n![](pic%202.png)"]
        #expect(merged.text == (missingFirst ? parts : parts.reversed()).joined(separator: "\n\n"))
        #expect(attachments.url(for: "pic.png", noteId: merged.id) == nil)
        #expect(attachments.url(for: "pic 2.png", noteId: merged.id) != nil)
    }

    @Test func pinsCarryOverAndAnAllArchivedMergeStaysArchived() throws {
        let a = try store.create(text: "A #work", now: t0)
        let b = try store.create(text: "B", now: t0)
        try store.setPins([a.id], pinned: true, inTags: ["work"], global: true)
        let pinned = try store.merge([a.id, b.id], now: t1)
        #expect(try reload(pinned.mergedID)?.isPinnedGlobal == true)
        #expect(try store.tagPins(noteId: pinned.mergedID) == ["work"])

        let c = try store.create(text: "C", now: t0)
        let d = try store.create(text: "D", now: t0)
        try store.archive([c.id, d.id], now: t0)
        let archived = try store.merge([c.id, d.id], now: t1)
        #expect(try reload(archived.mergedID)?.location == .archive)
    }

    @Test func refusesLockedTrashedAndSingleNotesWithoutChangingAnything() throws {
        let a = try store.create(text: "A", now: t0)
        let b = try store.create(text: "B", now: t0)
        let c = try store.create(text: "C", now: t0)
        try db.pool.write { try $0.execute(sql: "UPDATE note SET isLocked = 1 WHERE id = ?", arguments: [b.id]) }
        try store.trash([c.id], now: t0)
        #expect(throws: StoreError.noteLocked(id: b.id)) { try store.merge([a.id, b.id], now: t1) }
        #expect(throws: NoteMergeError.noteInTrash(id: c.id)) { try store.merge([a.id, c.id], now: t1) }
        #expect(throws: NoteMergeError.needsTwoNotes) { try store.merge([a.id, a.id], now: t1) }
        #expect(throws: StoreError.noteNotFound(id: "missing")) { try store.merge([a.id, "missing"], now: t1) }
        #expect(try reload(a.id)?.location == .notes)
        #expect(Set(try store.allNotes().map(\.id)) == [a.id, b.id])
    }

    @Test func undoRestoresTheOriginalsAndRemovesTheMergedNote() throws {
        let a = try store.create(text: "A", now: t0)
        let b = try store.create(text: "B", now: t0)
        try store.archive([b.id], now: t0)
        let result = try store.merge([a.id, b.id], now: t1)
        try store.undoMerge(result, now: t1)
        #expect(try reload(a.id)?.location == .notes)
        #expect(try reload(a.id)?.trashedAt == nil)
        #expect(try reload(b.id)?.location == .archive)
        #expect(try reload(b.id)?.archivedAt == t0)
        #expect(try reload(result.mergedID) == nil)
    }

    @Test func undoKeepsAnEditedMergedNoteInTheTrash() throws {
        let a = try store.create(text: "A", now: t0)
        let b = try store.create(text: "B", now: t0)
        let result = try store.merge([a.id, b.id], now: t1)
        let merged = try #require(try reload(result.mergedID))
        _ = try store.updateText(id: merged.id, text: "edited", expectedRevision: merged.revision, now: t1)
        try store.undoMerge(result, now: t1)
        #expect(try reload(a.id)?.location == .notes)
        #expect(try reload(result.mergedID)?.location == .trash)
        #expect(try reload(result.mergedID)?.text == "edited")
    }

    @Test func undoKeepsTheMergedNoteWhenAnOriginalIsGone() throws {
        let a = try store.create(text: "A", now: t0)
        let b = try store.create(text: "B", now: t0)
        let result = try store.merge([a.id, b.id], now: t1)
        try store.deletePermanently([b.id])
        try store.undoMerge(result, now: t1)
        #expect(try reload(a.id)?.location == .notes)
        #expect(try reload(result.mergedID)?.location == .trash)
    }
}
