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
        #expect(host.needsSync == false)
    }

    @Test func aBuildWithTheSwitchButNoSyncKeyOffersNoModelAndSaysWhy() async throws {
        let env = try environment()
        let host = AIAccessHost(database: env.database, store: env.store, infoDictionary: [AIAccessAvailability.infoKey: "YES"])
        #expect(host.receive(link) == true)
        await host.prepare()
        #expect(host.model == nil)
        #expect(host.needsSync)
    }
}
