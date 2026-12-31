// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import Testing
@testable import TheoNotesCore

/// A new device whose first sync meets a file iCloud cannot hand over still becomes a full member: what it writes reaches the other
/// devices, only the note with the file waits, and both libraries are equal once the file is there.
@Suite(.serialized) struct CloudFirstSyncMissingFileTests {
    /// Fails the reads of file parts (never of notes) with the error a test sets.
    final class PartGateway: CloudKitGateway, @unchecked Sendable {
        let inner: CoordGateway
        let failure = LockedBox<CloudSyncError?>(nil)
        let partReads = LockedBox(0)
        nonisolated let events: AsyncStream<CloudGatewayEvent>
        init(_ inner: CoordGateway) { self.inner = inner; events = inner.events }
        func prepare() async throws -> CloudAccountState { try await inner.prepare() }
        func accountState() async -> CloudAccountState { await inner.accountState() }
        func submit(_ saves: [CloudSave]) async throws { try await inner.submit(saves) }
        func fetchChanges(into sink: any CloudChangeSink) async throws { try await inner.fetchChanges(into: sink) }
        func fetch(_ names: [String], keys: [String]?) async throws -> [String: CloudRecord] {
            if names.contains(where: { $0.hasPrefix("b.") }) {
                partReads.update { $0 += 1 }
                if let failure = failure.value { throw failure }
            }
            return try await inner.fetch(names, keys: keys)
        }
        func delete(_ names: [String]) async throws { try await inner.delete(names) }
        func deleteZone() async throws { try await inner.deleteZone() }
        func deleteZone(expecting userHash: String) async throws { try await inner.deleteZone(expecting: userHash) }
    }

    /// Device A: two plain notes and one note per name in `files`, each with a picture of its own, all in iCloud.
    /// Returns the notes with a picture and the cloud's record of each picture's only part.
    static func fill(_ a: CoordDevice, _ cloud: FakeCloudKitAccount, files: [String] = ["Scan"]) async throws -> [(note: String, part: CloudRecord)] {
        for i in 1...2 { _ = try a.noteStore.create(text: "# Plain \(i)\n") }
        _ = try await a.enable()
        try await drain(a)
        var result: [(String, CloudRecord)] = []
        for (index, title) in files.enumerated() {
            let before = Set(await cloud.recordNames)
            let note = try a.noteStore.create(text: "# \(title)\n![](\(title).png)\n")
            _ = try AttachmentStore(paths: a.paths, database: a.db).add(data: Data(repeating: UInt8(7 + index), count: 100_000), filename: "\(title).png", to: note.id)
            try await drain(a)
            let part = try #require(await cloud.recordNames.first { $0.hasPrefix("b.") && !before.contains($0) })
            result.append((note.id, try #require(await cloud.record(named: part))))
        }
        return result
    }

    static func drain(_ device: CoordDevice) async throws {
        while try device.count("ck_inflight") > 0 || device.count("sync_dirty") > 0 { _ = try await device.coordinator.syncNow() }
    }

    /// Cycles as the app's timer runs them, ten minutes apart unless a test says otherwise.
    @discardableResult
    static func cycles(_ device: CoordDevice, _ count: Int, every seconds: TimeInterval = 600) async throws -> CloudSyncState {
        var state = CloudSyncState.off
        for _ in 0..<count {
            device.clockValue.update { $0 += seconds }
            state = try await device.coordinator.syncNow()
        }
        return state
    }

    static func hasFile(_ device: CoordDevice, _ note: String, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: device.paths.attachments.appendingPathComponent(note).appendingPathComponent(name).path)
    }

    /// Both libraries hold the same notes, nothing waits, nothing was copied and no deletion was sent.
    static func expectSame(_ world: CoordWorld, notes: Int, _ comment: Comment = "") async throws {
        try await world.converge()
        let a = world.devices[0], b = world.devices[1]
        #expect(try a.fingerprint() == b.fingerprint(), comment)
        #expect(try a.count("note") == notes && b.count("note") == notes, comment)
        #expect(try a.conflictCopies() == 0 && b.conflictCopies() == 0, comment)
        #expect(try b.count("ck_remote") == 0 && b.count("ck_inflight") == 0 && b.count("sync_dirty") == 0, comment)
        #expect(try a.count("note WHERE location='trash'") == 0, "no deletion arrived")
    }

    @Test func aFileThatIsGoneForGoodDoesNotKeepTheDeviceOutOfTheSync() async throws {
        try await withCoordWorld(2) { world in
            let a = world.devices[0], b = world.devices[1]
            let scan = try #require(try await Self.fill(a, world.cloud).first)
            await world.cloud.removeRecord(scan.part.name)
            try GettingStartedNotes.seedNewLibrary(in: b.noteStore, isNewLibrary: true)

            #expect(try await b.enable() == .syncing, "one failure is not enough")
            #expect(try await Self.cycles(b, 3) == .upToDate(lastSync: b.clockValue.value))

            let written = try b.noteStore.create(text: "# Written on B\n")
            try await Self.cycles(b, 1)
            _ = try await a.coordinator.syncNow()
            #expect(try a.note(written.id) != nil, "what B writes reaches A")
            #expect(try b.note(scan.note) == nil, "the note is not shown without its file")
            #expect(await world.cloud.versionCount(of: "e.note.\(scan.note)") == 1, "the note in iCloud is as A left it")
            #expect(try b.count("note") == 3 && a.count("note") == 4, "the starter notes of B are gone and were not sent")

            await world.cloud.putBack(scan.part)
            try await Self.cycles(b, 1, every: 7200)
            #expect(Self.hasFile(b, scan.note, "Scan.png"))
            try await Self.expectSame(world, notes: 4)
            #expect(await world.cloud.versionCount(of: "e.note.\(scan.note)") == 1)
        }
    }
}
