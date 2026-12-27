// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation
import Testing
@testable import TheoNotesCore

/// The service as the settings screens see it: the copy of the fake server, a scripted approval and call counters.
final class FakeAIAccessService: AIAccessService, @unchecked Sendable {
    let server: FakeAIAccessServer
    let inbox: FakeInboxServer
    private let lock = NSLock()
    private var _calls = 0
    private var _approves: [(code: String, write: Bool)] = []
    private var _finishes: [(code: String, epoch: Int)] = []
    private var _state: AIAccessApprovalState = .waiting
    private var _turnOffs = 0
    private var _changeKeys = 0
    private var _grants: [AIAccessGrant] = []
    private var _revoked: [String] = []
    private var _licenceCalls = 0
    private var _redeemed: [String] = []
    private var _answer: Result<AIAccessSubscription, AIAccessTransportError> = .success(AIAccessSubscription(state: .none, until: nil, deleteAfter: nil))
    private var _redeemAnswer: Result<AIAccessSubscription, AIAccessTransportError> = .success(AIAccessSubscription(state: .none, until: nil, deleteAfter: nil))
    private var _putFailure: (error: AIAccessTransportError, times: Int)?
    var approval = AIAccessApproval(client: "Claude", redirectHost: "claude.ai", started: 1_800_000_000, number: "123456")

    init(server: FakeAIAccessServer = FakeAIAccessServer(), inbox: FakeInboxServer = FakeInboxServer()) { self.server = server; self.inbox = inbox }

    var calls: Int { lock.withLock { _calls } }
    var approves: [(code: String, write: Bool)] { lock.withLock { _approves } }
    var finishes: [(code: String, epoch: Int)] { lock.withLock { _finishes } }
    var turnOffs: Int { lock.withLock { _turnOffs } }
    var changeKeys: Int { lock.withLock { _changeKeys } }
    var revoked: [String] { lock.withLock { _revoked } }
    var licenceCalls: Int { lock.withLock { _licenceCalls } }
    var redeemed: [String] { lock.withLock { _redeemed } }
    func answer(_ r: Result<AIAccessSubscription, AIAccessTransportError>) { lock.withLock { _answer = r } }
    func redeemAnswer(_ r: Result<AIAccessSubscription, AIAccessTransportError>) { lock.withLock { _redeemAnswer = r } }
    /// The next `n` uploads fail with `error`.
    func failPuts(_ error: AIAccessTransportError, times n: Int) { lock.withLock { _putFailure = (error, n) } }
    func setState(_ s: AIAccessApprovalState) { lock.withLock { _state = s } }
    func setGrants(_ g: [AIAccessGrant]) { lock.withLock { _grants = g } }
    /// The next `n` reads of the connections answer with none yet, as the server does just after `finish`.
    func hideGrants(reads n: Int) { lock.withLock { _hiddenGrantReads = n } }
    private var _hiddenGrantReads = 0
    private func count() { lock.withLock { _calls += 1 } }

