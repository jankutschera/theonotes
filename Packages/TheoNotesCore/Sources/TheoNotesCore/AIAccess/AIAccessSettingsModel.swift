// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import Observation
import os

/// What the AI access screens of the Mac and iOS apps show and do (`docs/ai-access-protocol.md`). The views hold no logic:
/// every decision of the approval flow lives here so one set of tests covers both apps.
///
/// The key reaches the service only in `finish`, and `finish` is sent only after the service reported that the person
/// typed the number into the browser that started the connection.
@MainActor @Observable
public final class AIAccessSettingsModel {
    private static let log = Logger(subsystem: "com.truebrewbirdie.baerchen", category: "ai-access")
    public static let requirementText = "AI access requires an active subscription."
    public static let tooLargeText = "Too large to share all; choose fewer tags."
    public static let tryAgainText = "Could not reach the service. Try again in a few minutes."
    public static let checkNoteText = "Can't check right now."
    public static let waitingForICloudText = "Waiting for iCloud sync to finish. Your notes are shared when it has."
    public static let unsupportedSyncText = "Notes are not shared while sync runs through your own server."
    public static let invalidKeyText = "This is not a valid key. Copy it again from your email."
    /// The subscription is asked for at most once a day outside the settings.
    public nonisolated static let checkEvery: TimeInterval = 86_400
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
    /// The last state of the subscription the service reported; kept when a check fails.
    public private(set) var subscription: AIAccessSubscription?
    /// "Can't check right now." after a check that failed; the state above is then the last known one.
    public private(set) var checkNote: String?
    /// What went wrong with the key the person pasted, in words for a person.
    public private(set) var keyProblem: String?
    /// Called once when the subscription first becomes ended.
    public var onEnded: (@MainActor () -> Void)?
    /// Called after AI access was turned off here; the app lets go of a key of this device that sync could replace.
    public var onTurnedOff: (@MainActor () -> Void)?
    public var onTurnedOn: (@MainActor () -> Void)?

    /// Whether AI access is on in this library, without making a model (the app asks before it makes a key or a model).
    public nonisolated static func storedIsOn(db: AppDatabase) -> Bool { (try? Settings(db: db).value(.aiAccessOn)) ?? false }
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
    private var grantsBeforeFinish = 0
    private var checkingApproval = false
    public private(set) var approval = Approval.none
    public private(set) var keyChange = KeyChange.idle
    public private(set) var busy = false
    /// The last problem, in words for a person.
    public private(set) var message: String?

    private let db: AppDatabase
    private let store: NoteStore
    private let service: any AIAccessService
    private let keys: AIAccessKeys
    private let licenceKeys: any AIAccessSecretStore
    private let gate: any AIAccessSyncGate
    private let settings: Settings
    private let now: @Sendable () -> Date
    private let pause: @Sendable (TimeInterval) async throws -> Void
    private var keyTask: Task<Int, Error>?

    public init(db: AppDatabase, store: NoteStore, service: any AIAccessService, keys: AIAccessKeys, licenceKeys: any AIAccessSecretStore = AIAccessMemorySecret(),
                gate: any AIAccessSyncGate = AIAccessNoSyncGate(),
                now: @escaping @Sendable () -> Date = { Date() },
                pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.db = db; self.store = store; self.service = service; self.keys = keys; self.licenceKeys = licenceKeys; self.gate = gate
        self.settings = Settings(db: db); self.now = now; self.pause = pause
        isOn = (try? settings.value(.aiAccessOn)) ?? false
        epoch = (try? settings.value(.aiAccessEpoch)) ?? 1
        if let remembered = licence() { subscription = remembered.subscription }
        requirement = isEntitled ? nil : Self.requirementText
    }

    // MARK: Subscription

    /// What the device remembers between runs: the last answer of the service, never the key.
    private struct Licence: Codable {
        var state: String
        var until: Date?
        var deleteAfter: Date?
        var checkedAt: Date
        var endedNotified = false
        var subscription: AIAccessSubscription? {
            AIAccessSubscription.State(rawValue: state).map { AIAccessSubscription(state: $0, until: until, deleteAfter: deleteAfter) }
        }
    }

    private func licence() -> Licence? {
        guard let text = try? settings.value(.aiAccessLicence), !text.isEmpty else { return nil }
        return try? JSONDecoder().decode(Licence.self, from: Data(text.utf8))
    }

