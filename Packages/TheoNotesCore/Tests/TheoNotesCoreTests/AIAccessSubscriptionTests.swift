// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation
import GRDB
import Testing
@testable import TheoNotesCore

@MainActor @Suite(.serialized) struct AIAccessSubscriptionTests {
    static let until = Date(timeIntervalSince1970: 1_899_973_800)      // 17 March 2030, 10:30 UTC: the same calendar day from UTC-10 to UTC+13
    static let deleteOn = Date(timeIntervalSince1970: 1_902_047_400)   // 10 April 2030, 10:30 UTC

    private func sub(_ state: AIAccessSubscription.State, until: Date? = AIAccessSubscriptionTests.until, delete: Date? = nil) -> AIAccessSubscription {
        AIAccessSubscription(state: state, until: until, deleteAfter: delete)
    }

    @Test func withoutASubscriptionTheRequirementShowsAndNothingElse() async throws {
        let rig = try ModelRig(active: false)
        await rig.model.refresh()
        #expect(rig.model.requirement == "AI access requires an active subscription.")
        #expect(rig.model.subscriptionLine == nil)
        #expect(rig.model.canManageSubscription == false)
        #expect(rig.model.isEntitled == false)
    }

    @Test func everyStateHasItsLine() async throws {
        let rig = try ModelRig(active: false)
        let cases: [(AIAccessSubscription, String, Bool)] = [
            (sub(.active), "Active until March 17, 2030", true),
            (sub(.ending), "Ends on March 17, 2030", true),
            (sub(.pastDue), "Payment failed. Access runs until March 17, 2030.", true),
            (sub(.ended, delete: Self.deleteOn), "Ended on March 17, 2030. The copy on our server is deleted on April 10, 2030.", false),
            (sub(.revoked, delete: Self.deleteOn), "Ended on March 17, 2030. The copy on our server is deleted on April 10, 2030.", false),
        ]
        for (state, line, entitled) in cases {
            rig.service.answer(.success(state))
            await rig.model.checkSubscription(force: true)
            #expect(rig.model.subscriptionLine == line)
            #expect(rig.model.canManageSubscription)
            #expect(rig.model.isEntitled == entitled)
            #expect((rig.model.requirement != nil) == !entitled)
        }
    }

    @Test func aPastDueSubscriptionStopsWorkingAfterItsDate() async throws {
        let rig = try ModelRig(active: false)
        rig.service.answer(.success(sub(.pastDue, until: rig.clock.now.addingTimeInterval(100))))
        await rig.model.checkSubscription(force: true)
        #expect(rig.model.isEntitled)
        rig.clock.sleep(200)
        #expect(rig.model.isEntitled == false)
    }

    @Test func pastedKeysLoseSpacesAndLineBreaksAnywhere() async throws {
        let rig = try ModelRig(active: false)
        rig.service.redeemAnswer(.success(sub(.active)))
        await rig.model.enterKey("  ABC DEF\n123\r\n456  \n")
        #expect(rig.service.redeemed == ["ABCDEF123456"])
        #expect(rig.model.subscription?.state == .active)
        #expect(rig.model.requirement == nil)
        #expect(rig.model.keyProblem == nil)
        #expect(rig.service.licenceCalls == 2, "redeem, then the state the service holds")
    }

    @Test func anEmptyPasteSendsNothing() async throws {
        let rig = try ModelRig(active: false)
        await rig.model.enterKey(" \n ")
        #expect(rig.service.licenceCalls == 0)
        #expect(rig.model.keyProblem == "This is not a valid key. Copy it again from your email.")
    }