    func scope() async throws -> AIAccessScopeRow? { count(); return try await server.readScope() }
    /// The next scope write fails with `epochMismatch`.
    func failNextScopePut() { lock.withLock { _failScopePut = true } }
    private var _failScopePut = false
    func putScope(_ row: AIAccessScopeRow, ifVersion: Int) async throws -> Int {
        count()
        if lock.withLock({ let f = _failScopePut; _failScopePut = false; return f }) { throw AIAccessTransportError.epochMismatch }
        return try await server.writeScope(row, ifVersion: ifVersion)
    }
    func versions() async throws -> (epoch: Int, scopeVersion: Int, notes: [String: String], bytes: Int) { count(); return await server.listVersions() }
    func put(id: String, v: String, iv: Data, ct: Data, epoch: Int, scopeVersion: Int) async throws {
        count()
        let failure: AIAccessTransportError? = lock.withLock {
            guard let f = _putFailure, f.times > 0 else { return nil }
            _putFailure = (f.error, f.times - 1); return f.error
        }
        if let failure { throw failure }
        try await server.putNote(id: id, v: v, iv: iv, ct: ct, epoch: epoch, scopeVersion: scopeVersion)
    }
    func delete(id: String, scopeVersion: Int) async throws { count(); try await server.deleteNote(id: id, scopeVersion: scopeVersion) }
    func claimInbox(device: String, max: Int) async throws -> [AIAccessInboxItem] { count(); return try await inbox.claim(device: device, max: max) }
    func ack(device: String, ids: [String]) async throws { count(); await inbox.acknowledge(device: device, ids: ids) }
    func currentEpoch() async throws -> Int? { count(); return try await scope()?.epoch }
    func changeKey() async throws -> Int { count(); lock.withLock { _changeKeys += 1 }; return await server.bumpEpoch() }
    /// `approve` waits for this gate once it is set.
    func holdApprove(_ gate: Gate) { lock.withLock { _approveGate = gate } }
    private var _approveGate: Gate?
    func approve(code: String, write: Bool) async throws -> AIAccessApproval {
        count(); lock.withLock { _approves.append((code, write)) }
        if let gate = lock.withLock({ let g = _approveGate; _approveGate = nil; return g }) { await gate.wait() }
        return approval
    }
    func approvalState(code: String) async throws -> AIAccessApprovalState { count(); return lock.withLock { _state } }
    /// `finish` waits for this gate once it is set.
    func holdFinish(_ gate: Gate) { lock.withLock { _finishGate = gate } }
    private var _finishGate: Gate?
    func finish(code: String, keys: AIAccessKeys, epoch: Int) async throws {
        count()
        let gate = lock.withLock { _finishes.append((code, epoch)); return _finishGate }
        await gate?.wait()
    }
    func grants() async throws -> [AIAccessGrant] {
        count()
        return lock.withLock {
            if _hiddenGrantReads > 0 { _hiddenGrantReads -= 1; return [] }
            return _grants
        }
    }
    func revoke(grantId: String) async throws { count(); lock.withLock { _revoked.append(grantId) } }
    func redeem(key: String) async throws -> AIAccessSubscription {
        lock.withLock { _licenceCalls += 1; _redeemed.append(key) }
        let r = lock.withLock { _redeemAnswer }
        if case .success(let s) = r { lock.withLock { _answer = .success(s) } }
        return try r.get()
    }
    func subscription() async throws -> AIAccessSubscription { lock.withLock { _licenceCalls += 1 }; return try lock.withLock { _answer }.get() }
    func turnOff() async throws { count(); lock.withLock { _turnOffs += 1 }; await server.dropScope() }
}

@MainActor
struct ModelRig {
    let device: AIAccessDevice
    let service: FakeAIAccessService
    let clock = FakeClock()
    let model: AIAccessSettingsModel

    let licenceKeys: any AIAccessSecretStore
    static let ends = Date(timeIntervalSince1970: 1_900_000_000)

    init(active: Bool = true, service: FakeAIAccessService = FakeAIAccessService(), seed: SymmetricKey = AIAccessKeysTests.seed,
         gate: any AIAccessSyncGate = AIAccessNoSyncGate(), licenceKeys: any AIAccessSecretStore = AIAccessMemorySecret()) throws {
        self.licenceKeys = licenceKeys
        self.service = service
        if active { service.answer(.success(AIAccessSubscription(state: .active, until: Self.ends, deleteAfter: nil))) }
        device = try AIAccessDevice(server: service.server, seed: seed)
        let clock = self.clock
        model = AIAccessSettingsModel(db: device.db, store: device.store, service: service, keys: AIAccessKeys(seed: seed), licenceKeys: licenceKeys, gate: gate,
                                      now: { clock.now }, pause: { clock.sleep($0) })
    }
}

/// iCloud sync where the short waits of a settings action give up (no recent pull); a long wait ends when the test says a pull came.
actor LatePullGate: AIAccessSyncGate {
    private let pull = Gate()
    private var current = AIAccessSyncStatus.iCloud
    private var pulled = false
    func status() async -> AIAccessSyncStatus { current }
    func waitForCompletedPull(since: Date, timeout: TimeInterval) async -> Bool {
        if timeout <= 60 { return false }
        await pull.wait()
        return pulled
    }
    func pullCompleted() async { pulled = true; await pull.open() }
    /// The person switches iCloud sync off: no pull will come, and the long wait ends without one.
    func switchSyncOff() async { current = .off; await pull.open() }
}

private final class ModelBundleToken {}

