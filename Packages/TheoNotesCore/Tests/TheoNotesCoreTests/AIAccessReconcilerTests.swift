// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation
import GRDB
import Testing
@testable import TheoNotesCore

/// A made-up library in a temporary folder, the way a device holds one.
struct AIAccessDevice {
    let tmp: TempPaths
    let db: AppDatabase
    let store: NoteStore
    let keys: AIAccessKeys
    let reconciler: AIAccessReconciler

    init(server: FakeAIAccessServer, seed: SymmetricKey = AIAccessKeysTests.seed, epoch: Int = 1,
         beforeCall: (@Sendable (String) async -> Void)? = nil) throws {
        tmp = try TempPaths()
        db = try AppDatabase.inMemory()
        store = NoteStore(db: db, notifier: nil, paths: tmp.paths)
        keys = AIAccessKeys(seed: seed)
        reconciler = AIAccessReconciler(db: db, keys: keys, epoch: epoch,
                                        transport: FakeAIAccessTransport(server: server, beforeCall: beforeCall))
    }

    @discardableResult func note(_ text: String) throws -> Note { try store.create(text: text, now: Date(timeIntervalSince1970: 1_800_000_000)) }
    func lock(_ id: String) throws { try db.pool.write { try $0.execute(sql: "UPDATE note SET isLocked = 1 WHERE id = ?", arguments: [id]) } }
    func known() throws -> Set<String> { Set(try db.pool.read { try String.fetchAll($0, sql: "SELECT id FROM ai_copy_known") }) }
    func markDeleted(_ id: String) throws { try db.pool.write { try $0.execute(sql: "UPDATE note SET deletedAt = ? WHERE id = ?", arguments: [Date(), id]) } }
    func forget(_ id: String) throws { try db.pool.write { try $0.execute(sql: "DELETE FROM note WHERE id = ?", arguments: [id]) } }
}

@Suite struct AIAccessReconcilerTests {
    static let everything = AIAccessScope(allNotes: true, onlyTags: [], excludeTags: [])
    static let alphaOnly = AIAccessScope(allNotes: false, onlyTags: ["alpha"], excludeTags: [])

    func turnOn(_ device: AIAccessDevice, _ scope: AIAccessScope = everything) async throws {
        let result = try await device.reconciler.changeScope(scope, basedOn: 0)
        #expect(result == .saved(version: 1))
    }

