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
        /// Only reads that name this part fail; nil means every part.
        let failingPart = LockedBox<String?>(nil)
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
                if let failure = failure.value, failingPart.value.map(names.contains) ?? true { throw failure }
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
            #expect(await b.coordinator.waitingNotes.isEmpty)
            #expect(try await Self.cycles(b, 3) == .upToDate(lastSync: b.clockValue.value))
            #expect(await b.coordinator.waitingNotes == [CloudWaitingNote(id: scan.note, title: "Scan")])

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
            #expect(await b.coordinator.waitingNotes.isEmpty)
            try await Self.expectSame(world, notes: 4)
            #expect(await world.cloud.versionCount(of: "e.note.\(scan.note)") == 1)
        }
    }

    // MARK: what counts as "cannot be fetched"

    @Test func aFileThatIsOnlyLateChangesNothing() async throws {
        try await withCoordWorld(2) { world in
            let b = world.devices[1]
            let scan = try #require(try await Self.fill(world.devices[0], world.cloud).first)
            await world.cloud.removeRecord(scan.part.name)
            #expect(try await b.enable() == .syncing)
            #expect(try await Self.cycles(b, 1) == .syncing, "two failures")
            #expect(try b.store.isUploadEnabled() == false)
            await world.cloud.putBack(scan.part)
            #expect(try await Self.cycles(b, 1) == .upToDate(lastSync: b.clockValue.value))
            #expect(await b.coordinator.waitingNotes.isEmpty)
            #expect(Self.hasFile(b, scan.note, "Scan.png"))
            try await Self.expectSame(world, notes: 3)
        }
    }

    @Test(arguments: [CloudSyncError.offline, .unauthenticated, .failed(code: "serverRejectedRequest"), .zoneNotFound])
    func aFailureOfTheConnectionNeverCounts(_ failure: CloudSyncError) async throws {
        try await withCoordWorld(2) { world in
            let b = world.devices[1]
            let scan = try #require(try await Self.fill(world.devices[0], world.cloud).first)
            let gateway = PartGateway(b.gateway)
            gateway.failure.update { $0 = failure }
            b.makeCoordinator(gateway: gateway)
            #expect(try await b.enable() == .syncing)
            #expect(try await Self.cycles(b, 12) == .syncing)
            #expect(try b.store.isUploadEnabled() == false && b.gateway.saves.isEmpty)
            #expect(await b.coordinator.waitingNotes.isEmpty)
            #expect(await b.coordinator.retry == .after(5), "a connection comes back without notice: no growing pause")
            gateway.failure.update { $0 = nil }
            #expect(try await Self.cycles(b, 1) == .upToDate(lastSync: b.clockValue.value))
            #expect(Self.hasFile(b, scan.note, "Scan.png"))
            try await Self.expectSame(world, notes: 3)
        }
    }

    @Test func aDeviceThatGoesOfflineAfterTwoFailuresDoesNotReachTheThird() async throws {
        try await withCoordWorld(2) { world in
            let b = world.devices[1]
            let scan = try #require(try await Self.fill(world.devices[0], world.cloud).first)
            await world.cloud.removeRecord(scan.part.name)
            let gateway = FlakyGateway(b.gateway)
            b.makeCoordinator(gateway: gateway)
            _ = try await b.enable()
            try await Self.cycles(b, 1)
            gateway.isOffline = true
            guard case .offline = try await Self.cycles(b, 5) else { Issue.record("offline expected"); return }
            #expect(try b.store.isUploadEnabled() == false)
            gateway.isOffline = false
            #expect(try await Self.cycles(b, 1) == .upToDate(lastSync: b.clockValue.value), "the third answer")
        }
    }

    @Test func theFileIsAskedForWithGrowingPauses() async throws {
        try await withCoordWorld(2) { world in
            let b = world.devices[1]
            let scan = try #require(try await Self.fill(world.devices[0], world.cloud).first)
            await world.cloud.removeRecord(scan.part.name)
            let gateway = PartGateway(b.gateway)
            b.makeCoordinator(gateway: gateway)
            _ = try await b.enable()
            #expect(gateway.partReads.value == 1, "one attempt per cycle, however many passes it makes")
            // One cycle a second for ten minutes: attempts at 5, 15, 35, 75, 155 and 315 seconds.
            try await Self.cycles(b, 600, every: 1)
            #expect(gateway.partReads.value == 7)
            #expect(await b.coordinator.retry == .after(35))
            await b.coordinator.tryWaitingFilesNow()
            try await Self.cycles(b, 1, every: 1)
            #expect(gateway.partReads.value == 8, "Sync now asks at once")
            // A month later it still asks, once an hour.
            try await Self.cycles(b, 10, every: 86_400)
            let before = gateway.partReads.value
            try await Self.cycles(b, 6, every: 1_200)
            #expect(gateway.partReads.value == before + 2)
        }
    }

    // MARK: other ways a file stays away

    @Test func aDamagedFileHoldsBackOnlyItsNote() async throws {
        try await withCoordWorld(2) { world in
            let a = world.devices[0], b = world.devices[1]
            let scan = try #require(try await Self.fill(a, world.cloud).first)
            await world.cloud.corrupt(record: scan.part.name, field: "asset")
            _ = try await b.enable()
            #expect(try await Self.cycles(b, 3) == .upToDate(lastSync: b.clockValue.value))
            #expect(await b.coordinator.waitingNotes.map(\.title) == ["Scan"])
            _ = try b.noteStore.create(text: "# Written on B\n")
            try await Self.cycles(b, 1)
            #expect(try b.note(scan.note) == nil)
            await world.cloud.removeRecord(scan.part.name)
            await world.cloud.putBack(scan.part)
            try await Self.cycles(b, 1, every: 7200)
            #expect(Self.hasFile(b, scan.note, "Scan.png"))
            try await Self.expectSame(world, notes: 4)
        }
    }

    @Test func aDeviceWithoutRoomForTheFileStillSendsItsNotes() async throws {
        try await withCoordWorld(2) { world in
            let b = world.devices[1]
            let scan = try #require(try await Self.fill(world.devices[0], world.cloud).first)
            let free = LockedBox<Int64>(10_000)
            b.blobSettings.freeBytes = { free.value }
            _ = try await b.enable()
            _ = try b.noteStore.create(text: "# Written on B\n")
            #expect(try await Self.cycles(b, 3) == .upToDate(lastSync: b.clockValue.value))
            #expect(await b.coordinator.waitingNotes.map(\.id) == [scan.note])
            free.update { $0 = .max }
            try await Self.cycles(b, 1, every: 7200)
            #expect(Self.hasFile(b, scan.note, "Scan.png"))
            try await Self.expectSame(world, notes: 4)
        }
    }

    @Test func aFullAccountSaysSoAndLosesNothing() async throws {
        try await withCoordWorld(2) { world in
            let b = world.devices[1]
            let scan = try #require(try await Self.fill(world.devices[0], world.cloud).first)
            await world.cloud.removeRecord(scan.part.name)
            _ = try b.noteStore.create(text: "# Written on B\n")
            await world.cloud.setQuota(bytes: 1)
            _ = try await b.enable()
            #expect(try await Self.cycles(b, 3) == .quotaFull)
            #expect(await b.coordinator.waitingNotes.map(\.id) == [scan.note])
            await world.cloud.setQuota(bytes: nil)
            await world.cloud.putBack(scan.part)
            try await Self.cycles(b, 1, every: 7200)
            try await Self.expectSame(world, notes: 4)
        }
    }

    @Test func severalFilesWaitAndArriveOneByOne() async throws {
        try await withCoordWorld(2) { world in
            let b = world.devices[1]
            let files = try await Self.fill(world.devices[0], world.cloud, files: ["Gone", "Damaged", "Fine"])
            await world.cloud.removeRecord(files[0].part.name)
            await world.cloud.corrupt(record: files[1].part.name, field: "asset")
            _ = try await b.enable()
            #expect(try await Self.cycles(b, 3) == .upToDate(lastSync: b.clockValue.value))
            #expect(Set(await b.coordinator.waitingNotes.map(\.title)) == ["Gone", "Damaged"])
            #expect(Self.hasFile(b, files[2].note, "Fine.png"))
            await world.cloud.putBack(files[0].part)
            try await Self.cycles(b, 1, every: 7200)
            #expect(await b.coordinator.waitingNotes.map(\.title) == ["Damaged"])
            await world.cloud.removeRecord(files[1].part.name)
            await world.cloud.putBack(files[1].part)
            try await Self.cycles(b, 1, every: 7200)
            #expect(await b.coordinator.waitingNotes.isEmpty)
            try await Self.expectSame(world, notes: 5)
        }
    }

    @Test func aNoteThatOnlyTheConnectionHoldsBackKeepsTheGateClosed() async throws {
        try await withCoordWorld(2) { world in
            let b = world.devices[1]
            let files = try await Self.fill(world.devices[0], world.cloud, files: ["Gone", "Late"])
            await world.cloud.removeRecord(files[0].part.name)
            let gateway = PartGateway(b.gateway)
            b.makeCoordinator(gateway: gateway)
            gateway.failure.update { $0 = .offline }
            gateway.failingPart.update { $0 = files[1].part.name }
            _ = try await b.enable()
            #expect(try await Self.cycles(b, 6) == .syncing)
            #expect(try b.store.isUploadEnabled() == false && b.gateway.saves.isEmpty)
            #expect(await b.coordinator.waitingNotes.map(\.title) == ["Gone"])
            gateway.failure.update { $0 = nil }
            #expect(try await Self.cycles(b, 1) == .upToDate(lastSync: b.clockValue.value))
            #expect(Self.hasFile(b, files[1].note, "Late.png"))
        }
    }

    // MARK: what must never happen while a note waits

    @Test func startersStayOutWhenEveryNoteInICloudIsWaiting() async throws {
        try await withCoordWorld(2) { world in
            let a = world.devices[0], b = world.devices[1]
            let note = try a.noteStore.create(text: "# Scan\n![](Scan.png)\n")
            _ = try AttachmentStore(paths: a.paths, database: a.db).add(data: Data(repeating: 7, count: 100_000), filename: "Scan.png", to: note.id)
            _ = try await a.enable()
            try await Self.drain(a)
            let name = try #require(await world.cloud.recordNames.first { $0.hasPrefix("b.") })
            let part = try #require(await world.cloud.record(named: name))
            await world.cloud.removeRecord(name)
            try StarterFixtures.seed(b)
            _ = try await b.enable()
            #expect(try await Self.cycles(b, 3) == .upToDate(lastSync: b.clockValue.value))
            #expect(await CloudFirstBindGuardTests.starterVersions(world) == Array(repeating: 0, count: 12))
            await world.cloud.putBack(part)
            try await Self.cycles(b, 1, every: 7200)
            try await Self.expectSame(world, notes: 1)
        }
    }

    @Test func aStarterNoteWithAMissingPictureIsNotReplaced() async throws {
        try await withCoordWorld(2) { world in
            let a = world.devices[0], b = world.devices[1]
            try StarterFixtures.seed(a)
            let id = StarterFixtures.ids[2]
            try a.edit(id, try #require(try a.note(id)).text + "\n![](Mine.png)\n")
            _ = try AttachmentStore(paths: a.paths, database: a.db).add(data: Data(repeating: 7, count: 100_000), filename: "Mine.png", to: id)
            _ = try await a.enable()
            try await Self.drain(a)
            let name = try #require(await world.cloud.recordNames.first { $0.hasPrefix("b.") })
            let part = try #require(await world.cloud.record(named: name))
            await world.cloud.removeRecord(name)
            try StarterFixtures.seed(b)
            _ = try await b.enable()
            #expect(try await Self.cycles(b, 3) == .upToDate(lastSync: b.clockValue.value))
            #expect(await CloudFirstBindGuardTests.starterVersions(world) == Array(repeating: 1, count: 12))
            await world.cloud.putBack(part)
            try await Self.cycles(b, 1, every: 7200)
            try await Self.expectSame(world, notes: 12)
            #expect(try b.note(id)?.text.contains("Mine.png") == true)
        }
    }

    enum Before: CaseIterable { case untouched, edited, deleted, trashed }

    /// B knew the note before: it was off while A added a picture. What B did to its copy meanwhile ends the same way as when the
    /// picture was there all along, and until then nothing about that note leaves B.
    @Test(arguments: Before.allCases) func anOlderCopyOnThisDeviceEndsAsIfTheFileHadNeverBeenAway(_ before: Before) async throws {
        func run(missing: Bool) async throws -> [[String]] {
            let world = try CoordWorld.make(2); defer { world.cleanup() }
            let a = world.devices[0], b = world.devices[1]
            let note = try a.noteStore.create(text: "# Shared\n\nOne\n\nTwo\n")
            _ = try await a.enable()
            _ = try await b.enable()
            try await world.converge()
            await b.coordinator.disable()
            try a.edit(note.id, "# Shared\n\nOne from A\n\nTwo\n\n![](Scan.png)\n")
            _ = try AttachmentStore(paths: a.paths, database: a.db).add(data: Data(repeating: 7, count: 100_000), filename: "Scan.png", to: note.id)
            try await Self.drain(a)
            let versions = await world.cloud.versionCount(of: "e.note.\(note.id)")
            let name = try #require(await world.cloud.recordNames.first { $0.hasPrefix("b.") })
            let part = try #require(await world.cloud.record(named: name))
            if missing { await world.cloud.removeRecord(name) }
            switch before {
            case .untouched: break
            case .edited: try b.edit(note.id, "# Shared\n\nOne\n\nTwo from B\n")
            case .deleted: try b.hardDelete(note.id)
            case .trashed: try b.trash(note.id)
            }
            _ = try b.noteStore.create(text: "# Written on B\n")
            _ = try await b.enable()
            #expect(try await Self.cycles(b, 4) == .upToDate(lastSync: b.clockValue.value))
            if missing {
                #expect(await b.coordinator.waitingNotes.map(\.id) == [note.id])
                #expect(await world.cloud.versionCount(of: "e.note.\(note.id)") == versions, "nothing about the waiting note was sent")
                await world.cloud.putBack(part)
                try await Self.cycles(b, 1, every: 7200)
            }
            try await world.converge()
            // A note deleted here and edited there: the other device keeps the last copy in its Trash (with or without a missing file).
            if before != .deleted { #expect(try a.fingerprint() == b.fingerprint()) }
            return try world.devices.map { try $0.database.pool.read { try String.fetchAll($0, sql: "SELECT location || '|' || text FROM note ORDER BY 1") } }
        }
        let control = try await run(missing: false), late = try await run(missing: true)
        #expect(late == control)
    }

    /// B's library is a copy of A's (a restored backup): it holds the same notes and files but never met iCloud.
    @Test(arguments: [Before.untouched, .edited], [false, true])
    func aCopiedLibraryEndsAsIfTheFileHadNeverBeenAway(_ before: Before, fileReplacedOnA: Bool) async throws {
        func run(missing: Bool) async throws -> [[String]] {
            let cloud = FakeCloudKitAccount(), keychain = InMemoryCloudKeychain()
            let a = try CoordDevice("a", cloud: cloud, keychain: keychain); defer { a.cleanup() }
            let note = try a.noteStore.create(text: "# Scan\n\n![](Scan.png)\n\nWords\n")
            _ = try AttachmentStore(paths: a.paths, database: a.db).add(data: Data(repeating: 7, count: 100_000), filename: "Scan.png", to: note.id)
            try await a.database.pool.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("ck-copied-\(UUID())")
            try FileManager.default.copyItem(at: a.paths.root, to: root)
            let b = try CoordDevice("b", cloud: cloud, keychain: keychain, root: root); defer { b.cleanup() }
            let world = CoordWorld(cloud: cloud, keychain: keychain, devices: [a, b])
            let bytes = Data(repeating: fileReplacedOnA ? 42 : 7, count: 100_000)
            try bytes.write(to: a.paths.attachments.appendingPathComponent(note.id).appendingPathComponent("Scan.png"))
            _ = try await a.enable()
            try await Self.drain(a)
            let name = try #require(await cloud.recordNames.first { $0.hasPrefix("b.") })
            let part = try #require(await cloud.record(named: name))
            let versions = await cloud.versionCount(of: "e.note.\(note.id)")
            if missing { await cloud.removeRecord(name) }
            if before == .edited { try b.edit(note.id, "# Scan\n\n![](Scan.png)\n\nWords from B\n") }
            _ = try b.noteStore.create(text: "# Written on B\n")
            _ = try await b.enable()
            #expect(try await Self.cycles(b, 4) == .upToDate(lastSync: b.clockValue.value))
            if missing {
                #expect(await b.coordinator.waitingNotes.map(\.id) == [note.id])
                #expect(await cloud.versionCount(of: "e.note.\(note.id)") == versions, "nothing about the waiting note was sent")
                #expect(!b.gateway.savedNames.contains { $0.hasPrefix("e.attachment.") })
                await cloud.putBack(part)
                try await Self.cycles(b, 1, every: 7200)
            }
            try await world.converge()
            #expect(try a.fingerprint() == b.fingerprint() && b.count("sync_dirty") == 0 && b.count("ck_remote") == 0)
            // Notes with the first byte of each one's file: edited here and replaced there keeps both, in a second note, in either run.
            return try world.devices.map { device in
                try device.notes().map { note in
                    let file = try? Data(contentsOf: device.paths.attachments.appendingPathComponent(note.id).appendingPathComponent("Scan.png"))
                    return "\(note.location)|\(note.text)|\(file?.first.map(String.init) ?? "-")"
                }.sorted()
            }
        }
        let control = try await run(missing: false), late = try await run(missing: true)
        #expect(late == control && control[0] == control[1])
    }

    @Test func aNewVersionOfAFileNamesTheNoteThatIsAlreadyHere() async throws {
        try await withCoordWorld(2) { world in
            let a = world.devices[0], b = world.devices[1]
            let scan = try #require(try await Self.fill(a, world.cloud).first)
            _ = try await b.enable()
            try await world.converge()
            await b.coordinator.disable()
            let before = Set(await world.cloud.recordNames)
            try Data(repeating: 42, count: 90_000).write(to: a.paths.attachments.appendingPathComponent(scan.note).appendingPathComponent("Scan.png"))
            try a.sql("INSERT INTO sync_dirty(entityType,localId,generation,tombstone) SELECT 'attachment',id,1,0 FROM attachment")
            try await Self.drain(a)
            let name = try #require(await world.cloud.recordNames.first { $0.hasPrefix("b.") && !before.contains($0) })
            let part = try #require(await world.cloud.record(named: name))
            await world.cloud.removeRecord(name)
            let written = try b.noteStore.create(text: "# Written on B\n")
            _ = try await b.enable()
            #expect(try await Self.cycles(b, 3) == .upToDate(lastSync: b.clockValue.value))
            #expect(await b.coordinator.waitingNotes == [CloudWaitingNote(id: scan.note, title: "Scan")])
            _ = try await a.coordinator.syncNow()
            #expect(try a.note(written.id) != nil)
            await world.cloud.putBack(part)
            try await Self.cycles(b, 1, every: 7200)
            #expect(try Data(contentsOf: b.paths.attachments.appendingPathComponent(scan.note).appendingPathComponent("Scan.png")) == Data(repeating: 42, count: 90_000))
            try await Self.expectSame(world, notes: 4)
        }
    }

    @Test func aNewerVersionFromTheOtherDeviceIsNotOverwritten() async throws {
        try await withCoordWorld(2) { world in
            let a = world.devices[0], b = world.devices[1]
            let scan = try #require(try await Self.fill(a, world.cloud).first)
            await world.cloud.removeRecord(scan.part.name)
            _ = try await b.enable()
            try await Self.cycles(b, 3)
            try a.edit(scan.note, "# Scan\n![](Scan.png)\nLater words\n")
            try await Self.drain(a)
            try await Self.cycles(b, 2)
            #expect(try b.note(scan.note) == nil)
            #expect(await world.cloud.versionCount(of: "e.note.\(scan.note)") == 2)
            await world.cloud.putBack(scan.part)
            try await Self.cycles(b, 1, every: 7200)
            #expect(try b.note(scan.note)?.text.contains("Later words") == true)
            try await Self.expectSame(world, notes: 3)
        }
    }

    @Test func aRelaunchKeepsTheDeviceInTheSyncAndTheNoteWaiting() async throws {
        try await withCoordWorld(2) { world in
            let a = world.devices[0], b = world.devices[1]
            let scan = try #require(try await Self.fill(a, world.cloud).first)
            await world.cloud.removeRecord(scan.part.name)
            _ = try await b.enable()
            try await Self.cycles(b, 3)
            await b.coordinator.endAsIfTheProcessDied()
            b.makeCoordinator()
            #expect(try await b.coordinator.launch() == .upToDate(lastSync: b.clockValue.value))
            #expect(await b.coordinator.retry == .after(5), "asked soon again, so that the page can name the note")
            let written = try b.noteStore.create(text: "# Written on B\n")
            try await Self.cycles(b, 2)
            #expect(await b.coordinator.waitingNotes.map(\.id) == [scan.note])
            _ = try await a.coordinator.syncNow()
            #expect(try a.note(written.id) != nil && a.note(scan.note)?.location == .notes)
            await b.coordinator.disable()
            #expect(await b.coordinator.waitingNotes.isEmpty)
            await world.cloud.putBack(scan.part)
            _ = try await b.enable()
            try await Self.cycles(b, 1, every: 7200)
            try await Self.expectSame(world, notes: 4)
        }
    }

    // MARK: imports and locked notes

    /// Both devices imported the same note from another app. While uploads are off the two are joined; opening the gate before that
    /// would send the second one.
    @Test func theSameImportOnBothDevicesNeverBecomesTwoNotes() async throws {
        try await withCoordWorld(2) { world in
            let a = world.devices[0], b = world.devices[1]
            let scan = try #require(try await Self.fill(a, world.cloud).first)
            try a.sql("INSERT INTO external_ref(source,externalId,noteId) VALUES('import','ext-1','\(scan.note)')")
            try await Self.drain(a)
            await world.cloud.removeRecord(scan.part.name)
            let original = try #require(try a.note(scan.note))
            let mine = try b.noteStore.create(text: original.text)
            _ = try AttachmentStore(paths: b.paths, database: b.db).add(data: Data(repeating: 7, count: 100_000), filename: "Scan.png", to: mine.id)
            try b.sql("INSERT INTO external_ref(source,externalId,noteId) VALUES('import','ext-1','\(mine.id)')")
            try await b.database.pool.write { try $0.execute(sql: "UPDATE note SET createdAt=?, modifiedAt=? WHERE id=?", arguments: [original.createdAt, original.modifiedAt, mine.id]) }
            _ = try await b.enable()
            #expect(try await Self.cycles(b, 6) == .syncing)
            #expect(try b.store.isUploadEnabled() == false && b.gateway.saves.isEmpty)
            #expect(await b.coordinator.waitingNotes.map(\.id) == [scan.note], "the page still names the note")
            await world.cloud.putBack(scan.part)
            #expect(try await Self.cycles(b, 1, every: 7200) == .upToDate(lastSync: b.clockValue.value))
            #expect(try b.note(mine.id) == nil, "joined")
            try await Self.expectSame(world, notes: 3)
        }
    }

    @Test func anImportReferenceOfTheWaitingNoteWaitsWithIt() async throws {
        try await withCoordWorld(2) { world in
            let a = world.devices[0], b = world.devices[1]
            let scan = try #require(try await Self.fill(a, world.cloud).first)
            try a.sql("INSERT INTO external_ref(source,externalId,noteId) VALUES('import','ext-1','\(scan.note)')")
            try await Self.drain(a)
            await world.cloud.removeRecord(scan.part.name)
            _ = try await b.enable()
            #expect(try await Self.cycles(b, 3) == .upToDate(lastSync: b.clockValue.value))
            await world.cloud.putBack(scan.part)
            try await Self.cycles(b, 1, every: 7200)
            #expect(try b.string("SELECT noteId FROM external_ref WHERE externalId='ext-1'") == scan.note)
            try await Self.expectSame(world, notes: 3)
        }
    }

    @Test func aLockedNoteWithAMissingFileWaitsLocked() async throws {
        try await withCoordWorld(2) { world in
            let a = world.devices[0], b = world.devices[1]
            let note = try a.noteStore.create(text: "# Diary\nSECRETCANARY-77\n![](Scan.png)\n")
            _ = try AttachmentStore(paths: a.paths, database: a.db).add(data: Data(repeating: 7, count: 100_000), filename: "Scan.png", to: note.id)
            try NotePrivacy(store: a.noteStore).setPassword("pw").lock(noteId: note.id)
            _ = try await a.enable(notePassword: "pw")
            while try a.count("ck_inflight") > 0 || a.count("sync_dirty") > 0 { _ = try await a.coordinator.syncNow(notePassword: "pw") }
            let name = try #require(await world.cloud.recordNames.first { $0.hasPrefix("b.") })
            let part = try #require(await world.cloud.record(named: name))
            await world.cloud.removeRecord(name)
            _ = try b.noteStore.create(text: "# Written on B\n")
            _ = try await b.enable()
            for _ in 0..<3 { b.clockValue.update { $0 += 600 }; _ = try await b.coordinator.syncNow(notePassword: "pw") }
            #expect(try b.store.isUploadEnabled())
            #expect(await b.coordinator.waitingNotes == [CloudWaitingNote(id: note.id, title: "Diary")])
            await world.cloud.putBack(part)
            b.clockValue.update { $0 += 7200 }
            _ = try await b.coordinator.syncNow(notePassword: "pw")
            #expect(try b.note(note.id)?.isLocked == true)
            try await Self.expectSame(world, notes: 2)
            #expect(try await plaintextHits(in: world.cloud, canaries: ["SECRETCANARY-77"]).isEmpty)
        }
    }

    // MARK: released versions

    /// Record names and fields as version 1 wrote them (literals, not the code's own lists): a released app reads what this device sends.
    @Test func whatTheDeviceSendsMeanwhileIsTheReleasedFormat() async throws {
        try await withCoordWorld(2) { world in
            let b = world.devices[1]
            let scan = try #require(try await Self.fill(world.devices[0], world.cloud).first)
            await world.cloud.removeRecord(scan.part.name)
            let note = try b.noteStore.create(text: "# From B\n![](B.png)\n#tag\n")
            _ = try AttachmentStore(paths: b.paths, database: b.db).add(data: Data(repeating: 3, count: 50_000), filename: "B.png", to: note.id)
            _ = try await b.enable()
            try await Self.cycles(b, 4)
            let saves = b.gateway.saves.map(\.record)
            #expect(saves.contains { $0.name == "e.note.\(note.id)" } && saves.contains { $0.name.hasPrefix("b.") })
            #expect(!saves.contains { $0.name.contains(scan.note) || $0.name == scan.part.name } && b.gateway.deletes.isEmpty)
            for record in saves {
                #expect(record.fields["v"] == .int(1))
                let entity: Set = ["v", "etype", "eid", "inc", "incs", "ver", "sid", "sids", "cipher", "blobs"]
                let part: Set = ["v", "hash", "part", "parts", "partBytes", "totalBytes", "partSha256", "asset"]
                #expect(Set(record.fields.keys) == (record.name.hasPrefix("b.") ? part : entity))
            }
        }
    }
}