@MainActor @Suite(.serialized) struct AIAccessSettingsModelTests {
    static let code = "ABCD2345"

    private func connected() async throws -> ModelRig {
        let rig = try ModelRig()
        await rig.model.refresh()
        await rig.model.turnOn()
        return rig
    }

    // MARK: A choice saved while no pull is recent

    @Test func aSavedChoiceWhosePullWaitExpiresRemovesAtOnceAndUploadsWhenAPullCompletes() async throws {
        let gate = LatePullGate()
        let rig = try ModelRig(gate: gate)
        await rig.model.refresh()
        let early = try rig.device.note("# Early\nbody #ai")
        let late = try rig.device.note("# Late\nbody")
        await rig.model.turnOn()
        #expect(await rig.service.server.listVersions().notes.isEmpty, "no pull yet: nothing is uploaded")
        await rig.model.saveScope(AIAccessScope(allNotes: false, onlyTags: ["ai"], excludeTags: []))
        #expect(rig.model.message == AIAccessSettingsModel.waitingForICloudText)
        await gate.pullCompleted()
        for _ in 0..<400 where await rig.service.server.listVersions().notes.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        let ids = Set(await rig.service.server.listVersions().notes.keys)
        #expect(ids == [early.id])
        #expect(!ids.contains(late.id))
    }