    @Test func firstRunUploadsEveryNoteInScope() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server)
        try await turnOn(mac)
        try mac.note("# One\nbody #alpha"); try mac.note("# Two\nbody")
        let report = try await mac.reconciler.run()
        #expect(report.uploaded == 2 && report.deleted == 0 && report.skipped == nil)
        #expect(await server.listVersions().notes.count == 2)
    }

    @Test func aRunWithoutUploadsStillTakesLockedTrashedAndOutOfScopeNotesOutOfTheCopy() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server)
        try await turnOn(mac)
        let locked = try mac.note("# Locked\nbody"), keep = try mac.note("# Keep\nbody")
        _ = try await mac.reconciler.run()
        try mac.lock(locked.id)
        let fresh = try mac.note("# Fresh\nbody")
        let report = try await mac.reconciler.run(uploads: false)
        let ids = Set(await server.listVersions().notes.keys)
        #expect(report.uploaded == 0 && report.deleted == 1)
        #expect(ids == [keep.id])
        #expect(!ids.contains(fresh.id))
    }

    @Test func secondRunWithNoEditsUploadsNothingAndAnEditUploadsOnce() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server)
        try await turnOn(mac)
        let n = try mac.note("# One\nbody")
        _ = try await mac.reconciler.run()
        let again = try await mac.reconciler.run()
        #expect(again.uploaded == 0 && again.unchanged == 1)
        _ = try mac.store.updateText(id: n.id, text: "# One\nedited", expectedRevision: n.revision, now: Date(timeIntervalSince1970: 1_800_000_100))
        let edited = try await mac.reconciler.run()
        #expect(edited.uploaded == 1)
        #expect(try await mac.reconciler.run().uploaded == 0)
    }

    @Test func twoDevicesWithOneSharedScopeNeverShrinkTheCopy() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server), phone = try AIAccessDevice(server: server)
        try await turnOn(mac)
        try mac.note("# Mac note\nx"); try phone.note("# Phone note\ny")
        for _ in 0..<5 {
            _ = try await mac.reconciler.run()
            _ = try await phone.reconciler.run()
            #expect(await server.listVersions().notes.count == 2)
        }
    }

    @Test func aStaleScopeIsRefusedAndTheRunRestartsWithTheNewScope() async throws {
        let server = FakeAIAccessServer()
        let phone = try AIAccessDevice(server: server)
        let phoneReconciler = phone.reconciler
        // The Mac reads scope version 1 (everything), then the iPhone narrows it before the Mac uploads.
        let flag = OnceFlag()
        let mac = try AIAccessDevice(server: server) { call in
            if call == "versions", await flag.takeOnce() {
                _ = try? await phoneReconciler.changeScope(Self.alphaOnly, basedOn: 1)
            }
        }
        try await turnOn(phone)
        try mac.note("# Keep\n#alpha"); try mac.note("# Drop\nnot tagged")
        let report = try await mac.reconciler.run()
        #expect(report.skipped == nil)
        let versions = await server.listVersions()
        #expect(versions.scopeVersion == 2)
        #expect(versions.notes.count == 1, "only the in-scope note under the new scope")
    }

    @Test func aRunWithAStaleScopeDeletesNothing() async throws {
        let server = FakeAIAccessServer()
        let phone = try AIAccessDevice(server: server)
        let phoneReconciler = phone.reconciler
        let flag = OnceFlag()
        // Under alpha-only the plain note is out of scope, so the Mac wants to delete it; before that
        // delete the iPhone widens the scope to everything again.
        let mac = try AIAccessDevice(server: server) { call in
            if call == "delete", await flag.takeOnce() { _ = try? await phoneReconciler.changeScope(Self.everything, basedOn: 1) }
        }
        try await turnOn(phone, Self.alphaOnly)
        let plain = try mac.note("# Plain\nnot tagged")
        await server.plantNote(id: plain.id)
        let report = try await mac.reconciler.run()
        #expect(report.skipped == nil)
        #expect(await server.deleteCountValue == 0, "the refused delete changed nothing")
        #expect(await server.listVersions().notes[plain.id] != nil, "kept: the new scope includes it")
    }

    @Test func concurrentScopeEditsGiveTheSecondOneAConflict() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server), phone = try AIAccessDevice(server: server)
        try await turnOn(mac)
        #expect(try await phone.reconciler.changeScope(Self.alphaOnly, basedOn: 1) == .saved(version: 2))
        let second = try await mac.reconciler.changeScope(AIAccessScope(allNotes: false, onlyTags: ["beta"], excludeTags: []), basedOn: 1)
        #expect(second == .conflict(current: Self.alphaOnly, version: 2))
        #expect(try await server.readScope()?.version == 2)
    }

    @Test(arguments: ["noRow", "wrongKey", "epoch", "network"])
    func anUnreadableScopeDoesNothing(_ cause: String) async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server)
        try await turnOn(mac)
        try mac.note("# One\nx")
        _ = try await mac.reconciler.run()
        await server.plantNote(id: "someone-else")
        let before = await server.listVersions().notes
        var device = mac
        switch cause {
        case "noRow": await server.dropScope()
        case "wrongKey": device = try AIAccessDevice(server: server, seed: SymmetricKey(data: Data(repeating: 7, count: 32)))
        case "epoch": device = try AIAccessDevice(server: server, epoch: 2)
        default: await server.failScopeRead()
        }
        try device.note("# Added later\ny")
        let report = try await device.reconciler.run()
        #expect(report.skipped != nil && report.uploaded == 0 && report.deleted == 0)
        #expect(await server.listVersions().notes == before)
    }

    @Test func aCopyIdThisDeviceDoesNotKnowStaysInTheCopy() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server)
        try await turnOn(mac)
        await server.plantNote(id: "from-another-device")
        try mac.note("# Mine\nx")
        let report = try await mac.reconciler.run()
        #expect(report.deleted == 0)
        #expect(await server.listVersions().notes["from-another-device"] != nil)
    }

    @Test func aNoteThatLeavesTheScopeIsRemovedFromTheCopy() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server)
        try await turnOn(mac, Self.alphaOnly)
        let tagRemoved = try mac.note("# A\n#alpha"), locked = try mac.note("# B\n#alpha"), trashed = try mac.note("# C\n#alpha"), gone = try mac.note("# D\n#alpha")
        _ = try await mac.reconciler.run()
        #expect(await server.listVersions().notes.count == 4)
        _ = try mac.store.updateText(id: tagRemoved.id, text: "# A\nno tag", expectedRevision: tagRemoved.revision, now: .now)
        try mac.lock(locked.id)
        try mac.store.trash([trashed.id])
        try mac.forget(gone.id)
        let report = try await mac.reconciler.run()
        #expect(report.deleted == 4)
        #expect(await server.listVersions().notes.isEmpty)
    }

    @Test func aNoteMarkedDeletedLocallyIsRemovedFromTheCopyEvenIfThisDeviceNeverUploadedIt() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server)
        try await turnOn(mac)
        let n = try mac.note("# Gone\nbody")
        await server.plantNote(id: n.id)   // another device uploaded it; this device never did
        try mac.markDeleted(n.id)
        let report = try await mac.reconciler.run()
        #expect(report.deleted == 1)
        #expect(await server.listVersions().notes[n.id] == nil)
    }

    @Test func notesUploadedBeforeAFailedUploadAreRememberedAndLaterDeleted() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server)
        try await turnOn(mac)
        let first = try mac.note("# One\nx"); try mac.note("# Two\nx"); try mac.note("# Three\nx")
        await server.failPuts(after: 1)
        await #expect(throws: AIAccessTransportError.network) { _ = try await mac.reconciler.run() }
        let stored = Set(await server.listVersions().notes.keys)
        #expect(stored.count == 1)
        #expect(try mac.known() == stored, "what reached the service is remembered although the run failed")
        await server.failPuts(after: nil)
        try mac.forget(stored.first ?? first.id)   // the user deletes that note afterwards
        _ = try await mac.reconciler.run()
        #expect(await server.listVersions().notes[stored.first ?? ""] == nil, "its copy is removed, not left readable")
    }

    @Test func lockedNotesNeverUploadEvenWithAllNotes() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server)
        try await turnOn(mac)
        let secret = try mac.note("# Secret\nx")
        try mac.lock(secret.id)
        try mac.note("# Open\ny")
        _ = try await mac.reconciler.run()
        #expect(await server.listVersions().notes.keys.contains(secret.id) == false)
        #expect(await server.listVersions().notes.count == 1)
    }

    @Test func aCopyOverTheCapEndsTheRunWithNoPartialDeletes() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server)
        try await turnOn(mac, Self.alphaOnly)
        let old = try mac.note("# Old\n#alpha")
        _ = try await mac.reconciler.run()
        _ = try mac.store.updateText(id: old.id, text: "# Old\nno tag now", expectedRevision: old.revision, now: .now)
        try mac.note("# Big\n#alpha")
        await server.setCap(100)
        let report = try await mac.reconciler.run()
        #expect(report.tooLarge)
        #expect(report.deleted == 0)
        #expect(await server.deleteCountValue == 0)
    }

    @Test func theCopyIsCappedAtTenThousandNotesAndTwentyMegabytes() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server)
        try await turnOn(mac)
        await server.setMaxNotes(1)
        try mac.note("# One\nx"); try mac.note("# Two\ny")
        let report = try await mac.reconciler.run()
        #expect(report.tooLarge)
        #expect(await server.deleteCountValue == 0)
        #expect(await server.listVersions().notes.count == 1)
    }

    @Test func aNoteTheServiceRefusesDoesNotBlockTheOthers() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server)
        try await turnOn(mac)
        try mac.note("# Fine\nx")
        let report = try await mac.reconciler.run()
        #expect(report.uploaded == 1 && !report.tooLarge)
    }

    @Test func theKnownListGrowsWithMatchedNotes() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server)
        try await turnOn(mac)
        let n = try mac.note("# One\nx")
        _ = try await mac.reconciler.run()
        #expect(try mac.known() == [n.id])
    }
}

