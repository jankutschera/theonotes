// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

func settle() async {
    for _ in 0..<60 { await Task.yield() }
    // Under load the task a test waits for may not have run yet; yielding alone does not wait for another thread.
    try? await Task.sleep(nanoseconds: 5_000_000)
}

/// Time that only moves when a test says so; `sleep` waits for it.
final class VirtualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 0
    private var waiters: [(deadline: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = []
    var now: Date { lock.withLock { Date(timeIntervalSince1970: 1_800_000_000 + seconds) } }

    func sleep(_ interval: TimeInterval) async {
        await withCheckedContinuation { continuation in
            lock.withLock { waiters.append((seconds + interval, continuation)) }
        }
    }

    /// Moves time forward in steps, so a timer that re-arms itself sees every deadline.
    func advance(_ interval: TimeInterval) async {
        // Time moved before the waiting task registered its sleep would leave that sleep waiting for a time nobody reaches.
        for _ in 0..<500 where lock.withLock({ waiters.isEmpty }) { try? await Task.sleep(nanoseconds: 2_000_000) }
        let target = lock.withLock { seconds + interval }
        while true {
            let next: [CheckedContinuation<Void, Never>] = lock.withLock {
                guard let soonest = waiters.map(\.deadline).min(), soonest <= target else { seconds = target; return [] }
                seconds = max(seconds, soonest)
                let due = waiters.filter { $0.deadline <= soonest }.map(\.continuation)
                waiters.removeAll { $0.deadline <= soonest }
                return due
            }
            if next.isEmpty { return }
            next.forEach { $0.resume() }
            await settle()
        }
    }
}

@MainActor
final class FakeWork: AIAccessWork {
    private(set) var steps: [String] = []
    var hold: Gate?
    private(set) var entered = false
    func applyInbox() async { entered = true; await hold?.wait(); steps.append("inbox") }
    func reconcileCopy() async { steps.append("reconcile") }
    func removeFromCopy() async { steps.append("removal") }
    var active = true
    private(set) var asked = 0
    func subscriptionActive() async -> Bool { asked += 1; return active }
}

/// A sync gate the test opens by hand.
actor FakeGate: AIAccessSyncGate {
    var syncStatus: AIAccessSyncStatus
    private var completed = false
    private var gaveUp = false
    private var waiting: [CheckedContinuation<Bool, Never>] = []
    private(set) var waits = 0
    private(set) var sinces: [Date] = []

    init(_ status: AIAccessSyncStatus) { syncStatus = status }
    func status() async -> AIAccessSyncStatus { syncStatus }
    func waitForCompletedPull(since: Date, timeout: TimeInterval) async -> Bool {
        waits += 1; sinces.append(since)
        if completed { return true }
        if gaveUp { return false }
        return await withCheckedContinuation { waiting.append($0) }
    }
    func completePull() { completed = true; waiting.forEach { $0.resume(returning: true) }; waiting = [] }
    func giveUp() { gaveUp = true; waiting.forEach { $0.resume(returning: false) }; waiting = [] }
}

@MainActor @Suite(.serialized) struct AIAccessSchedulerTests {
    let clock = VirtualClock()
    let work = FakeWork()

    private func scheduler(available: Bool = true, on: Bool = true, active: Bool = true, gate: any AIAccessSyncGate = AIAccessNoSyncGate(),
                           work: FakeWork? = nil) -> AIAccessScheduler {
        let work = work ?? self.work
        work.active = active
        let clock = self.clock
        return AIAccessScheduler(available: available, isOn: { on }, gate: gate, work: work,
                                 now: { clock.now }, sleep: { await clock.sleep($0) })
    }

    @Test func threeSavesWithin30SecondsTriggerOneReconcile() async {
        let s = scheduler()
        s.noteSaved()
        await settle()
        await clock.advance(10); s.noteSaved()
        await clock.advance(10); s.noteSaved()
        await clock.advance(25)
        #expect(work.steps.isEmpty, "30 s have not passed since the last save")
        await clock.advance(10)
        await s.idle()
        #expect(work.steps == ["inbox", "reconcile"])
        // A later save starts a new wait.
        s.noteSaved()
        await settle()
        await clock.advance(31)
        await s.idle()
        #expect(work.steps == ["inbox", "reconcile", "inbox", "reconcile"])
    }

    @Test func withSyncOnReconcileWaitsForACompletedPull() async {
        let gate = FakeGate(.iCloud)
        let s = scheduler(gate: gate)
        let run = Task { await s.trigger(.launch) }
        await settle()
        #expect(work.steps.isEmpty)
        await gate.completePull()
        #expect(await run.value)
        #expect(work.steps == ["inbox", "reconcile"])
    }

    @Test func aLaunchNeedsANewPullAndAForegroundAcceptsOneFromTheLastMinute() async {
        let gate = FakeGate(.iCloud)
        await gate.completePull()
        let s = scheduler(gate: gate)
        let t0 = clock.now
        _ = await s.trigger(.launch)
        _ = await s.trigger(.foreground)
        _ = await s.trigger(.background)
        #expect(await gate.sinces == [t0, t0.addingTimeInterval(-60), t0.addingTimeInterval(-60)])
    }

    @Test func aPullThatNeverCompletesMeansNothingRuns() async {
        let gate = FakeGate(.iCloud)
        let s = scheduler(gate: gate)
        let run = Task { await s.trigger(.foreground) }
        await settle()
        await gate.giveUp()
        #expect(await run.value == false)
        // No pull came: what leaves the copy (locked, trashed, out of scope) still leaves it, and nothing is uploaded.
        #expect(work.steps == ["removal"])
    }

    @Test func aSyncStateThatNeverPullsDoesNotWaitAtAll() async {
        let clock = VirtualClock()
        for state in [CloudSyncState.signedOutOfICloud, .restricted, .accountChanged(previousHash: "x"), .needsRecoveryKey, .zoneRemoved(reason: .deleted), .paused] {
            let gate = AIAccessICloudGate(backend: { .cloudkit }, state: { state }, now: { clock.now }, pause: { await clock.sleep($0) })
            #expect(await gate.waitForCompletedPull(since: clock.now, timeout: 300) == false, "\(state)")
        }
    }

    @Test func aSyncOfAnotherKindMeansNothingRuns() async {
        let s = scheduler(gate: FakeGate(.unsupported))
        #expect(await s.trigger(.launch) == false)
        #expect(work.steps.isEmpty)
    }

    @Test func theInboxRunsBeforeTheReconcile() async {
        let s = scheduler()
        _ = await s.trigger(.foreground)
        #expect(work.steps == ["inbox", "reconcile"])
    }

    @Test func nothingRunsAndNothingIsAskedWithoutASubscriptionOrWithAIAccessOffOrInABuildWithoutIt() async {
        let gate = FakeGate(.iCloud)
        #expect(await scheduler(active: false, gate: gate).trigger(.launch) == false)
        #expect(work.asked == 1)
        #expect(await scheduler(on: false, gate: gate, work: FakeWork()).trigger(.launch) == false)
        let hidden = scheduler(available: false, gate: gate, work: FakeWork())
        #expect(await hidden.trigger(.launch) == false)
        hidden.noteSaved()
        await settle()
        await clock.advance(60)
        await hidden.idle()
        #expect(work.steps.isEmpty)
        #expect(await gate.waits == 0)
        #expect(work.asked == 1, "only the subscription check of the first scheduler")
    }

    @Test func aSaveDuringARunIsNotLost() async {
        let hold = Gate()
        work.hold = hold
        let s = scheduler()
        let first = Task { await s.trigger(.launch) }
        while !work.entered { try? await Task.sleep(nanoseconds: 10_000_000) }
        // A second trigger while the first is working asks for one more run instead of starting a parallel one.
        #expect(await s.trigger(.foreground) == false)
        await hold.open()
        _ = await first.value
        #expect(work.steps == ["inbox", "reconcile", "inbox", "reconcile"])
    }

    @Test func aNoteSavedDuringASaveTriggeredRunGetsItsOwnRun() async {
        let hold = Gate()
        work.hold = hold
        let s = scheduler()
        s.noteSaved()
        await settle()
        await clock.advance(31)
        while !work.entered { try? await Task.sleep(nanoseconds: 10_000_000) }
        s.noteSaved()
        await hold.open()
        await settle()
        await clock.advance(31)
        await s.idle()
        #expect(work.steps == ["inbox", "reconcile", "inbox", "reconcile"])
    }

    @Test func theICloudGateReadsThePullFromTheSyncState() {
        let since = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(AIAccessICloudGate.hasCompleted(.upToDate(lastSync: since), since: since))
        #expect(AIAccessICloudGate.hasCompleted(.upToDate(lastSync: since.addingTimeInterval(5)), since: since))
        #expect(AIAccessICloudGate.hasCompleted(.upToDate(lastSync: since.addingTimeInterval(-5)), since: since) == false)
        #expect(AIAccessICloudGate.hasCompleted(.upToDate(lastSync: nil), since: since) == false)
        #expect(AIAccessICloudGate.hasCompleted(.syncing, since: since) == false)
        #expect(AIAccessICloudGate.hasCompleted(.offline(retryAt: nil), since: since) == false)
    }

    @Test func theICloudGateWaitsUntilTheStateShowsANewPullAndGivesUpAtTheTimeout() async {
        let clock = VirtualClock()
        let box = StateBox(.syncing)
        let gate = AIAccessICloudGate(backend: { .cloudkit }, state: { box.value }, now: { clock.now }, pause: { await clock.sleep($0) })
        #expect(await gate.status() == .iCloud)
        let since = clock.now
        let waiting = Task { await gate.waitForCompletedPull(since: since, timeout: 10) }
        await settle()
        box.value = .upToDate(lastSync: since.addingTimeInterval(2))
        await clock.advance(1)
        #expect(await waiting.value)
        box.value = .syncing
        let late = Task { await gate.waitForCompletedPull(since: clock.now, timeout: 3) }
        await settle()
        await clock.advance(5)
        #expect(await late.value == false)
    }

    @Test func theBackendDecidesTheSyncStatus() async {
        for (backend, expected): (SyncBackend, AIAccessSyncStatus) in [(.none, .off), (.cloudkit, .iCloud), (.cloudflare, .unsupported)] {
            let gate = AIAccessICloudGate(backend: { backend }, state: { .off })
            #expect(await gate.status() == expected)
        }
    }

    @Test func aLibraryWhoseICloudSyncWasSwitchedOffHasNoSyncEvenWithTheAccountStillBound() async throws {
        let device = try AIAccessDevice(server: FakeAIAccessServer())
        let store = CloudSyncStore(database: device.db)
        let gate = AIAccessICloudGate(library: device.db, state: { .off })
        #expect(await gate.status() == .off)
        try store.bind(accountId: "ck-1", containerId: "iCloud.test", zoneName: "TheoNotes", cloudUserHash: "u")
        try store.setSwitchedOn(true)
        #expect(await gate.status() == .iCloud)
        try store.setSwitchedOn(false)
        #expect(try store.backend() == .cloudkit)
        // A library from before the switch existed has uploads on and the switch unset: sync is still running.
        try store.enableUploads()
        #expect(await gate.status() == .iCloud)
        try store.disableUploads()
        #expect(await gate.status() == .off)
    }

    @Test func theSaveWatcherSeesLockingTrashingAndDeletingWithoutANewModifiedDate() async throws {
        let device = try AIAccessDevice(server: FakeAIAccessServer())
        let locked = try device.note("Will be locked"), trashed = try device.note("Will be trashed"), gone = try device.note("Will be deleted")
        let counter = Counter()
        // No wait for the watcher to "have started": a change made right after it was created is a save too.
        let watcher = AIAccessSaveWatcher(db: device.db) { counter.bump() }
        var seen = 0
        for change in [{ try device.lock(locked.id) }, { try device.store.trash([trashed.id]) }, { try device.markDeleted(gone.id) }] as [() throws -> Void] {
            try change()
            // 30 s: a runner that works through thousands of tests at once delivers late; a wrong answer ends the wait at once.
            for _ in 0..<300 where counter.value == seen { try await Task.sleep(nanoseconds: 100_000_000) }
            #expect(counter.value > seen, "the change was seen")
            seen = counter.value
        }
        watcher.stop()
    }

    /// The watcher starts its first read of the library on a background queue. A lock, trash or delete that lands before
    /// that read is part of it, and a copy on the server that keeps the note must still hear about it. The queue is kept
    /// busy for a moment here, as it is on a runner that works through thousands of tests at once.
    @Test func aLockMadeBeforeTheWatchersFirstReadIsStillASave() async throws {
        // A library file with a connection pool, as the app has it: the first read runs beside the writer.
        let tmp = try TempPaths()
        let db = try AppDatabase(path: tmp.paths.root.appendingPathComponent("library.sqlite"))
        let locked = try NoteStore(db: db, notifier: nil, paths: tmp.paths).create(text: "Will be locked", now: Date(timeIntervalSince1970: 1_800_000_000))
        for _ in 0..<200 { DispatchQueue.global(qos: .utility).async { Thread.sleep(forTimeInterval: 0.5) } }
        let counter = Counter()
        let watcher = AIAccessSaveWatcher(db: db) { counter.bump() }
        try await db.pool.write { try $0.execute(sql: "UPDATE note SET isLocked = 1 WHERE id = ?", arguments: [locked.id]) }
        for _ in 0..<300 where counter.value == 0 { try await Task.sleep(nanoseconds: 100_000_000) }
        #expect(counter.value >= 1, "the lock was seen")
        watcher.stop()
    }

    @Test func theSaveWatcherAlsoHearsWritesOfOtherProcessesThroughTheChangeNotifier() async throws {
        let device = try AIAccessDevice(server: FakeAIAccessServer())
        let notifier = ChangeNotifier(name: "theonotes.test.\(UUID().uuidString)")
        let counter = Counter()
        let watcher = AIAccessSaveWatcher(db: device.db, notifier: notifier) { counter.bump() }
        try await Task.sleep(nanoseconds: 200_000_000)
        notifier.post()
        for _ in 0..<50 where counter.value == 0 { try await Task.sleep(nanoseconds: 100_000_000) }
        #expect(counter.value >= 1)
        watcher.stop()
    }

    @Test func theSaveWatcherSeesNoteWritesButNotTheFirstValue() async throws {
        let device = try AIAccessDevice(server: FakeAIAccessServer())
        let counter = Counter()
        let watcher = AIAccessSaveWatcher(db: device.db) { counter.bump() }
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(counter.value == 0)
        try device.note("A made-up note")
        for _ in 0..<50 where counter.value == 0 { try await Task.sleep(nanoseconds: 100_000_000) }
        #expect(counter.value >= 1)
        watcher.stop()
    }
}

final class StateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: CloudSyncState
    init(_ value: CloudSyncState) { _value = value }
    var value: CloudSyncState { get { lock.withLock { _value } } set { lock.withLock { _value = newValue } } }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func bump() { lock.withLock { n += 1 } }
}