    @Test func eachAnswerOfTheServiceHasItsWords() async throws {
        let rig = try ModelRig(active: false)
        let cases: [(AIAccessTransportError, String)] = [
            (.invalidKey, "This is not a valid key. Copy it again from your email."),
            (.licenceUnknown, "This key is not known yet. Try again in a minute."),
            (.licenceRevoked, "This subscription was refunded."),
            (.licenceMoveLimit, "This key was moved too often. Try again later or write to hello@theonotes.app."),
            (.licenceEnded, "This key belongs to a subscription that has ended."),
            (.licenceNotNewer(until: Self.until), "Your current subscription runs longer. Nothing was changed."),
            (.network, "Could not reach the service. Try again in a few minutes."),
        ]
        for (error, words) in cases {
            rig.service.redeemAnswer(.failure(error))
            await rig.model.enterKey("KEY-1")
            #expect(rig.model.keyProblem == words)
            #expect(rig.model.subscription == nil, "a refused key changes nothing")
        }
        #expect(try rig.licenceKeys.read() == nil, "a refused key is not kept")
    }

    @Test func theKeyIsKeptInTheKeychainAndNowhereElse() async throws {
        let rig = try ModelRig(active: false)
        rig.service.redeemAnswer(.success(sub(.active)))
        await rig.model.enterKey("SECRET-KEY-VALUE")
        #expect(try rig.licenceKeys.read() == Data("SECRET-KEY-VALUE".utf8))
        let remembered = try Settings(db: rig.device.db).value(.aiAccessLicence)
        #expect(!remembered.contains("SECRET"))
        #expect(rig.model.message == nil && rig.model.keyProblem == nil)
        let everything = try await rig.device.db.pool.read { db in
            try String.fetchAll(db, sql: "SELECT value FROM setting")
        }
        #expect(everything.allSatisfy { !$0.contains("SECRET") })
    }

    @Test func aFailedCheckKeepsTheLastStateAndNeverMeansEnded() async throws {
        let rig = try ModelRig(active: true)
        await rig.model.refresh()
        #expect(rig.model.isEntitled)
        for error in [AIAccessTransportError.network, .rateLimited, .server(status: 503), .tryAgainLater] {
            rig.service.answer(.failure(error))
            await rig.model.checkSubscription(force: true)
            #expect(rig.model.checkNote == "Can't check right now.")
            #expect(rig.model.subscription?.state == .active)
            #expect(rig.model.isEntitled)
        }
        rig.service.answer(.success(sub(.active)))
        await rig.model.checkSubscription(force: true)
        #expect(rig.model.checkNote == nil)
    }

    @Test func theLastStateSurvivesARestart() async throws {
        let rig = try ModelRig(active: true)
        await rig.model.refresh()
        let again = AIAccessSettingsModel(db: rig.device.db, store: rig.device.store, service: rig.service, keys: AIAccessKeys(seed: AIAccessKeysTests.seed),
                                          now: { rig.clock.now })
        #expect(again.subscription?.state == .active)
        #expect(again.isEntitled)
    }

    @Test func outsideTheSettingsTheServiceIsAskedAtMostOnceADay() async throws {
        let rig = try ModelRig(active: true)
        await rig.model.refresh()
        let base = rig.service.licenceCalls
        #expect(await rig.model.subscriptionActive())
        #expect(await rig.model.subscriptionActive())
        #expect(rig.service.licenceCalls == base, "asked a moment ago")
        rig.clock.sleep(86_401)
        #expect(await rig.model.subscriptionActive())
        #expect(rig.service.licenceCalls == base + 1)
    }