    /// An active, ending or past-due subscription whose date has not passed.
    public var isEntitled: Bool {
        guard let subscription else { return false }
        switch subscription.state {
        case .active, .ending, .pastDue: return subscription.until.map { $0 > now() } ?? true
        case .ended, .revoked, .none: return false
        }
    }

    /// The line under the heading when there is a subscription; nil when there is none.
    public var subscriptionLine: String? {
        guard let s = subscription else { return nil }
        func day(_ d: Date?) -> String? { d.map { $0.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: Locale(identifier: "en_US"))) } }
        switch s.state {
        case .none: return nil
        case .active: return day(s.until).map { "Active until \($0)" } ?? "Active"
        case .ending: return day(s.until).map { "Ends on \($0)" } ?? "Ends soon"
        case .pastDue: return day(s.until).map { "Payment failed. Access runs until \($0)." } ?? "Payment failed."
        case .ended, .revoked:
            let ended = day(s.until).map { "Ended on \($0)." } ?? "Ended."
            return day(s.deleteAfter).map { "\(ended) The copy on our server is deleted on \($0)." } ?? ended
        }
    }

    /// "Manage subscription" shows for every state but none.
    public var canManageSubscription: Bool { subscription.map { $0.state != .none } ?? false }

    private func adopt(_ new: AIAccessSubscription, checked: Bool) {
        let before = licence()
        let wasEnded = before?.subscription.map { $0.state == .ended || $0.state == .revoked }
        let isEnded = new.state == .ended || new.state == .revoked
        var notified = before?.endedNotified ?? false
        subscription = new; checkNote = nil
        requirement = isEntitled ? nil : Self.requirementText
        if !isEnded { notified = false }
        if isEnded, wasEnded == false, !notified { notified = true; onEnded?() }
        let record = Licence(state: new.state.rawValue, until: new.until, deleteAfter: new.deleteAfter,
                             checkedAt: checked ? now() : (before?.checkedAt ?? now()), endedNotified: notified)
        if let data = try? JSONEncoder().encode(record), let text = String(data: data, encoding: .utf8) { try? settings.set(.aiAccessLicence, to: text) }
    }

    /// Asks the service for the subscription. Outside the settings that is at most once a day, unless `force`. A failed
    /// check (network, 429, 5xx) keeps the last known state: it never means "ended".
    public func checkSubscription(force: Bool = false) async {
        if !force, let at = licence()?.checkedAt, now().timeIntervalSince(at) < Self.checkEvery { return }
        do {
            // A stored key is never bound here on its own: another Mac of the person may be using it.
            let answer = try await service.subscription()
            adopt(answer, checked: true)
        } catch { checkNote = Self.checkNoteText }
    }

    /// Whether the subscription is active, for the scheduler.
    public func subscriptionActive() async -> Bool {
        await checkSubscription()
        return isEntitled
    }

    /// Spaces and line breaks around and inside the pasted text do no harm.
    public nonisolated static func cleanKey(_ text: String) -> String { text.filter { !$0.isWhitespace } }

    /// Binds a pasted subscription key to this account, keeps it in the synced Keychain and shows the service's answer.
    public func enterKey(_ pasted: String) async {
        keyProblem = nil
        let key = Self.cleanKey(pasted)
        guard !key.isEmpty else { keyProblem = Self.invalidKeyText; return }
        busy = true; defer { busy = false }
        do {
            let first = try await service.redeem(key: key)
            keyProblem = storeKey(key)
            adopt((try? await service.subscription()) ?? first, checked: true)
        } catch { keyProblem = Self.keyText(for: error) }
    }

    /// This account has no subscription, but a key is in the synced Keychain (put there by another Mac of the person).
    public var canUseStoredKey: Bool {
        (subscription.map { $0.state == .none } ?? false) && storedKey() != nil
    }

    /// The button "Use my subscription on this Mac": the same path as entering the key, with the same texts.
    public func useStoredKey() async {
        guard let key = storedKey() else { return }
        await enterKey(key)
    }

    /// Replaces the stored key; when the new one cannot be stored the old one is put back. Returns what to tell the person.
    private func storeKey(_ key: String) -> String? {
        let old = (try? licenceKeys.read()) ?? nil
        if old == Data(key.utf8) { return nil }
        try? licenceKeys.remove()
        do { try licenceKeys.add(Data(key.utf8)); return nil } catch {
            if let old { try? licenceKeys.add(old) }
            return Self.keyNotSavedText
        }
    }

    private func storedKey() -> String? {
        guard let data = (try? licenceKeys.read()) ?? nil else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static let keyNotSavedText = "The key works, but it could not be saved on this Mac. Enter it again later."

    static func keyText(for error: Error) -> String {
        switch error {
        case AIAccessTransportError.invalidKey: return invalidKeyText
        case AIAccessTransportError.licenceUnknown: return "This key is not known yet. Try again in a minute."
        case AIAccessTransportError.licenceRevoked: return "This subscription was refunded."
        case AIAccessTransportError.licenceMoveLimit: return "This key was moved too often. Try again later or write to hello@theonotes.app."
        case AIAccessTransportError.licenceEnded: return "This key belongs to a subscription that has ended."
        case AIAccessTransportError.licenceNotNewer: return "Your current subscription runs longer. Nothing was changed."
        default: return tryAgainText
        }
    }

    // MARK: Loading

    /// Reads the local state and, with a subscription and AI access on, the scope, copy size and connections. Without a
    /// subscription nothing is asked of the service for a person who never turned it on.
    public func refresh() async {
        isOn = (try? settings.value(.aiAccessOn)) ?? false
        epoch = (try? settings.value(.aiAccessEpoch)) ?? 1
        await checkSubscription(force: true)
        let active = isEntitled
        guard isOn else { return }
        // A person whose subscription ended can still see and end connections.
        if !active { grants = (try? await service.grants()) ?? []; return }
        do {
            guard let row = try await service.scope() else { try markOff(); return }
            try await adoptAndRepair(row)
            try await loadSize()
            grants = try await service.grants()
        } catch { await fail(error) }
    }

    /// Reads the connections again, for a person coming back from an AI app. A failed read keeps what is shown.
    public func refreshConnections() async {
        guard isOn, isEntitled, let latest = try? await service.grants() else { return }
        grants = latest
    }

    private func adopt(_ row: AIAccessScopeRow) throws {
        epoch = row.epoch; scopeVersion = row.version
        try settings.set(.aiAccessEpoch, to: row.epoch)
        scope = try AIAccessSeal.openScope(iv: row.iv, ct: row.ct, key: keys.copyKey(epoch: row.epoch), account: keys.accountId)
    }

    /// A key change that stopped after the service raised the epoch leaves the scope sealed under the old key and the copy
    /// deleted. Seeing that, seals the scope again under the current epoch (the copy follows with the next run).
    private func adoptAndRepair(_ row: AIAccessScopeRow) async throws {
        try adopt(row)
        let current = try await service.versions().epoch
        guard current > row.epoch else { return }
        epoch = current
        try settings.set(.aiAccessEpoch, to: current)
        switch try await reconciler(epoch: current).changeScope(scope, basedOn: row.version) {
        case .saved(let v): scopeVersion = v
        case .conflict(let latest, let v): scope = latest; scopeVersion = v; conflict = latest
        }
    }

    private func loadSize() async throws {
        let v = try await service.versions()
        copyNotes = v.notes.count; copyBytes = v.bytes
    }

    // MARK: Turning on, the scope, the copy

    public func turnOn() async {
        guard isEntitled else { requirement = Self.requirementText; return }
        requirement = nil
        busy = true; defer { busy = false }
        do {
            if let row = try await service.scope() {
                try await adoptAndRepair(row)
            } else {
                let e = try await service.versions().epoch
                let fresh = AIAccessScope(allNotes: false, onlyTags: [], excludeTags: [])
                guard case .saved(let version) = try await reconciler(epoch: e).changeScope(fresh, basedOn: 0) else { return }
                epoch = e; scope = fresh; scopeVersion = version
                try settings.set(.aiAccessEpoch, to: e)
            }
            try settings.set(.aiAccessOn, to: true)
            isOn = true; message = nil
            onTurnedOn?()
            await syncNow()
            grants = (try? await service.grants()) ?? []
        } catch { await fail(error) }
    }

    /// The notes written by AI apps first, then the copy.
    /// Like a scheduled run: with iCloud sync on, only after a pull completed (a library that is behind must not replace a
    /// newer copy), and never with the sync of a private server.
    public func syncNow() async {
        switch await gate.status() {
        case .unsupported: message = Self.unsupportedSyncText; return
        case .iCloud:
            guard await gate.waitForCompletedPull(since: now().addingTimeInterval(-AIAccessScheduler.recentPull), timeout: 60) else {
                // What must leave the copy leaves it now; the rest follows the next completed pull.
                await removeFromCopy()
                message = Self.waitingForICloudText
                armRunAfterPull()
                return
            }
        case .off: break
        }
        await applyInbox()
        await reconcileCopy()
    }

    private var runAfterPull: Task<Void, Never>?

    /// One pending run: waits for a pull that completes after now (an hour at most), then does what a run does.
    private func armRunAfterPull() {
        guard runAfterPull == nil else { return }
        let since = now()
        runAfterPull = Task { [weak self] in
            for _ in 0..<12 {
                guard let self, self.isOn, !Task.isCancelled else { break }
                // Sync switched off meanwhile: no pull will come and none is needed. Another kind of sync does not run at all.
                let status = await self.gate.status()
                if status == .unsupported { break }
                let pulled = status == .off ? true : await self.gate.waitForCompletedPull(since: since, timeout: AIAccessScheduler.pullTimeout)
                if pulled {
                    await self.applyInbox()
                    await self.reconcileCopy()
                    if self.message == Self.waitingForICloudText { self.message = nil }
                    break
                }
                // A wait that ended because the person switched sync off is seen at the top of the next round.
                try? await self.pause(60)
            }
            self?.runAfterPull = nil
        }
    }

    public func applyInbox() async {
        guard isOn else { return }
        await recovering { try await self.inbox(epoch: self.epoch).apply() }
    }

    public func reconcileCopy() async { await reconcile(uploads: true) }

    public func removeFromCopy() async { await reconcile(uploads: false) }

    private func reconcile(uploads: Bool) async {
        guard isOn else { return }
        await recovering {
            let report = try await self.reconciler(epoch: self.epoch).run(uploads: uploads)
            // The run reports, and does not throw, that the key was changed on another device.
            if report.skipped == .epochMismatch { throw AIAccessTransportError.epochMismatch }
            Self.log.notice("copy run: uploaded \(report.uploaded, privacy: .public), deleted \(report.deleted, privacy: .public), unchanged \(report.unchanged, privacy: .public), skipped \(String(describing: report.skipped), privacy: .public)")
            self.tooLarge = report.tooLarge
            if report.tooLarge { self.message = Self.tooLargeText }
            try await self.loadSize()
        }
    }

    /// Runs `operation`. When the key was changed on another device, loads scope and epoch again and tries once more; only
    /// a failure after that shows a message.
    private func recovering(_ operation: () async throws -> Void) async {
        do { try await operation() } catch AIAccessTransportError.epochMismatch {
            // The reload finds no scope when another device turned AI access off: then nothing is tried again.
            do { try await reload(); guard isOn else { return }; try await operation() } catch { await fail(error) }
        } catch { await fail(error) }
    }

    private func reload() async throws {
        guard let row = try await service.scope() else { try markOff(); return }
        try await adoptAndRepair(row)
        try await loadSize()
    }

    public func saveScope(_ new: AIAccessScope) async {
        guard isOn else { return }
        busy = true; defer { busy = false }
        var saved = false
        // The draft was made on this version: a retry after the epoch was reloaded keeps it, so a scope another device saved
        // meanwhile shows as a conflict and is not overwritten.
        let base = scopeVersion
        await recovering {
            switch try await self.reconciler(epoch: self.epoch).changeScope(new, basedOn: base) {
            case .saved(let version):
                self.scope = new; self.scopeVersion = version; self.conflict = nil; self.tooLarge = false; self.message = nil
                saved = true
            case .conflict(let current, let version):
                self.scope = current; self.scopeVersion = version; self.conflict = current
            }
        }
        if saved { await syncNow() }
    }

    /// Tags as the person types them: separated by commas, semicolons or line breaks, never by spaces (a tag can have several
    /// words), with or without `#`.
    public nonisolated static func tags(from text: String) -> [String] {
        let noise = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "#"))
        return text.components(separatedBy: CharacterSet(charactersIn: ",;\n\r")).map { $0.trimmingCharacters(in: noise) }.filter { !$0.isEmpty }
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
        guard isEntitled else { requirement = Self.requirementText; approval = .none; return }
        busy = true; defer { busy = false }
        do {
            let got = try await service.approve(code: code, write: write)
            // Cancelled or replaced while the service answered: the answer belongs to a request nobody is looking at.
            guard case .review(let current) = approval, current == code else { return }
            let shownAt = now()
            let minutes = max(0, Int(shownAt.timeIntervalSince1970) - got.started) / 60
            approval = .number(NumberScreen(code: code, client: got.client, redirectHost: got.redirectHost, number: got.number, write: write,
                                            startedMinutesAgo: minutes, shownAt: shownAt))
        } catch {
            guard case .review(let current) = approval, current == code else { return }
            approval = .failed(Self.text(for: error))
        }
    }

    public func cancelApproval() { approval = .none }

    /// Asks once; sends `finish` only when the service says the number was typed in, and only inside the five minutes.
    public func pollApproval() async {
        // The poll of the number screen and the app coming to the front must not both send `finish` for one code.
        guard !checkingApproval else { return }
        checkingApproval = true; defer { checkingApproval = false }
        guard case .number(let screen) = approval else { return }
        guard screen.secondsLeft(now: now()) > 0 else { approval = .expired; return }
        guard (try? await service.approvalState(code: screen.code)) == .confirmed else { return }
        // The person may have cancelled, or the time may have run out, while the answer was on its way.
        guard case .number(let current) = approval, current == screen, screen.secondsLeft(now: now()) > 0 else { return }
        do {
            grantsBeforeFinish = grants.count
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
        await settleGrants()
    }

    /// The service lists a new connection a moment after `finish`; looks again a few times until it is there.
    private func settleGrants() async {
        guard approval == .connected else { return }
        for _ in 0..<5 {
            if let latest = try? await service.grants() { grants = latest }
            if grants.count > grantsBeforeFinish { return }
            try? await pause(2)
        }
    }

    /// The app came to the front: a number confirmed meanwhile is finished now, inside its five minutes.
    public func appBecameActive() async {
        if case .number = approval { await pollApproval() }
    }

    // MARK: Connections, turning off, key change

    public func disconnect(grantId: String) async {
        do { try await service.revoke(grantId: grantId); grants = try await service.grants() } catch { await fail(error) }
    }

    public func turnOff() async {
        busy = true; defer { busy = false }
        do {
            try await service.turnOff()
            try markOff()
            onTurnedOff?()
        } catch { await fail(error) }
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
            await fail(error); return
        }
        // Past this point the service holds the new key: finish the job even if the person cancels now.
        await Task { @MainActor [self] in await finishKeyChange(newEpoch) }.value
    }

    public func cancelKeyChange() { keyTask?.cancel() }

    private func finishKeyChange(_ newEpoch: Int) async {
        do {
            epoch = newEpoch
            try settings.set(.aiAccessEpoch, to: newEpoch)
            // Another device may have saved the scope meanwhile: keep that one, opened with the key it was sealed under.
            var keep = scope
            var version = scopeVersion
            if let row = try await service.scope() {
                version = row.version
                if let current = try? AIAccessSeal.openScope(iv: row.iv, ct: row.ct, key: keys.copyKey(epoch: row.epoch), account: keys.accountId) { keep = current }
            }
            switch try await reconciler(epoch: newEpoch).changeScope(keep, basedOn: version) {
            case .saved(let v): scope = keep; scopeVersion = v
            case .conflict(let current, let v): scope = current; scopeVersion = v; conflict = current
            }
            grants = []
            await syncNow()
        } catch { await fail(error) }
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

    private func fail(_ error: Error) async {
        message = Self.text(for: error)
        // A 402 means the service does not see a subscription: ask for the state now, whatever the last check was.
        if case AIAccessTransportError.subscriptionRequired = error { await checkSubscription(force: true) }
    }

    static func text(for error: Error) -> String {
        switch error {
        case AIAccessTransportError.subscriptionRequired: return requirementText
        case AIAccessTransportError.tooLarge, AIAccessTransportError.noteTooLarge: return tooLargeText
        case AIAccessTransportError.epochMismatch: return "The key was changed on another device. Try again in a moment."
        case let e as AIAccessInboxError: return e.errorDescription ?? tryAgainText
        default: return tryAgainText
        }
    }
}
