// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import Observation

/// What the AI access screens of the Mac and iOS apps show and do (`docs/ai-access-protocol.md`). The views hold no logic:
/// every decision of the approval flow lives here so one set of tests covers both apps.
///
/// The key reaches the service only in `finish`, and `finish` is sent only after the service reported that the person
/// typed the number into the browser that started the connection.
@MainActor @Observable
public final class AIAccessSettingsModel {
    public static let requirementText = "AI access requires an active subscription."
    public static let tooLargeText = "Too large to share all; choose fewer tags."
    public static let tryAgainText = "Could not reach the service. Try again in a few minutes."
    /// The number lives five minutes on the service.
    public nonisolated static let numberLife: TimeInterval = 300

    /// The number screen: what the person compares with the browser page, and the number to type there.
    public struct NumberScreen: Equatable, Sendable {
        public var code: String
        public var client: String
        public var redirectHost: String
        public var number: String
        public var write: Bool
        public var startedMinutesAgo: Int
        public var shownAt: Date

        public func secondsLeft(now: Date) -> Int { max(0, Int(AIAccessSettingsModel.numberLife - now.timeIntervalSince(shownAt))) }
    }

    public enum Approval: Equatable, Sendable {
        case none
        /// The link was opened: the warning and the choice of read-only or read and write. Nothing was sent yet.
        case review(code: String)
        case number(NumberScreen)
        case connected
        /// Five minutes passed without a confirmation: nothing was connected, and `finish` was never sent.
        case expired
        case failed(String)
    }

    public enum KeyChange: Equatable, Sendable { case idle, waiting }

    // MARK: State the screens show

    /// Set while this device knows of no active subscription.
    public private(set) var requirement: String?
    public private(set) var isOn = false
    public private(set) var epoch = 1
    public private(set) var scope = AIAccessScope(allNotes: false, onlyTags: [], excludeTags: [])
    public private(set) var scopeVersion = 0
    /// The choice another device saved first; shown as "Changed on another device" until the person asks again.
    public private(set) var conflict: AIAccessScope?
    public private(set) var copyNotes: Int?
    public private(set) var copyBytes: Int?
    public private(set) var tooLarge = false
    public private(set) var grants: [AIAccessGrant] = []
    public private(set) var approval = Approval.none
    public private(set) var keyChange = KeyChange.idle
    public private(set) var busy = false
    /// The last problem, in words for a person.
    public private(set) var message: String?

    private let db: AppDatabase
    private let store: NoteStore
    private let service: any AIAccessService
    private let keys: AIAccessKeys
    private let subscription: any AIAccessSubscription
    private let settings: Settings
    private let now: @Sendable () -> Date
    private let pause: @Sendable (TimeInterval) async throws -> Void
    private var keyTask: Task<Int, Error>?

    public init(db: AppDatabase, store: NoteStore, service: any AIAccessService, keys: AIAccessKeys, subscription: any AIAccessSubscription,
                now: @escaping @Sendable () -> Date = { Date() },
                pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.db = db; self.store = store; self.service = service; self.keys = keys; self.subscription = subscription
        self.settings = Settings(db: db); self.now = now; self.pause = pause
        isOn = (try? settings.value(.aiAccessOn)) ?? false
        epoch = (try? settings.value(.aiAccessEpoch)) ?? 1
    }

    // MARK: Loading

    /// Reads the local state and, with a subscription and AI access on, the scope, copy size and connections. Without a
    /// subscription nothing is asked of the service for a person who never turned it on.
    public func refresh() async {
        isOn = (try? settings.value(.aiAccessOn)) ?? false
        epoch = (try? settings.value(.aiAccessEpoch)) ?? 1
        let active = await subscription.isActive()
        requirement = active ? nil : Self.requirementText
        guard isOn else { return }
        // A person whose subscription ended can still see and end connections.
        if !active { grants = (try? await service.grants()) ?? []; return }
        do {
            guard let row = try await service.scope() else { try markOff(); return }
            try adopt(row)
            try await loadSize()
            grants = try await service.grants()
        } catch { fail(error) }
    }

