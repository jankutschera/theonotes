// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

/// What the page says during a first sync comes from `firstSyncStep`: each step names only what is running.
@Suite(.serialized) struct CloudFirstSyncStepTests {
    private func fill(_ device: CoordDevice, notes: Int, withFile: Bool = false) async throws {
        for i in 0..<notes { _ = try device.noteStore.create(text: "# Note \(i)\n") }
        if withFile {
            let note = try device.noteStore.create(text: "# Scan\n![Receipt](receipt.png)\n")
            _ = try AttachmentStore(paths: device.paths, database: device.db).add(data: Data(repeating: 7, count: 100_000), filename: "receipt.png", to: note.id)
        }
        _ = try await device.enable()
        while try device.count("ck_inflight") > 0 || device.count("sync_dirty") > 0 { _ = try await device.coordinator.syncNow() }
    }

    /// Records the step at the backup and at every named step of the first run.
    private func record(_ device: CoordDevice, _ coordinator: CloudSyncCoordinator) -> LockedBox<[String: CloudFirstSyncStep?]> {
        let seen = LockedBox<[String: CloudFirstSyncStep?]>([:])
        device.hooks.onEveryStep { name in
            let step = await coordinator.firstSyncStep
            seen.update { $0[name] = .some(step) }
        }
        return seen
    }

    @Test func eachStepOfASecondDeviceSaysWhatIsRunning() async throws {
        try await withCoordWorld(2) { world in
            try await fill(world.devices[0], notes: 3)
            let b = world.devices[1]
            try GettingStartedNotes.seedNewLibrary(in: b.noteStore, isNewLibrary: true)
            let coordinator = b.makeCoordinator()
            let seen = record(b, coordinator)

            _ = try await coordinator.enable()

            #expect(seen.value["backup"] == .some(.savingBackup))
            #expect(seen.value["firstRun.afterBackup"] == .some(nil))
            // the count is what came from iCloud, not the twelve starter notes of this device
            #expect(seen.value["firstRun.afterDownload"] == .some(.receiving(notes: 3)))
            #expect(seen.value["firstRun.afterEnable"] == .some(.sending))
            #expect(await coordinator.firstSyncStep == nil)
        }
    }

    @Test func theStepsAreAlsoDeliveredAsAStream() async throws {
        try await withCoordWorld(2) { world in
            try await fill(world.devices[0], notes: 3)
            let coordinator = world.devices[1].makeCoordinator()
            let collected = Task { () -> [CloudFirstSyncStep?] in
                var steps: [CloudFirstSyncStep?] = []
                for await step in coordinator.firstSyncSteps {
                    steps.append(step)
                    if step == nil, steps.contains(.sending) { break }
                }
                return steps
            }
            _ = try await coordinator.enable()
            let steps = await collected.value
            #expect(steps.first == .some(.savingBackup))
            #expect(steps.contains(.receiving(notes: 3)))
            #expect(steps.suffix(2) == [.sending, nil])
        }
    }

    @Test func aFileThatDoesNotArriveIsSaidAsWaiting() async throws {
        try await withCoordWorld(2) { world in
            try await fill(world.devices[0], notes: 2, withFile: true)
            let part = try #require(await world.cloud.recordNames.first { $0.hasPrefix("b.") })
            await world.cloud.removeRecord(part)
            let coordinator = world.devices[1].makeCoordinator()

            #expect(try await coordinator.enable() == .syncing)

            #expect(await coordinator.firstSyncStep == .waitingForItems(notes: 2))
        }
    }

    @Test func aBlockedFirstSyncShowsNoStep() async throws {
        try await withCoordWorld(1) { world in
            let coordinator = world.devices[0].makeCoordinator()
            await #expect(throws: CloudCoordinatorError.recoveryChoiceRequired) { try await coordinator.enable() }
            #expect(await coordinator.firstSyncStep == nil)
        }
    }

    @Test func switchingOffDuringTheBackupLeavesNoStep() async throws {
        try await withCoordWorld(1) { world in
            let a = world.devices[0]
            let coordinator = a.makeCoordinator()
            a.hooks.on("backup") { await coordinator.suspend() }
            _ = try? await a.enable(using: coordinator)
            #expect(await coordinator.firstSyncStep == nil)
        }
    }
}
