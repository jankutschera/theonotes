// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import os

/// What one run does: the notes AI apps wrote first, then the copy.
@MainActor
public protocol AIAccessWork: AnyObject {
    func applyInbox() async
    func reconcileCopy() async
    /// Only takes notes out of the copy (locked, trashed, deleted, out of scope); never uploads.
    func removeFromCopy() async
    /// Whether the subscription is active; asks the service at most once a day.
    func subscriptionActive() async -> Bool
}

extension AIAccessSettingsModel: AIAccessWork {}

/// How this library's own sync stands, so the copy is never made from a library that is behind it.
public enum AIAccessSyncStatus: Equatable, Sendable {
    /// No sync: the library on this device is the whole truth.
    case off
    /// iCloud sync: wait for a completed pull first.
    case iCloud
    /// Another sync (the private server): not supported, so nothing runs.
    case unsupported
}

public protocol AIAccessSyncGate: Sendable {
    func status() async -> AIAccessSyncStatus
    /// Returns true once a pull completed at or after `since`; false when none did within `timeout` seconds.
    func waitForCompletedPull(since: Date, timeout: TimeInterval) async -> Bool
}

/// No sync at all (and tests).
public struct AIAccessNoSyncGate: AIAccessSyncGate {
    public init() {}
    public func status() async -> AIAccessSyncStatus { .off }
    public func waitForCompletedPull(since: Date, timeout: TimeInterval) async -> Bool { true }
}

/// The iCloud sync as the apps' controllers report it: its state, read again every second.
public struct AIAccessICloudGate: AIAccessSyncGate {
    private let backend: @Sendable () -> SyncBackend
    private let state: @Sendable () async -> CloudSyncState
    private let now: @Sendable () -> Date
    private let pause: @Sendable (TimeInterval) async throws -> Void

    public init(backend: @escaping @Sendable () -> SyncBackend, state: @escaping @Sendable () async -> CloudSyncState,
                now: @escaping @Sendable () -> Date = { Date() },
                pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.backend = backend; self.state = state; self.now = now; self.pause = pause
    }

    /// The gate of a library: the kept account binding is not the sync switch, so a library whose iCloud sync the person
    /// turned off counts as having no sync (its key stays: the account does not change).
    public init(library: AppDatabase, state: @escaping @Sendable () async -> CloudSyncState) {
        self.init(backend: {
            let store = CloudSyncStore(database: library)
            let bound = (try? store.backend()) ?? .none
            // The coordinator resumes when either is true (a library from before the switch has only uploads on).
            if bound == .cloudkit, !((try? store.isSwitchedOn()) ?? false), !((try? store.isUploadEnabled()) ?? false) { return .none }
            return bound
        }, state: state)
    }

    public func status() async -> AIAccessSyncStatus {
        switch backend() { case .none: .off; case .cloudkit: .iCloud; case .cloudflare: .unsupported }
    }

    /// A pull that finished at or after `since` shows as `upToDate(lastSync:)` with that time.
    public static func hasCompleted(_ state: CloudSyncState, since: Date) -> Bool {
        if case .upToDate(let last) = state, let last { return last >= since }
        return false
    }

    /// States in which the sync will not pull until the person or the account changes something: waiting is pointless.
    /// `.off` is not one of them: a controller that has not started yet shows it, and a launch run must wait for it.
    public static func neverPulls(_ state: CloudSyncState) -> Bool {
        switch state {
        case .signedOutOfICloud, .restricted, .keychainUnavailable, .needsRecoveryKey, .recoveryNotSaved,
             .needsNotePassword, .accountChanged, .zoneRemoved, .needsAppUpdate, .paused: true
        default: false
        }
    }

    public func waitForCompletedPull(since: Date, timeout: TimeInterval) async -> Bool {
        let deadline = now().addingTimeInterval(timeout)
        while now() < deadline {
            let current = await state()
            if Self.hasCompleted(current, since: since) { return true }
            if Self.neverPulls(current) { return false }
            do { try await pause(1) } catch { return false }
        }
        return false
    }
}

/// Decides when the copy is brought up to date: at launch, when the app comes to the front, 30 seconds after the last save,
/// and in a background refresh. Each run applies the notes AI apps wrote before it reconciles, and with iCloud sync on it
/// waits for a completed pull first, so a device that was offline for days cannot upload an old version over a newer one.
/// It runs only for a build that offers the feature, with AI access on and an active subscription; otherwise it contacts nothing.
@MainActor
public final class AIAccessScheduler {
    public static let saveDelay: TimeInterval = 30
    public static let pullTimeout: TimeInterval = 300
    public static let recentPull: TimeInterval = 60