    private func adopt(_ row: AIAccessScopeRow) throws {
        epoch = row.epoch; scopeVersion = row.version
        try settings.set(.aiAccessEpoch, to: row.epoch)
        scope = try AIAccessSeal.openScope(iv: row.iv, ct: row.ct, key: keys.copyKey(epoch: row.epoch), account: keys.accountId)
    }

    private func loadSize() async throws {
        let v = try await service.versions()
        copyNotes = v.notes.count; copyBytes = v.bytes
    }

    // MARK: Turning on, the scope, the copy

    public func turnOn() async {
        guard await subscription.isActive() else { requirement = Self.requirementText; return }
        requirement = nil
        busy = true; defer { busy = false }
        do {
            if let row = try await service.scope() {
                try adopt(row)
            } else {
                let e = try await service.versions().epoch
                let fresh = AIAccessScope(allNotes: false, onlyTags: [], excludeTags: [])
                guard case .saved(let version) = try await reconciler(epoch: e).changeScope(fresh, basedOn: 0) else { return }
                epoch = e; scope = fresh; scopeVersion = version
                try settings.set(.aiAccessEpoch, to: e)
            }
            try settings.set(.aiAccessOn, to: true)
            isOn = true; message = nil
            await syncNow()
            grants = (try? await service.grants()) ?? []
        } catch { fail(error) }
    }

    /// The notes written by AI apps first, then the copy.
    public func syncNow() async {
        await applyInbox()
        await reconcileCopy()
    }

    public func applyInbox() async {
        guard isOn else { return }
        do { try await inbox(epoch: epoch).apply() } catch { fail(error) }
    }

    public func reconcileCopy() async {
        guard isOn else { return }
        do {
            let report = try await reconciler(epoch: epoch).run()
            tooLarge = report.tooLarge
            if report.tooLarge { message = Self.tooLargeText }
            try await loadSize()
        } catch { fail(error) }
    }

    public func saveScope(_ new: AIAccessScope) async {
        guard isOn else { return }
        busy = true; defer { busy = false }
        do {
            switch try await reconciler(epoch: epoch).changeScope(new, basedOn: scopeVersion) {
            case .saved(let version):
                scope = new; scopeVersion = version; conflict = nil; tooLarge = false; message = nil
                await syncNow()
            case .conflict(let current, let version):
                scope = current; scopeVersion = version; conflict = current
            }
        } catch { fail(error) }
    }