    @Test func aRefusalForMissingSubscriptionAsksAtOnceWhateverTheLastCheck() async throws {
        let rig = try await ModelRig(active: true).turnedOn()
        let base = rig.service.licenceCalls
        rig.service.failPuts(.subscriptionRequired, times: 1)
        rig.service.answer(.success(sub(.ended, delete: Self.deleteOn)))
        try rig.device.note("Shared\nbody")
        await rig.model.saveScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []))
        #expect(rig.service.licenceCalls == base + 1)
        #expect(rig.model.subscription?.state == .ended)
        #expect(rig.model.requirement == "AI access requires an active subscription.")
    }

    @Test func oneNotificationWhenTheStateFirstBecomesEnded() async throws {
        let rig = try ModelRig(active: true)
        var told = 0
        rig.model.onEnded = { told += 1 }
        await rig.model.refresh()
        #expect(told == 0)
        rig.service.answer(.success(sub(.ended, delete: Self.deleteOn)))
        await rig.model.checkSubscription(force: true)
        await rig.model.checkSubscription(force: true)
        #expect(told == 1)
        rig.service.answer(.success(sub(.active)))
        await rig.model.checkSubscription(force: true)
        rig.service.answer(.success(sub(.revoked, delete: Self.deleteOn)))
        await rig.model.checkSubscription(force: true)
        #expect(told == 2, "ended again after it was active")
    }

    @Test func aDeviceThatFirstSeesAnEndedSubscriptionSaysNothing() async throws {
        let rig = try ModelRig(active: false)
        var told = 0
        rig.model.onEnded = { told += 1 }
        rig.service.answer(.success(sub(.ended, delete: Self.deleteOn)))
        await rig.model.checkSubscription(force: true)
        #expect(told == 0)
    }

    @Test func aStoredKeyIsNeverBoundOnItsOwn() async throws {
        let rig = try ModelRig(active: false)
        try rig.licenceKeys.add(Data("STORED-KEY".utf8))
        rig.service.redeemAnswer(.success(sub(.active)))
        await rig.model.checkSubscription(force: true)
        #expect(rig.service.redeemed.isEmpty, "another Mac of the person would lose its subscription")
        #expect(rig.model.canUseStoredKey)
    }

    @Test func theButtonBindsTheStoredKeyToThisMac() async throws {
        let rig = try ModelRig(active: false)
        try rig.licenceKeys.add(Data("STORED-KEY".utf8))
        await rig.model.checkSubscription(force: true)
        rig.service.redeemAnswer(.success(sub(.active)))
        await rig.model.useStoredKey()
        #expect(rig.service.redeemed == ["STORED-KEY"])
        #expect(rig.model.subscription?.state == .active)
        #expect(rig.model.canUseStoredKey == false)
    }

    @Test func theButtonShowsTheSameErrorTextsAsTheKeyField() async throws {
        let rig = try ModelRig(active: false)
        try rig.licenceKeys.add(Data("STORED-KEY".utf8))
        await rig.model.checkSubscription(force: true)
        rig.service.redeemAnswer(.failure(.licenceMoveLimit))
        await rig.model.useStoredKey()
        #expect(rig.model.keyProblem == "This key was moved too often. Try again later or write to hello@theonotes.app.")
    }

    @Test func noButtonWithoutAStoredKeyOrWithASubscription() async throws {
        let rig = try ModelRig(active: false)
        await rig.model.checkSubscription(force: true)
        #expect(rig.model.canUseStoredKey == false)
        let active = try ModelRig(active: true)
        try active.licenceKeys.add(Data("STORED-KEY".utf8))
        await active.model.checkSubscription(force: true)
        #expect(active.model.canUseStoredKey == false)
    }

    @Test func aKeyThatCannotBeStoredLeavesTheOldOneInPlaceAndSaysSo() async throws {
        let store = FailingAddSecret(Data("OLD-KEY".utf8))
        let rig = try ModelRig(active: false, licenceKeys: store)
        rig.service.redeemAnswer(.success(sub(.active)))
        store.failAdds = true
        await rig.model.enterKey("NEW-KEY")
        #expect(try store.read() == Data("OLD-KEY".utf8))
        #expect(rig.model.keyProblem != nil)
    }

    // MARK: A key change on another device

    @Test func anEpochMismatchReloadsAndTriesAgainWithoutAMessage() async throws {
        let rig = try await ModelRig(active: true).turnedOn()
        try rig.device.note("Shared\nbody")
        let before = rig.service.calls
        rig.service.failPuts(.epochMismatch, times: 1)
        await rig.model.saveScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []))
        #expect(rig.model.message == nil)
        #expect(rig.service.calls > before + 3, "scope was read again")
        #expect(await rig.service.server.listVersions().notes.count == 1)
    }

    @Test func aReloadThatFindsAnotherDeviceTurnedItOffDoesNotTryAgain() async throws {
        let rig = try await ModelRig(active: true).turnedOn()
        // Another device turned AI access off while this write was on its way.
        rig.service.failNextScopePut()
        await rig.service.server.dropScope()
        await rig.model.saveScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []))
        #expect(rig.model.isOn == false)
        #expect(await rig.service.server.scopeRow == nil, "no scope was made on a service that was turned off")
    }

    @Test func aSecondEpochMismatchShowsAMessageWithoutAskingToCloseTheScreen() async throws {
        let rig = try await ModelRig(active: true).turnedOn()
        try rig.device.note("Shared\nbody")
        rig.service.failPuts(.epochMismatch, times: 2)
        await rig.model.saveScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []))
        #expect(rig.model.message == "The key was changed on another device. Try again in a moment.")
    }

    // MARK: Settings actions wait for iCloud like the scheduler does

    @Test func turningOnWithIcloudBehindUploadsNothingUntilAPullCompleted() async throws {
        let gate = FakeGate(.iCloud)
        let rig = try ModelRig(active: true, gate: gate)
        try rig.device.note("Shared\nbody")
        await gate.giveUp()
        await rig.model.refresh()
        await rig.model.turnOn()
        await rig.model.saveScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []))
        #expect(rig.model.isOn)
        #expect(await rig.service.server.listVersions().notes.isEmpty, "a library that may be behind must not replace the copy")
        #expect(rig.model.message == AIAccessSettingsModel.waitingForICloudText)
        await gate.completePull()
        await rig.model.syncNow()
        #expect(await rig.service.server.listVersions().notes.count == 1)
    }

    @Test func aKeyChangeWaitsForIcloudToo() async throws {
        let gate = FakeGate(.iCloud)
        await gate.completePull()
        let rig = try await ModelRig(active: true, gate: gate).turnedOn()
        try rig.device.note("Shared\nbody")
        await rig.model.saveScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []))
        #expect(await rig.service.server.listVersions().notes.count == 1)
        #expect(await gate.waits >= 1)
    }

    @Test func withTheSyncOfAPrivateServerNothingIsUploadedFromTheSettingsEither() async throws {
        let rig = try ModelRig(active: true, gate: FakeGate(.unsupported))
        try rig.device.note("Shared\nbody")
        await rig.model.refresh()
        await rig.model.turnOn()
        await rig.model.saveScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []))
        #expect(await rig.service.server.listVersions().notes.isEmpty)
        #expect(rig.model.message == AIAccessSettingsModel.unsupportedSyncText)
    }
}
extension ModelRig {
    @MainActor func turnedOn() async throws -> ModelRig {
        await model.refresh()
        await model.turnOn()
        return self
    }
}

