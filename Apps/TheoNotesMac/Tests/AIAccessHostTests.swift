// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
import TheoNotesCore
@testable import TheoNotes

/// AI access from anywhere stays hidden in a build that does not offer it: no model, no address, and the approval link does nothing.
@MainActor
@Suite struct AIAccessHostTests {
    private func environment() throws -> AppEnvironment {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TheoNotesAIAccessHost-\(UUID().uuidString)", isDirectory: true)
        return try AppEnvironment(paths: AppPaths(root: root))
    }

    private let link = URL(string: "theonotes://ai-approve?code=ABCD2345")!

    @Test func aBuildWithoutTheSwitchMakesNothingAndIgnoresTheLink() async throws {
        let env = try environment()
        let host = AIAccessHost(database: env.database, store: env.store, infoDictionary: [:])
        #expect(host.receive(link) == false)
        #expect(host.presenting == false)
        await host.prepare()
        #expect(host.model == nil)
        #expect(host.waiting == nil)
    }

    private func host(_ env: AppEnvironment, own: AIAccessMemorySecret = AIAccessMemorySecret()) -> AIAccessHost {
        AIAccessHost(database: env.database, store: env.store, infoDictionary: [AIAccessAvailability.infoKey: "YES"],
                     ownKey: own, licenceKeys: AIAccessMemorySecret())
    }

    @Test func aMacWithoutSyncMakesItsOwnKeyOnFirstUseAndKeepsIt() async throws {
        let env = try environment()
        let own = AIAccessMemorySecret()
        let host = host(env, own: own)
        await host.prepare(refresh: false)
        #expect(host.model != nil)
        #expect(host.waiting == nil, "no \"turn on iCloud sync first\"")
        let first = try #require(try own.read())
        #expect(first.count == 32)
        let second = self.host(env, own: own)
        await second.prepare(refresh: false)
        #expect(try own.read() == first, "never overwritten")
    }

    @Test func closingTheApprovalWindowEndsPresentingAndLeavesNothingPending() async throws {
        let env = try environment()
        let host = host(env)
        await host.prepare(refresh: false)
        let model = try #require(host.model)
        host.presenting = true
        model.beginApproval(code: "ABCD2345")
        #expect(model.approval == .none, "AI access is off, so nothing is offered to approve")
        AIAccessWindow.closed(host: host)
        #expect(host.presenting == false)
        #expect(model.approval == .none)
    }

    @Test func aLaunchWithAIAccessOffMakesNoKeyNoModelAndNoRequest() async throws {
        let env = try environment()
        let own = AIAccessMemorySecret()
        let host = host(env, own: own)
        #expect(await host.trigger(.launch) == false)
        #expect(await host.trigger(.foreground) == false)
        #expect(host.model == nil)
        #expect(host.scheduler == nil)
        #expect(try own.read() == nil, "the Keychain item is made only when the person opens the settings")
    }

    private final class SyncBox: @unchecked Sendable {
        var on = false
        static let seed = Data(repeating: 5, count: 32)
    }

    @Test func syncTurnedOnWhileTheAppRunsMakesTheModelAgainWithTheSyncKey() async throws {
        let env = try environment()
        let own = AIAccessMemorySecret()
        let box = SyncBox()
        let host = AIAccessHost(database: env.database, store: env.store, infoDictionary: [AIAccessAvailability.infoKey: "YES"],
                                ownKey: own, licenceKeys: AIAccessMemorySecret(),
                                syncSource: { .init(on: box.on, accountId: "acc", seed: { _ in SyncBox.seed }) })
        await host.prepare(refresh: false)
        let first = try #require(host.model)
        #expect(try own.read() != nil, "opening the settings without sync made the own key")
        box.on = true
        await host.prepare(refresh: false)
        let second = try #require(host.model)
        #expect(second !== first, "made again with the sync key")
        #expect(try own.read() == nil, "the unused own key is let go")
    }

    @Test func aModelOfAnOwnKeyThatIsOnIsNotMadeAgainWhenSyncAppears() async throws {
        let env = try environment()
        let own = AIAccessMemorySecret()
        let box = SyncBox()
        let host = AIAccessHost(database: env.database, store: env.store, infoDictionary: [AIAccessAvailability.infoKey: "YES"],
                                ownKey: own, licenceKeys: AIAccessMemorySecret(),
                                syncSource: { .init(on: box.on, accountId: "acc", seed: { _ in SyncBox.seed }) })
        try Settings(db: env.database).set(.aiAccessOn, to: true)
        await host.prepare(refresh: false)
        let first = try #require(host.model)
        #expect(first.isOn)
        box.on = true
        await host.prepare(refresh: false)
        #expect(host.model === first)
        #expect(try own.read() != nil)
    }
}