    @Test func aPendingRunGoesAheadWhenTheSyncIsSwitchedOffMeanwhile() async throws {
        let gate = LatePullGate()
        let rig = try ModelRig(gate: gate)
        await rig.model.refresh()
        let early = try rig.device.note("# Early\nbody")
        await rig.model.turnOn()
        await rig.model.saveScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []))
        #expect(await rig.service.server.listVersions().notes.isEmpty)
        await gate.switchSyncOff()
        for _ in 0..<400 where await rig.service.server.listVersions().notes.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        #expect(Set(await rig.service.server.listVersions().notes.keys) == [early.id])
    }

    // MARK: Hidden until launch and without a subscription

    @Test func withoutASubscriptionTheRequirementShowsAndTheServiceIsNeverCalled() async throws {
        let rig = try ModelRig(active: false)
        await rig.model.refresh()
        await rig.model.turnOn()
        rig.model.beginApproval(code: Self.code)
        await rig.model.approve(write: false)
        #expect(rig.model.requirement == "AI access requires an active subscription.")
        #expect(rig.model.isOn == false)
        #expect(rig.service.calls == 0, "only the subscription is asked, nothing of the copy")
        #expect(rig.service.licenceCalls == 1)
    }

    @Test func theBuildFlagIsOffUnlessTheBuildSaysYes() {
        let key = AIAccessAvailability.infoKey
        #expect(AIAccessAvailability.isAvailable(infoDictionary: nil) == false)
        #expect(AIAccessAvailability.isAvailable(infoDictionary: [key: "NO"]) == false)
        #expect(AIAccessAvailability.isAvailable(infoDictionary: [key: "$(THEONOTES_AI_ACCESS)"]) == false)
        #expect(AIAccessAvailability.isAvailable(infoDictionary: [key: "yes"]) == false)
        #expect(AIAccessAvailability.isAvailable(infoDictionary: [key: "YES"]) == true)
        #expect(AIAccessAvailability.isAvailable(bundle: Bundle(for: ModelBundleToken.self)) == false)
    }

    @Test func theApprovalLinkDoesNothingInABuildWithoutTheFlag() throws {
        let url = try #require(URL(string: "theonotes://ai-approve?code=ABCD2345"))
        #expect(AIAccessAvailability.approvalCode(from: url, infoDictionary: [:]) == nil)
        #expect(AIAccessAvailability.approvalCode(from: url, infoDictionary: [AIAccessAvailability.infoKey: "YES"]) == "ABCD2345")
        for bad in ["theonotes://ai-approve?code=abcd2345", "theonotes://ai-approve?code=ABCD234", "theonotes://ai-approve", "theonotes://open?code=ABCD2345",
                    "https://ai-approve/?code=ABCD2345", "theonotes://ai-approve?code=ABCD0O11"] {
            #expect(AIAccessAvailability.approvalCode(from: try #require(URL(string: bad))) == nil, "\(bad)")
        }
    }

    @Test func onlyTheDevIdentityCanChangeTheAddress() {
        let env = [AIAccessAvailability.addressEnvironmentKey: "http://127.0.0.1:8787"]
        #expect(AIAccessAvailability.baseURL(identity: .production, environment: env) == AIAccessAvailability.serviceURL)
        #expect(AIAccessAvailability.baseURL(identity: .dev, environment: [:]) == AIAccessAvailability.serviceURL)
        #expect(AIAccessAvailability.baseURL(identity: .dev, environment: env).absoluteString == "http://127.0.0.1:8787")
        #expect(AIAccessAvailability.baseURL(identity: .dev, environment: [AIAccessAvailability.addressEnvironmentKey: "https://staging.example.org"]).host == "staging.example.org")
        // Plain http only for this Mac.
        #expect(AIAccessAvailability.baseURL(identity: .dev, environment: [AIAccessAvailability.addressEnvironmentKey: "http://example.org"]) == AIAccessAvailability.serviceURL)
        #expect(AIAccessAvailability.serviceURL.absoluteString == "https://ai.theonotes.app")
    }

    // MARK: Turning on and the scope

    @Test func turningOnSharesOnlyTheTagsTheUserChooses() async throws {
        let rig = try await connected()
        #expect(rig.model.isOn)
        #expect(rig.model.scope == AIAccessScope(allNotes: false, onlyTags: [], excludeTags: []))
        #expect(rig.model.scopeVersion == 1)
    }

    @Test func savingAScopeUploadsTheNotesInIt() async throws {
        let rig = try await connected()
        try rig.device.note("Shared #ai\nbody")
        try rig.device.note("Private\nbody")
        await rig.model.saveScope(AIAccessScope(allNotes: false, onlyTags: ["ai"], excludeTags: []))
        #expect(rig.model.scopeVersion == 2)
        #expect(rig.model.copyNotes == 1)
        #expect(rig.model.conflict == nil)
    }

    @Test func aScopeConflictShowsTheOtherDevicesChoiceAndAsksAgain() async throws {
        let rig = try await connected()
        // Another device saves first, from version 1.
        let other = AIAccessReconciler(db: rig.device.db, keys: AIAccessKeys(seed: AIAccessKeysTests.seed), epoch: 1, transport: FakeAIAccessTransport(server: rig.service.server))
        _ = try await other.changeScope(AIAccessScope(allNotes: false, onlyTags: ["work"], excludeTags: []), basedOn: 1)
        await rig.model.saveScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []))
        #expect(rig.model.conflict == AIAccessScope(allNotes: false, onlyTags: ["work"], excludeTags: []))
        #expect(rig.model.scope == rig.model.conflict)
        #expect(rig.model.scopeVersion == 2)
        // Asking again, from the current choice, saves.
        await rig.model.saveScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []))
        #expect(rig.model.conflict == nil)
        #expect(rig.model.scope.allNotes)
        #expect(rig.model.scopeVersion == 3)
    }

    @Test func keysComeFromTheSyncSeedOnlyWhenThereIsOne() throws {
        let seed = Data((0..<32).map { UInt8($0) })
        let keys = try #require(AIAccessSeedSource.keys(accountId: "acct") { $0 == "acct" ? seed : nil })
        #expect(keys.accountId == AIAccessKeys(seed: AIAccessKeysTests.seed).accountId)
        #expect(AIAccessSeedSource.keys(accountId: nil) { _ in seed } == nil)
        #expect(AIAccessSeedSource.keys(accountId: "other") { $0 == "acct" ? seed : nil } == nil)
        #expect(AIAccessSeedSource.keys(accountId: "acct") { _ in Data(count: 5) } == nil)
        #expect(AIAccessSeedSource.keys(accountId: "acct") { _ in throw AIAccessTransportError.network } == nil)
    }

    @Test func tagsAreReadFromTypedText() {
        #expect(AIAccessSettingsModel.tags(from: "#ai, work; #Ideas/new\n") == ["ai", "work", "Ideas/new"])
        // A tag may have several words: only commas, semicolons and line breaks separate tags.
        #expect(AIAccessSettingsModel.tags(from: "#my private#, work\n  Ideas / New  ") == ["my private", "work", "Ideas / New"])
        #expect(AIAccessSettingsModel.tags(from: " , ,") == [])
    }

    @Test func aCopyOverTheCapSaysToChooseFewerTags() async throws {
        let rig = try await connected()
        await rig.service.server.setMaxNotes(1)
        try rig.device.note("One #ai")
        try rig.device.note("Two #ai")
        await rig.model.saveScope(AIAccessScope(allNotes: false, onlyTags: ["ai"], excludeTags: []))
        #expect(rig.model.tooLarge)
        #expect(rig.model.message == "Too large to share all; choose fewer tags.")
    }

    // MARK: Approval and the number

    @Test func approveShowsClientHostStartTimeAndTheNumberAndSendsNoKey() async throws {
        let rig = try await connected()
        rig.model.beginApproval(code: Self.code)
        guard case .review(let code) = rig.model.approval else { Issue.record("expected the review sheet"); return }
        #expect(code == Self.code)
        await rig.model.approve(write: true)
        guard case .number(let shown) = rig.model.approval else { Issue.record("expected the number screen"); return }
        #expect(shown.client == "Claude" && shown.redirectHost == "claude.ai" && shown.number == "123456")
        #expect(shown.write)
        #expect(rig.service.approves.map(\.code) == [Self.code])
        #expect(rig.service.approves.map(\.write) == [true])
        #expect(rig.service.finishes.isEmpty)
    }

    @Test func startedMinutesAgoReadsFromTheServiceTime() async throws {
        let rig = try await connected()
        rig.service.approval = AIAccessApproval(client: "Claude", redirectHost: "claude.ai", started: 1_800_000_000 - 130, number: "123456")
        rig.model.beginApproval(code: Self.code)
        await rig.model.approve(write: false)
        guard case .number(let shown) = rig.model.approval else { Issue.record("expected the number screen"); return }
        #expect(shown.startedMinutesAgo == 2)
        #expect(shown.secondsLeft(now: rig.clock.now) == 300)
        rig.clock.sleep(100)
        #expect(shown.secondsLeft(now: rig.clock.now) == 200)
    }

    @Test func connectionsAppearEvenWhenTheServerListsThemAfterFinish() async throws {
        let rig = try await connected()
        rig.service.setGrants([AIAccessGrant(id: "g1", client: "Claude", created: 1_800_000_000, lastUsed: nil)])
        rig.service.hideGrants(reads: 2)
        rig.model.beginApproval(code: Self.code)
        await rig.model.approve(write: false)
        rig.service.setState(.confirmed)
        await rig.model.poll()
        #expect(rig.model.approval == .connected)
        #expect(rig.model.grants.map(\.id) == ["g1"])
    }

    @Test func connectionsAreReadAgainWhenAskedAndOnlyWhileOn() async throws {
        let rig = try await connected()
        #expect(rig.model.grants.isEmpty)
        rig.service.setGrants([AIAccessGrant(id: "g1", client: "Claude", created: 1_800_000_000, lastUsed: nil)])
        await rig.model.refreshConnections()
        #expect(rig.model.grants.map(\.id) == ["g1"])
    }

    @Test func twoChecksAtOnceSendFinishOnlyOnce() async throws {
        let rig = try await connected()
        rig.model.beginApproval(code: Self.code)
        await rig.model.approve(write: false)
        rig.service.setState(.confirmed)
        let gate = Gate()
        rig.service.holdFinish(gate)
        let first = Task { await rig.model.pollApproval() }
        while rig.service.finishes.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        let opener = Task { try? await Task.sleep(nanoseconds: 200_000_000); await gate.open() }
        await rig.model.appBecameActive()
        await opener.value
        await first.value
        #expect(rig.service.finishes.count == 1)
        #expect(rig.model.approval == .connected)
    }

    @Test func anApprovalAnswerForACanceledRequestIsDiscarded() async throws {
        let rig = try await connected()
        let gate = Gate()
        rig.service.holdApprove(gate)
        rig.model.beginApproval(code: Self.code)
        let pending = Task { await rig.model.approve(write: false) }
        while rig.service.approves.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        rig.model.cancelApproval()
        await gate.open()
        await pending.value
        #expect(rig.model.approval == .none)
    }

    @Test func finishIsSentOnlyAfterTheNumberWasConfirmed() async throws {
        let rig = try await connected()
        rig.model.beginApproval(code: Self.code)
        await rig.model.approve(write: false)
        rig.service.setState(.approved)
        await rig.model.pollApproval()
        #expect(rig.service.finishes.isEmpty)
        rig.service.setState(.confirmed)
        await rig.model.pollApproval()
        #expect(rig.service.finishes.map(\.code) == [Self.code])
        #expect(rig.service.finishes.map(\.epoch) == [1])
        #expect(rig.model.approval == .connected)
        // Once is enough.
        await rig.model.pollApproval()
        #expect(rig.service.finishes.count == 1)
    }

    @Test func aVictimWhoNeverConfirmsNeverSendsFinishAndTheSheetExpiresAfterFiveMinutes() async throws {
        let rig = try await connected()
        rig.model.beginApproval(code: Self.code)
        await rig.model.approve(write: false)
        rig.service.setState(.approved)
        rig.clock.sleep(299)
        await rig.model.pollApproval()
        if case .number = rig.model.approval {} else { Issue.record("still waiting at 299 s") }
        rig.clock.sleep(2)
        let before = rig.service.calls
        await rig.model.pollApproval()
        #expect(rig.model.approval == .expired)
        // Even a late "confirmed" is ignored: nothing is asked of the service and finish is never sent.
        rig.service.setState(.confirmed)
        await rig.model.pollApproval()
        #expect(rig.service.finishes.isEmpty)
        #expect(rig.service.calls == before)
    }

    @Test func confirmedWhileInTheBackgroundSendsFinishOnTheNextForeground() async throws {
        let rig = try await connected()
        rig.model.beginApproval(code: Self.code)
        await rig.model.approve(write: false)
        rig.service.setState(.confirmed)
        rig.clock.sleep(200)
        await rig.model.appBecameActive()
        #expect(rig.service.finishes.count == 1)
        #expect(rig.model.approval == .connected)
    }

    @Test func cancellingTheApprovalSendsNothing() async throws {
        let rig = try await connected()
        rig.model.beginApproval(code: Self.code)
        await rig.model.approve(write: false)
        rig.model.cancelApproval()
        rig.service.setState(.confirmed)
        await rig.model.pollApproval()
        #expect(rig.model.approval == .none)
        #expect(rig.service.finishes.isEmpty)
    }

    @Test func aBadCodeInALinkOpensNothing() async throws {
        let rig = try await connected()
        rig.model.beginApproval(code: "abc")
        #expect(rig.model.approval == .none)
    }

    // MARK: Connections, turning off, key change

    @Test func disconnectEndsOneConnection() async throws {
        let rig = try await connected()
        rig.service.setGrants([AIAccessGrant(id: "g1", client: "Claude", created: 1_800_000_000, lastUsed: nil)])
        await rig.model.refresh()
        #expect(rig.model.grants.map(\.id) == ["g1"])
        rig.service.setGrants([])
        await rig.model.disconnect(grantId: "g1")
        #expect(rig.service.revoked == ["g1"])
        #expect(rig.model.grants.isEmpty)
    }

    @Test func turningOffCallsTurnOffAndClearsLocalState() async throws {
        let rig = try await connected()
        await rig.model.saveScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []))
        await rig.model.turnOff()
        #expect(rig.service.turnOffs == 1)
        #expect(rig.model.isOn == false)
        #expect(rig.model.grants.isEmpty)
        #expect(rig.model.copyNotes == nil)
        #expect(try rig.device.known().isEmpty)
        #expect((try Settings(db: rig.device.db).value(.aiAccessOn)) == false)
    }

    @Test func changingTheKeyRewritesTheScopeWithTheNewKeyThenReconciles() async throws {
        let rig = try await connected()
        try rig.device.note("Shared #ai\nbody")
        await rig.model.saveScope(AIAccessScope(allNotes: false, onlyTags: ["ai"], excludeTags: []))
        #expect(rig.model.copyNotes == 1)
        await rig.model.changeKey()
        #expect(rig.service.changeKeys == 1)
        #expect(rig.model.epoch == 2)
        let row = try #require(await rig.service.server.scopeRow)
        #expect(row.epoch == 2)
        let keys = AIAccessKeys(seed: AIAccessKeysTests.seed)
        let opened = try AIAccessSeal.openScope(iv: row.iv, ct: row.ct, key: keys.copyKey(epoch: 2), account: keys.accountId)
        #expect(opened.onlyTags == ["ai"])
        #expect(rig.model.copyNotes == 1)
        #expect(await rig.service.server.listVersions().notes.count == 1)
        #expect(rig.model.keyChange == .idle)
    }

    @Test func changingTheKeyKeepsTheScopeAnotherDeviceSavedMeanwhile() async throws {
        let rig = try await connected()
        await rig.model.saveScope(AIAccessScope(allNotes: false, onlyTags: ["ai"], excludeTags: []))
        let other = AIAccessScope(allNotes: false, onlyTags: ["ai"], excludeTags: ["secret"])
        let version = try #require(await rig.service.server.scopeRow).version
        let keys = AIAccessKeys(seed: AIAccessKeysTests.seed)
        _ = try await AIAccessReconciler(db: rig.device.db, keys: keys, epoch: 1, transport: rig.service).changeScope(other, basedOn: version)
        await rig.model.changeKey()
        let row = try #require(await rig.service.server.scopeRow)
        let opened = try AIAccessSeal.openScope(iv: row.iv, ct: row.ct, key: keys.copyKey(epoch: row.epoch), account: keys.accountId)
        #expect(opened.excludeTags == ["secret"])
        #expect(rig.model.scope.excludeTags == ["secret"])
    }

    @Test func aKeyChangeWhoseScopeRewriteFailedIsFinishedWhenTheSettingsOpenAgain() async throws {
        let rig = try await connected()
        await rig.model.saveScope(AIAccessScope(allNotes: false, onlyTags: ["ai"], excludeTags: []))
        await rig.service.failNextScopePut()
        await rig.model.changeKey()
        let stale = try #require(await rig.service.server.scopeRow)
        let serverEpoch = try await rig.service.versions().epoch
        #expect(stale.epoch < serverEpoch)
        await rig.model.refresh()
        let row = try #require(await rig.service.server.scopeRow)
        #expect(row.epoch == serverEpoch)
        let keys = AIAccessKeys(seed: AIAccessKeysTests.seed)
        let opened = try AIAccessSeal.openScope(iv: row.iv, ct: row.ct, key: keys.copyKey(epoch: row.epoch), account: keys.accountId)
        #expect(opened.onlyTags == ["ai"])
        #expect(rig.model.epoch == serverEpoch)
        await rig.model.reconcileCopy()
        #expect(rig.model.epoch == serverEpoch)
    }

    @Test func aDraftBasedOnAnOlderScopeDoesNotOverwriteWhatAnotherDeviceSavedWithAKeyChange() async throws {
        let rig = try await connected()
        let keys = AIAccessKeys(seed: AIAccessKeysTests.seed)
        let version = try #require(await rig.service.server.scopeRow).version
        let e = await rig.service.server.bumpEpoch()
        let stricter = AIAccessScope(allNotes: false, onlyTags: ["ai"], excludeTags: ["secret"])
        _ = try await AIAccessReconciler(db: rig.device.db, keys: keys, epoch: e, transport: rig.service).changeScope(stricter, basedOn: version)
        await rig.model.saveScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []))
        let row = try #require(await rig.service.server.scopeRow)
        let opened = try AIAccessSeal.openScope(iv: row.iv, ct: row.ct, key: keys.copyKey(epoch: row.epoch), account: keys.accountId)
        #expect(opened == stricter)
        #expect(rig.model.conflict == stricter)
    }

    @Test func aRunThatSkipsBecauseTheKeyChangedElsewhereReloadsTheEpoch() async throws {
        let rig = try await connected()
        let keys = AIAccessKeys(seed: AIAccessKeysTests.seed)
        let version = try #require(await rig.service.server.scopeRow).version
        let e = await rig.service.server.bumpEpoch()
        _ = try await AIAccessReconciler(db: rig.device.db, keys: keys, epoch: e, transport: rig.service)
            .changeScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []), basedOn: version)
        #expect(rig.model.epoch == 1)
        await rig.model.reconcileCopy()
        #expect(rig.model.epoch == e)
        #expect(rig.model.message == nil)
    }

    @Test func aKeyChangeThatWaitsLongerThanALeaseSaysTryAgainInAFewMinutes() async throws {
        let rig = try await connected()
        let item = AIAccessInboxItem(id: "i1", iv: Data(count: 12), ct: Data(count: 32), created: 1_800_000_000)
        await rig.service.inbox.add(item)
        // Another device holds the lease: this one claims nothing, and the service refuses.
        _ = try await rig.service.inbox.claim(device: "other", max: 1)
        let refusing = RefusingService(base: rig.service)
        let model = AIAccessSettingsModel(db: rig.device.db, store: rig.device.store, service: refusing, keys: AIAccessKeys(seed: AIAccessKeysTests.seed),
                                          now: { rig.clock.now }, pause: { rig.clock.sleep($0) })
        await model.refresh()
        await model.changeKey()
        #expect(model.message == "Notes from AI apps are still being delivered. Try again in a few minutes.")
        #expect(model.keyChange == .idle)
        #expect(rig.clock.elapsed >= 150)
    }

    @Test func cancellingAKeyChangeStopsTheWaitAndChangesNothing() async throws {
        let rig = try await connected()
        await rig.service.inbox.add(AIAccessInboxItem(id: "i1", iv: Data(count: 12), ct: Data(count: 32), created: 1_800_000_000))
        _ = try await rig.service.inbox.claim(device: "other", max: 1)
        let refusing = RefusingService(base: rig.service)
        let gate = Gate()
        let model = AIAccessSettingsModel(db: rig.device.db, store: rig.device.store, service: refusing, keys: AIAccessKeys(seed: AIAccessKeysTests.seed),
                                          now: { rig.clock.now },
                                          pause: { _ in await gate.open(); try await Task.sleep(nanoseconds: 60_000_000_000) })
        await model.refresh()
        let run = Task { await model.changeKey() }
        await gate.wait()
        #expect(model.keyChange == .waiting)
        model.cancelKeyChange()
        await run.value
        #expect(model.keyChange == .idle)
        #expect(model.message == nil)
        #expect(rig.service.changeKeys == 0)
        #expect(model.epoch == 1)
    }
}