@Suite struct AIAccessKeySourceTests {
    static let seed = Data(repeating: 7, count: 32)

    private func random() -> Data { Data(repeating: 9, count: 32) }

    @Test func aSyncKeyIsUsedWhenThereIsNoOwnKey() throws {
        let own = AIAccessMemorySecret()
        let r = AIAccessKeySource.resolve(syncOn: true, accountId: "acc", syncSeed: { _ in Self.seed }, own: own, random: random)
        guard case .keys(let keys, let isOwn) = r else { Issue.record("no keys"); return }
        #expect(isOwn == false)
        #expect(keys.accountId == AIAccessKeys(seed: SymmetricKey(data: Self.seed)).accountId)
        #expect(try own.read() == nil)
    }

    @Test func withoutSyncTheMacMakesItsOwnKeyOnceAndKeepsIt() throws {
        let own = AIAccessMemorySecret()
        let first = AIAccessKeySource.resolve(syncOn: false, accountId: nil, syncSeed: { _ in nil }, own: own, random: random)
        guard case .keys(let a, true) = first else { Issue.record("no own key"); return }
        #expect(try own.read()?.count == 32)
        let second = AIAccessKeySource.resolve(syncOn: false, accountId: nil, syncSeed: { _ in nil }, own: own, random: { Data(repeating: 1, count: 32) })
        guard case .keys(let b, true) = second else { Issue.record("no own key"); return }
        #expect(a.accountId == b.accountId, "never overwritten")
    }

