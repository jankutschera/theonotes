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
}