    /// Tags as the person types them: separated by commas or spaces, with or without `#`.
    public nonisolated static func tags(from text: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",;").union(.whitespacesAndNewlines)
        return text.components(separatedBy: separators).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#")) }.filter { !$0.isEmpty }
    }

    // MARK: Approval

    /// A `theonotes://ai-approve?code=…` link was opened. Only a valid code opens the sheet, and only with AI access on.
    public func beginApproval(code: String) {
        guard AIAccessAvailability.isValidApprovalCode(code) else { return }
        guard isOn else { message = "Turn on AI access from anywhere first."; return }
        approval = .review(code: code)
    }

    public func approve(write: Bool) async {
        guard case .review(let code) = approval else { return }
        guard await subscription.isActive() else { requirement = Self.requirementText; approval = .none; return }
        busy = true; defer { busy = false }
        do {
            let got = try await service.approve(code: code, write: write)
            let shownAt = now()
            let minutes = max(0, Int(shownAt.timeIntervalSince1970) - got.started) / 60
            approval = .number(NumberScreen(code: code, client: got.client, redirectHost: got.redirectHost, number: got.number, write: write,
                                            startedMinutesAgo: minutes, shownAt: shownAt))
        } catch { approval = .failed(Self.text(for: error)) }
    }

    public func cancelApproval() { approval = .none }

    /// Asks once; sends `finish` only when the service says the number was typed in, and only inside the five minutes.
    public func pollApproval() async {
        guard case .number(let screen) = approval else { return }
        guard screen.secondsLeft(now: now()) > 0 else { approval = .expired; return }
        guard (try? await service.approvalState(code: screen.code)) == .confirmed else { return }
        // The person may have cancelled, or the time may have run out, while the answer was on its way.
        guard case .number(let current) = approval, current == screen, screen.secondsLeft(now: now()) > 0 else { return }
        do {
            try await service.finish(code: screen.code, keys: keys, epoch: epoch)
            approval = .connected
            grants = (try? await service.grants()) ?? grants
        } catch AIAccessTransportError.notConfirmed {
            return
        } catch AIAccessTransportError.connectionChanged {
            approval = .failed("Nothing was connected. Start again from your AI app.")
        } catch { approval = .failed(Self.text(for: error)) }
    }

    /// Polls every 2 seconds while a number is shown, for `limit` seconds at most (about 30 in the background on iOS).
    public func poll(limit: TimeInterval? = nil) async {
        var waited: TimeInterval = 0
        while case .number = approval, !Task.isCancelled {
            await pollApproval()
            if let limit, waited >= limit { return }
            try? await pause(2)
            waited += 2
        }
    }

    /// The app came to the front: a number confirmed meanwhile is finished now, inside its five minutes.
    public func appBecameActive() async {
        if case .number = approval { await pollApproval() }
    }

    // MARK: Connections, turning off, key change

    public func disconnect(grantId: String) async {
        do { try await service.revoke(grantId: grantId); grants = try await service.grants() } catch { fail(error) }
    }

    public func turnOff() async {
        busy = true; defer { busy = false }
        do {
            try await service.turnOff()
            try markOff()
        } catch { fail(error) }
    }

    private func markOff() throws {
        try settings.set(.aiAccessOn, to: false)
        try db.pool.write { try $0.execute(sql: "DELETE FROM ai_copy_known") }
        isOn = false; grants = []; copyNotes = nil; copyBytes = nil; conflict = nil; tooLarge = false; approval = .none
        scope = AIAccessScope(allNotes: false, onlyTags: [], excludeTags: []); scopeVersion = 0
    }

    /// Ends every connection and changes the key: waiting notes are applied first, which can take up to about 150 seconds.
    public func changeKey() async {
        guard isOn, keyChange == .idle else { return }
        keyChange = .waiting; message = nil
        defer { keyChange = .idle; keyTask = nil }
        let task = Task { [self] in try await inbox(epoch: epoch).changeKey(using: service) }
        keyTask = task
        let newEpoch: Int
        do { newEpoch = try await task.value } catch {
            if task.isCancelled { return }
            fail(error); return
        }
        // Past this point the service holds the new key: finish the job even if the person cancels now.
        await Task { @MainActor [self] in await finishKeyChange(newEpoch) }.value
    }

    public func cancelKeyChange() { keyTask?.cancel() }

    private func finishKeyChange(_ newEpoch: Int) async {
        do {
            epoch = newEpoch
            try settings.set(.aiAccessEpoch, to: newEpoch)
            let version = try await service.scope()?.version ?? scopeVersion
            switch try await reconciler(epoch: newEpoch).changeScope(scope, basedOn: version) {
            case .saved(let v): scopeVersion = v
            case .conflict(let current, let v): scope = current; scopeVersion = v; conflict = current
            }
            grants = []
            await syncNow()
        } catch { fail(error) }
    }

    // MARK: Helpers

    private func reconciler(epoch: Int) -> AIAccessReconciler {
        AIAccessReconciler(db: db, keys: keys, epoch: epoch, transport: service)
    }

    private func inbox(epoch: Int) -> AIAccessInbox {
        AIAccessInbox(db: db, store: store, keys: keys, epoch: epoch, device: deviceId(), transport: service, now: now, pause: pause)
    }

    private func deviceId() -> String {
        if let id = try? settings.value(.aiAccessDevice), !id.isEmpty { return id }
        let id = UUID().uuidString
        try? settings.set(.aiAccessDevice, to: id)
        return id
    }

    private func fail(_ error: Error) { message = Self.text(for: error) }

    static func text(for error: Error) -> String {
        switch error {
        case AIAccessTransportError.subscriptionRequired: return requirementText
        case AIAccessTransportError.tooLarge, AIAccessTransportError.noteTooLarge: return tooLargeText
        case AIAccessTransportError.epochMismatch: return "The key was changed on another device. Close this screen and open it again."
        case let e as AIAccessInboxError: return e.errorDescription ?? tryAgainText
        default: return tryAgainText
        }
    }
}