    @Test func aDeviceWithItsOwnKeyStaysOnItWhenSyncIsTurnedOnLater() {
        let own = AIAccessMemorySecret(Data(repeating: 3, count: 32))
        let r = AIAccessKeySource.resolve(syncOn: true, accountId: "acc", syncSeed: { _ in Self.seed }, own: own, random: random)
        guard case .keys(let keys, true) = r else { Issue.record("left its own key"); return }
        #expect(keys.accountId == AIAccessKeys(seed: SymmetricKey(data: Data(repeating: 3, count: 32))).accountId)
    }

    @Test func withAIAccessOffTheSyncKeyWinsAndTheUnusedOwnKeyIsLetGo() throws {
        let own = AIAccessMemorySecret(Data(repeating: 3, count: 32))
        let r = AIAccessKeySource.resolve(syncOn: true, accountId: "acc", syncSeed: { _ in Self.seed }, own: own, featureOn: false, random: random)
        guard case .keys(let keys, false) = r else { Issue.record("kept the own key"); return }
        #expect(keys.accountId == AIAccessKeys(seed: SymmetricKey(data: Self.seed)).accountId)
        #expect(try own.read() == nil)
    }

    @Test func withAIAccessOffAndSyncOnButItsKeyNotHereAnUnusedOwnKeyIsNotReturned() throws {
        let own = AIAccessMemorySecret(Data(repeating: 3, count: 32))
        let r = AIAccessKeySource.resolve(syncOn: true, accountId: "acc", syncSeed: { _ in nil }, own: own, featureOn: false, random: random)
        guard case .waitingForSync = r else { Issue.record("returned a key"); return }
        #expect(try own.read() != nil)
    }

    @Test func withAIAccessOnAnOwnKeyStaysEvenWhenTheSyncKeyIsThere() throws {
        let own = AIAccessMemorySecret(Data(repeating: 3, count: 32))
        let r = AIAccessKeySource.resolve(syncOn: true, accountId: "acc", syncSeed: { _ in Self.seed }, own: own, featureOn: true, random: random)
        guard case .keys(_, true) = r else { Issue.record("left its own key"); return }
        #expect(try own.read() != nil)
    }

    @Test func withAIAccessOffAndNoSyncAnOwnKeyThatIsThereIsUsed() throws {
        let own = AIAccessMemorySecret(Data(repeating: 3, count: 32))
        let r = AIAccessKeySource.resolve(syncOn: false, accountId: nil, syncSeed: { _ in nil }, own: own, featureOn: false, random: random)
        guard case .keys(_, true) = r else { Issue.record("no own key"); return }
    }

    @Test func whileTheSyncKeyHasNotArrivedNothingIsMade() throws {
        let own = AIAccessMemorySecret()
        for account in [nil, "acc"] as [String?] {
            let r = AIAccessKeySource.resolve(syncOn: true, accountId: account, syncSeed: { _ in nil }, own: own, random: random)
            guard case .waitingForSync = r else { Issue.record("did not wait"); return }
        }
        #expect(try own.read() == nil)
    }

    @Test func anOwnKeyIsNeverOverwritten() throws {
        let own = AIAccessMemorySecret()
        try own.add(Data(repeating: 1, count: 32))
        #expect(throws: AIAccessSecretError.exists) { try own.add(Data(repeating: 2, count: 32)) }
        #expect(try own.read() == Data(repeating: 1, count: 32))
    }
}

/// A Keychain double whose `add` can be made to fail, as a locked or full Keychain does.
final class FailingAddSecret: AIAccessSecretStore, @unchecked Sendable {
    private let inner: AIAccessMemorySecret
    var failAdds = false
    init(_ value: Data? = nil) { inner = AIAccessMemorySecret(value) }
    func read() throws -> Data? { try inner.read() }
    func add(_ value: Data) throws {
        if failAdds { failAdds = false; throw AIAccessSecretError.keychain(status: -25308) }
        try inner.add(value)
    }
    func remove() throws { try inner.remove() }
}
