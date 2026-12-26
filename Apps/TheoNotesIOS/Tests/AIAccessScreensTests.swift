// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation
import SwiftUI
import Testing
import TheoNotesCore
import UIKit
@testable import BaerchenIOS

/// A service with nothing behind it, for drawing the screens.
private final class StillService: AIAccessService, @unchecked Sendable {
    var row: AIAccessScopeRow?
    func scope() async throws -> AIAccessScopeRow? { row }
    func putScope(_ row: AIAccessScopeRow, ifVersion: Int) async throws -> Int { self.row = AIAccessScopeRow(version: ifVersion + 1, epoch: row.epoch, iv: row.iv, ct: row.ct); return ifVersion + 1 }
    func versions() async throws -> (epoch: Int, scopeVersion: Int, notes: [String: String], bytes: Int) { (1, row?.version ?? 0, ["a": "1", "b": "2", "c": "3"], 18_000) }
    func put(id: String, v: String, iv: Data, ct: Data, epoch: Int, scopeVersion: Int) async throws {}
    func delete(id: String, scopeVersion: Int) async throws {}
    func claimInbox(device: String, max: Int) async throws -> [AIAccessInboxItem] { [] }
    func ack(device: String, ids: [String]) async throws {}
    func currentEpoch() async throws -> Int? { 1 }
    func changeKey() async throws -> Int { 2 }
    func approve(code: String, write: Bool) async throws -> AIAccessApproval {
        AIAccessApproval(client: "Claude", redirectHost: "claude.ai", started: Int(Date().timeIntervalSince1970) - 90, number: "482913")
    }
    func approvalState(code: String) async throws -> AIAccessApprovalState { .waiting }
    func finish(code: String, keys: AIAccessKeys, epoch: Int) async throws {}
    func grants() async throws -> [AIAccessGrant] { [AIAccessGrant(id: "g1", client: "Claude", created: 1_800_000_000, lastUsed: Int(Date().timeIntervalSince1970) - 600)] }
    func revoke(grantId: String) async throws {}
    func turnOff() async throws {}
}

@MainActor
@Suite struct AIAccessScreensTests {
    private func model() async throws -> AIAccessSettingsModel {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let db = try AppDatabase.inMemory()
        let keys = AIAccessKeys(seed: SymmetricKey(data: Data(repeating: 7, count: 32)))
        let model = AIAccessSettingsModel(db: db, store: NoteStore(db: db, notifier: nil, paths: paths), service: StillService(), keys: keys,
                                          subscription: AIAccessFixedSubscription(active: true))
        await model.refresh()
        await model.turnOn()
        return model
    }

    private func render<V: View>(_ view: V, name: String, dark: Bool, size: DynamicTypeSize = .large) throws {
        let width = UIScreen.main.bounds.width
        let content = view.frame(width: width, height: UIScreen.main.bounds.height).environment(\.dynamicTypeSize, size)
            .background(Color(uiColor: .systemBackground)).environment(\.colorScheme, dark ? .dark : .light)
        let controller = UIHostingController(rootView: content)
        controller.overrideUserInterfaceStyle = dark ? .dark : .light
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: controller.view.bounds).image { _ in
            controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
        }
        #expect(image.size.height > 50)
        if let dir = ProcessInfo.processInfo.environment["THEONOTES_SCREENSHOT_DIR"], let png = image.pngData() {
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        window.isHidden = true
    }

    @Test func settingsReviewAndNumberRender() async throws {
        let m = try await model()
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let db = try AppDatabase.inMemory()
        let host = AIAccessHost(database: db, store: NoteStore(db: db, notifier: nil, paths: paths), infoDictionary: [:])
        host.use(model: m)
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        for dark in [false, true] {
            let tag = dark ? "dark" : "light"
            try render(NavigationStack { Form { AIAccessSettingsSections(host: host) }.navigationTitle("AI Access") }, name: "\(device)-settings-\(tag)", dark: dark)
            m.beginApproval(code: "GPPRVXNB")
            try render(AIAccessApprovalView(model: m, close: {}), name: "\(device)-approve-\(tag)", dark: dark)
            if !dark { try render(AIAccessApprovalView(model: m, close: {}), name: "\(device)-approve-large-text", dark: false, size: .accessibility3) }
            await m.approve(write: false)
            try render(AIAccessApprovalView(model: m, close: {}), name: "\(device)-number-\(tag)", dark: dark)
            m.cancelApproval()
        }
    }
}