actor OnceFlag {
    private var used = false
    func takeOnce() -> Bool { defer { used = true }; return !used }
}

extension FakeAIAccessServer {
    var deleteCountValue: Int { deleteCount }

    /// A tag of several words, typed the way the settings field splits it, keeps its notes out of the copy (also in other
    /// letter case and as the parent of a nested tag), and a tag with one of its words is not excluded.
    @Test func anExcludedTagOfSeveralWordsKeepsItsNotesOutOfTheUploadedCopy() async throws {
        let server = FakeAIAccessServer()
        let mac = try AIAccessDevice(server: server)
        let secret = try mac.note("# Secret\nbody #my private#")
        let nested = try mac.note("# Nested\nbody #my private/deep thought#")
        let loud = try mac.note("# Loud\nbody #My PRIVATE#")
        let single = try mac.note("# Single\nbody #my")
        let other = try mac.note("# Other\nbody #private")
        let plain = try mac.note("# Plain\nbody")
        let typed = AIAccessSettingsModel.tags(from: "my private")
        #expect(typed == ["my private"])
        _ = try await mac.reconciler.changeScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: typed), basedOn: 0)
        _ = try await mac.reconciler.run()
        let uploaded = Set(await server.listVersions().notes.keys)
        #expect(uploaded == [single.id, other.id, plain.id])
        #expect(!uploaded.contains(secret.id) && !uploaded.contains(nested.id) && !uploaded.contains(loud.id))
    }
}