/// A service that refuses the key change as long as an inbox entry waits.
final class RefusingService: AIAccessService, @unchecked Sendable {
    let base: FakeAIAccessService
    init(base: FakeAIAccessService) { self.base = base }
    func scope() async throws -> AIAccessScopeRow? { try await base.scope() }
    func putScope(_ row: AIAccessScopeRow, ifVersion: Int) async throws -> Int { try await base.putScope(row, ifVersion: ifVersion) }
    func versions() async throws -> (epoch: Int, scopeVersion: Int, notes: [String: String], bytes: Int) { try await base.versions() }
    func put(id: String, v: String, iv: Data, ct: Data, epoch: Int, scopeVersion: Int) async throws { try await base.put(id: id, v: v, iv: iv, ct: ct, epoch: epoch, scopeVersion: scopeVersion) }
    func delete(id: String, scopeVersion: Int) async throws { try await base.delete(id: id, scopeVersion: scopeVersion) }
    func claimInbox(device: String, max: Int) async throws -> [AIAccessInboxItem] { try await base.claimInbox(device: device, max: max) }
    func ack(device: String, ids: [String]) async throws { try await base.ack(device: device, ids: ids) }
    func currentEpoch() async throws -> Int? { try await base.currentEpoch() }
    func changeKey() async throws -> Int { throw AIAccessTransportError.inboxNotEmpty }
    func approve(code: String, write: Bool) async throws -> AIAccessApproval { try await base.approve(code: code, write: write) }
    func approvalState(code: String) async throws -> AIAccessApprovalState { try await base.approvalState(code: code) }
    func finish(code: String, keys: AIAccessKeys, epoch: Int) async throws { try await base.finish(code: code, keys: keys, epoch: epoch) }
    func grants() async throws -> [AIAccessGrant] { try await base.grants() }
    func revoke(grantId: String) async throws { try await base.revoke(grantId: grantId) }
    func turnOff() async throws { try await base.turnOff() }
    func redeem(key: String) async throws -> AIAccessSubscription { try await base.redeem(key: key) }
    func subscription() async throws -> AIAccessSubscription { try await base.subscription() }
}

actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func open() { isOpen = true; waiters.forEach { $0.resume() }; waiters = [] }
    func wait() async { if isOpen { return }; await withCheckedContinuation { waiters.append($0) } }
}
