// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import Testing
@testable import TheoNotesCore

/// A person who lost the note password can still turn iCloud sync on: delete the locked notes for good, empty Trash, delete the
/// password, switch sync on. No password is asked, and no plain note of either device is lost.
@Suite struct CloudForgottenPasswordTests {
    private func seed(_ d: CoordDevice, _ tag: String, password: String) throws {
        let locked = try d.noteStore.create(text: "# Locked\(tag)\nsecret\n")
        _ = try d.noteStore.create(text: "# Plain\(tag)\nbody\n")
        let trashed = try d.noteStore.create(text: "# Trash\(tag)\nbody\n")
        try d.noteStore.trash([trashed.id])
        try NotePrivacy(store: d.noteStore).setPassword(password).lock(noteId: locked.id)
    }

    /// The steps the person takes on the device that forgot: locked notes and Trash gone for good, then the password.
    private func forgetPassword(on d: CoordDevice) throws {
        let ids = try d.database.pool.read { try String.fetchAll($0, sql: "SELECT id FROM note WHERE isLocked=1 OR location='trash'") }
        try d.noteStore.deletePermanently(ids)
        try NotePrivacy(store: d.noteStore).deletePassword()
    }

    private func plain(_ d: CoordDevice) throws -> [String] { try d.visibleTitles().filter { $0.hasPrefix("Plain") } }

    @Test func aDeviceWithItsOwnForgottenPasswordJoinsAnICloudThatHoldsAnotherLockedNote() async throws {
        try await withCoordWorld(2) { world in
            let a = world.devices[0], b = world.devices[1]
            try seed(a, "A", password: "pwA"); try seed(b, "B", password: "pwB")
            _ = try await a.enable(notePassword: "pwA")
            try forgetPassword(on: b)
            #expect(try await b.enable() == .upToDate(lastSync: b.clockValue.value), "no note password is asked")
            try await world.converge()
            #expect(try plain(a) == ["PlainA", "PlainB"] && plain(b) == ["PlainA", "PlainB"])
            #expect(try a.count("note WHERE isLocked=1") == 1, "the Mac's locked note stays locked")
        }
    }

    @Test func theSameWhenTheOtherDeviceDeletedItsLockedNoteForGoodFirst() async throws {
        try await withCoordWorld(2) { world in
            let a = world.devices[0], b = world.devices[1]
            try seed(a, "A", password: "pwA"); try seed(b, "B", password: "pwB")
            _ = try await a.enable(notePassword: "pwA")
            try a.hardDelete(try #require(try a.string("SELECT id FROM note WHERE isLocked=1")))
            _ = try await a.coordinator.syncNow(notePassword: "pwA")
            try forgetPassword(on: b)
            #expect(try await b.enable() == .upToDate(lastSync: b.clockValue.value))
            try await world.converge()
            #expect(try plain(a) == ["PlainA", "PlainB"] && plain(b) == ["PlainA", "PlainB"])
            #expect(try a.count("note WHERE isLocked=1") == 0 && b.count("note WHERE isLocked=1") == 0)
        }
    }

    @Test func theSameWhenTheDeviceWasBoundBeforeAndSyncWasSwitchedOff() async throws {
        try await withCoordWorld(2) { world in
            let a = world.devices[0], b = world.devices[1]
            try seed(a, "A", password: "pwA")
            _ = try await a.enable(notePassword: "pwA")
            _ = try b.noteStore.create(text: "# PlainB\nbody\n")
            _ = try await b.enable()
            try await world.converge()
            await b.coordinator.disable()
            try forgetPassword(on: b)
            #expect(try await b.enable() == .upToDate(lastSync: b.clockValue.value))
            try await world.converge()
            #expect(try plain(a) == ["PlainA", "PlainB"] && plain(b) == ["PlainA", "PlainB"])
            #expect(try a.string("SELECT location FROM note WHERE isLocked=1") == "trash", "the Mac's copy of the deleted locked note is in its Trash")
        }
    }

    /// The reported state: the device synced before, the locked note was edited elsewhere since, and the device then deleted the
    /// locked note and the password. The edited locked note cannot be opened here, and it must not hold back the other notes.
    @Test func aLockedNoteEditedElsewhereDoesNotHoldBackTheFirstSyncAfterThePasswordWasDeleted() async throws {
        try await withCoordWorld(2) { world in
            let mac = world.devices[0], ipad = world.devices[1]
            let locked = try mac.noteStore.create(text: "# Locked\nLOCKEDCANARY-91c2\n")
            _ = try mac.noteStore.create(text: "# PlainMac\nbody\n")
            try NotePrivacy(store: mac.noteStore).setPassword("pw").lock(noteId: locked.id)
            _ = try await mac.enable(notePassword: "pw"); _ = try await ipad.enable()
            try await world.converge()
            await ipad.coordinator.disable()
            let access = try NotePrivacy(store: mac.noteStore).unlock(password: "pw")
            _ = try access.updateText(id: locked.id, text: "# Locked\nLOCKEDCANARY-edited\n", expectedRevision: try #require(try mac.note(locked.id)).revision)
            access.revoke()
            _ = try await mac.coordinator.syncNow(notePassword: "pw")
            _ = try ipad.noteStore.create(text: "# PlainIpad\nbody\n")
            try forgetPassword(on: ipad)
            #expect(try await ipad.enable() == .upToDate(lastSync: ipad.clockValue.value), "no password is asked, the other notes sync")
            try await world.converge()
            #expect(try plain(mac) == ["PlainIpad", "PlainMac"] && plain(ipad) == ["PlainIpad", "PlainMac"], "the iPad's new note reached the Mac")
            #expect(try mac.count("note WHERE isLocked=1") == 1, "nothing was deleted on the Mac")
            let hits = try await plaintextHits(in: world.cloud, canaries: ["LOCKEDCANARY-91c2", "LOCKEDCANARY-edited"])
            #expect(hits.isEmpty)
        }
    }

    /// Delete the app and install it again: a fresh library with no password joins an iCloud that holds a locked note.
    @Test func aFreshInstallJoinsAnICloudWithALockedNoteWithoutAskingForAPassword() async throws {
        try await withCoordWorld(2) { world in
            let mac = world.devices[0], fresh = world.devices[1]
            try seed(mac, "A", password: "pwA")
            _ = try await mac.enable(notePassword: "pwA")
            #expect(try await fresh.enable() == .upToDate(lastSync: fresh.clockValue.value), "no password is asked")
            try await world.converge()
            #expect(try plain(fresh) == ["PlainA"], "the plain notes arrived")
            #expect(try fresh.count("note WHERE isLocked=1") == 1, "the locked note arrived, closed")
        }
    }
}
