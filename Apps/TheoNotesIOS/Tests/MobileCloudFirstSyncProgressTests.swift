// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore
@testable import BaerchenIOS

/// The iCloud page during the first sync of a second device: the line says what is running, not "Saving a backup" for all of it.
@MainActor @Suite(.serialized) struct MobileCloudFirstSyncProgressTests {
    /// Runs `beforeCall` ahead of every fetch and send.
    private final class Watched: CloudKitGateway, @unchecked Sendable {
        let inner: FakeCloudKitDevice
        let beforeCall: @Sendable (String) async -> Void
        init(_ inner: FakeCloudKitDevice, _ beforeCall: @escaping @Sendable (String) async -> Void) { self.inner = inner; self.beforeCall = beforeCall }
        var events: AsyncStream<CloudGatewayEvent> { inner.events }
        func prepare() async throws -> CloudAccountState { try await inner.prepare() }
        func accountState() async -> CloudAccountState { await inner.accountState() }
        func submit(_ saves: [CloudSave]) async throws { await beforeCall("submit"); try await inner.submit(saves) }
        func fetchChanges(into sink: any CloudChangeSink) async throws { await beforeCall("fetch"); try await inner.fetchChanges(into: sink) }
        func fetch(_ names: [String], keys: [String]?) async throws -> [String: CloudRecord] { try await inner.fetch(names, keys: keys) }
        func delete(_ names: [String]) async throws { try await inner.delete(names) }
        func deleteZone() async throws { try await inner.deleteZone() }
        func deleteZone(expecting userHash: String) async throws { try await inner.deleteZone(expecting: userHash) }
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String: [String]] = [:]
        func add(_ call: String, _ line: String) { lock.withLock { seen[call, default: []].append(line) } }
        func at(_ call: String) -> [String] { lock.withLock { seen[call] ?? [] } }
    }

    private final class Box: @unchecked Sendable { weak var controller: MobileCloudSyncController? }

    @Test func theLineSaysGettingWhileNotesArriveAndSendingWhileTheyLeave() async throws {
        let cloud = FakeCloudKitAccount(), keychain = InMemoryCloudKeychain()
        let first = try MobileCloudDevice(cloud: cloud, keychain: keychain)
        defer { first.cleanup() }
        try first.note("# From the other device\n")
        try await first.turnOnAndSkip()

        let box = Box(), lines = Lines()
        let second = try MobileCloudDevice(cloud: cloud, keychain: keychain, wrap: { fake in
            MobileCloudSyncGatewayParts(gateway: Watched(fake) { call in
                // the step reaches the page through a stream: give it a moment
                for _ in 0..<100 {
                    let line = await MainActor.run { box.controller?.progressLine }
                    if let line, line != MobileCloudSyncStrings.savingBackupFirst { break }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                lines.add(call, await MainActor.run { box.controller?.progressLine } ?? "")
            })
        })
        defer { second.cleanup() }
        box.controller = second.controller
        try second.note("# Written here\n")

        await second.controller.turnOn()

        #expect(lines.at("fetch").first?.hasPrefix(MobileCloudSyncStrings.gettingNotes) == true, "\(lines.at("fetch"))")
        #expect(lines.at("submit").first == MobileCloudSyncStrings.sendingNotes, "\(lines.at("submit"))")
        #expect(await second.eventually { second.controller.progressLine == nil && !second.controller.isBusy })
        await first.controller.shutdown()
        await second.controller.shutdown()
    }

    @Test func theCountIsPlainAndLeftOutWhileNothingArrived() {
        #expect(MobileCloudSyncStrings.firstSync(.savingBackup) == "Saving a backup first")
        #expect(MobileCloudSyncStrings.firstSync(.receiving(notes: 0)) == "Getting your notes from iCloud")
        #expect(MobileCloudSyncStrings.firstSync(.receiving(notes: 37)) == "Getting your notes from iCloud")
        #expect(MobileCloudSyncStrings.firstSyncDetail(.receiving(notes: 0)) == nil)
        #expect(MobileCloudSyncStrings.firstSyncDetail(.receiving(notes: 1)) == "1 note so far")
        #expect(MobileCloudSyncStrings.firstSyncDetail(.receiving(notes: 37)) == "37 notes so far")
        #expect(MobileCloudSyncStrings.firstSyncDetail(.waitingForItems(notes: 37)) == "37 notes so far. Theo Notes keeps trying.")
        #expect(MobileCloudSyncStrings.firstSyncDetail(.savingBackup) == nil)
        #expect(MobileCloudSyncStrings.firstSync(.waitingForItems(notes: 37)) == "Still waiting for some items from iCloud")
        #expect(MobileCloudSyncStrings.firstSync(.sending) == "Sending your notes to iCloud")
    }

    @Test func aNoteWhoseFileCannotBeFetchedIsNamedAndLeavesThePageOnceItIsHere() async throws {
        let cloud = FakeCloudKitAccount(), keychain = InMemoryCloudKeychain()
        let first = try MobileCloudDevice(cloud: cloud, keychain: keychain), second = try MobileCloudDevice(cloud: cloud, keychain: keychain)
        defer { first.cleanup(); second.cleanup() }
        try first.note("# Plain\n")
        let scan = try first.note("# Receipts\n![](Scan.png)\n")
        _ = try AttachmentStore(paths: first.library.paths, database: first.library.database).add(data: Data(repeating: 7, count: 100_000), filename: "Scan.png", to: scan.id)
        try await first.turnOnAndSkip()
        await first.controller.syncNow()
        let name = try #require(await cloud.recordNames.first { $0.hasPrefix("b.") })
        let part = try #require(await cloud.record(named: name))
        await cloud.removeRecord(name)

        await second.controller.turnOn()
        #expect(second.controller.waitingNotes.isEmpty && second.controller.progressLine == MobileCloudSyncStrings.waitingForItems)
        // Sync now asks for the file every time it is pressed: the third failure in a row lets the rest of the sync go on.
        for _ in 0..<2 { await second.controller.syncNow() }
        #expect(await second.eventually { second.controller.waitingNotes.map(\.title) == ["Receipts"] })
        #expect(second.controller.headline == "Up to date, except for 1 note")
        #expect(second.controller.detailLine == nil, "not \"Everything is up to date\"")

        await cloud.putBack(part)
        await second.controller.syncNow()
        #expect(await second.eventually { second.controller.waitingNotes.isEmpty })
        #expect(second.controller.headline == "Up to date" && second.controller.detailLine != nil)
        #expect(second.text(of: scan.id) != nil)
        await first.controller.shutdown()
        await second.controller.shutdown()
    }
}