    public enum Trigger: Sendable { case launch, foreground, background }

    private let available: Bool
    private let isOn: @MainActor () -> Bool
    private let gate: any AIAccessSyncGate
    private let work: any AIAccessWork
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var lastSave: Date?
    private var timer: Task<Void, Never>?
    private var running = false
    private var again = false

    public init(available: Bool, isOn: @escaping @MainActor () -> Bool, gate: any AIAccessSyncGate,
                work: any AIAccessWork, now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.available = available; self.isOn = isOn; self.gate = gate; self.work = work
        self.now = now; self.sleep = sleep
    }

    /// Launch, foreground or background refresh: runs now. Returns whether a run took place (a background refresh reports it).
    /// A launch needs a pull that finishes after it; a foreground or a background refresh accepts one from the last minute.
    @discardableResult public func trigger(_ reason: Trigger) async -> Bool {
        await run(since: reason == .launch ? now() : now().addingTimeInterval(-Self.recentPull))
    }

    /// A note was saved: runs 30 seconds after the last save, however many saves come before.
    public func noteSaved() {
        guard available else { return }
        lastSave = now()
        guard timer == nil else { return }
        timer = Task { [weak self] in
            // A save that came during the run it started has no timer of its own: wait for it here.
            repeat { await self?.waitForQuiet() } while self?.lastSave != nil && !Task.isCancelled
            self?.timer = nil
        }
    }

    /// Resolves when no save timer is waiting (tests).
    public func idle() async { await timer?.value }

    private func waitForQuiet() async {
        while let last = lastSave {
            let remaining = last.addingTimeInterval(Self.saveDelay).timeIntervalSince(now())
            if remaining <= 0 { break }
            do { try await sleep(remaining) } catch { return }
        }
        lastSave = nil
        await run(since: now())
    }

    private func run(since: Date) async -> Bool {
        guard available, isOn() else { return false }
        // A run already going will not see what changed after it read the library: run once more when it ends.
        if running { again = true; return false }
        running = true
        defer { running = false }
        guard await work.subscriptionActive() else { return false }
        var ran = false
        repeat {
            switch await gate.status() {
            case .unsupported: return ran
            case .iCloud:
                guard await gate.waitForCompletedPull(since: since, timeout: Self.pullTimeout) else {
                    // A library that may be behind uploads nothing, but what must leave the copy leaves it.
                    if isOn() { await work.removeFromCopy() }
                    return ran
                }
            case .off: break
            }
            guard isOn() else { return ran }
            // What changes from here on is not in this run's read of the library.
            again = false
            await work.applyInbox()
            await work.reconcileCopy()
            ran = true
        } while again
        return ran
    }
}

/// Calls `changed` when a note was written in this library, from any process: by the observation of the library (also
/// locking, trashing and deleting, which keep the modification date) and, where given, by the app's change notifier, which
/// the CLI and the MCP server post too. A save inside the same second is the same save.
public final class AIAccessSaveWatcher: @unchecked Sendable {
    private var cancellable: AnyDatabaseCancellable?
    private var token: ObservationToken?

    public init(db: AppDatabase, notifier: ChangeNotifier? = nil, changed: @escaping @Sendable () -> Void) {
        let fingerprint: @Sendable (Database) throws -> String = { try String.fetchOne($0, sql: """
            SELECT COUNT(*) || ':' || COALESCE(SUM(revision), 0) || ':' || COALESCE(MAX(modifiedAt), '') || ':' || COALESCE(SUM(isLocked), 0)
                || ':' || COALESCE(SUM(deletedAt IS NOT NULL), 0) || ':' || COALESCE(SUM(location = 'trash'), 0) FROM note
            """) ?? "" }
        // The library as it is now, read here and not in the observation: the observation reads on a background queue that
        // may start late, and a lock, trash or delete made before its first read would be part of that read and look like
        // the starting state.
        let last = OSAllocatedUnfairLock<String?>(initialState: try? db.pool.read(fingerprint))
        let observation = ValueObservation.tracking(fingerprint).removeDuplicates()
        cancellable = observation.start(in: db.pool, scheduling: .async(onQueue: .global(qos: .utility)), onError: { _ in }, onChange: { value in
            // With no starting state (the read failed) the first value stands in for it and is not a save.
            let before = last.withLock { let was = $0; $0 = value; return was }
            if before == nil || before == value { return }
            changed()
        })
        token = notifier?.observe(changed)
    }

    public func stop() { cancellable?.cancel(); cancellable = nil; token?.cancel(); token = nil }
}
