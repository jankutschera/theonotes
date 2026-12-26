// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import CryptoKit
import Foundation
import SwiftUI
import Testing
import TheoNotesCore
@testable import TheoNotes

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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TheoNotesAIScreens-\(UUID().uuidString)", isDirectory: true)
        let env = try AppEnvironment(paths: AppPaths(root: root))
        let keys = AIAccessKeys(seed: SymmetricKey(data: Data(repeating: 7, count: 32)))
        let model = AIAccessSettingsModel(db: env.database, store: env.store, service: StillService(), keys: keys, subscription: AIAccessFixedSubscription(active: true))
        await model.refresh()
        await model.turnOn()
        return model
    }

    private func render<V: View>(_ view: V, width: CGFloat, name: String, dark: Bool, size: DynamicTypeSize = .large) throws {
        let hosting = NSHostingView(rootView: view.frame(width: width).environment(\.dynamicTypeSize, size))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.height > 50)
        if let dir = ProcessInfo.processInfo.environment["THEONOTES_SCREENSHOT_DIR"],
           let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            // The view draws no background of its own: put it on the window colour of its appearance, so dark text colours show.
            let size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            let flat = NSImage(size: size)
            flat.lockFocus()
            var background = NSColor.white
            window.appearance?.performAsCurrentDrawingAppearance { background = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? .white }
            background.setFill()
            NSRect(origin: .zero, size: size).fill()
            NSImage(cgImage: rep.cgImage!, size: size).draw(in: NSRect(origin: .zero, size: size))
            flat.unlockFocus()
            if let tiff = flat.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            }
        }
        window.close()
    }

    @Test func settingsReviewAndNumberRender() async throws {
        let m = try await model()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TheoNotesAIHost-\(UUID().uuidString)", isDirectory: true)
        let env = try AppEnvironment(paths: AppPaths(root: root))
        let host = AIAccessHost(database: env.database, store: env.store, infoDictionary: [:])
        host.use(model: m)
        for dark in [false, true] {
            let tag = dark ? "dark" : "light"
            try render(Form { AIAccessSettingsSections(host: host) }.formStyle(.grouped), width: 500, name: "mac-settings-\(tag)", dark: dark)
            m.beginApproval(code: "GPPRVXNB")
            try render(AIAccessApprovalView(model: m, close: {}), width: 420, name: "mac-approve-\(tag)", dark: dark)
            if !dark { try render(AIAccessApprovalView(model: m, close: {}), width: 420, name: "mac-approve-large-text", dark: false, size: .accessibility3) }
            await m.approve(write: false)
            try render(AIAccessApprovalView(model: m, close: {}), width: 420, name: "mac-number-\(tag)", dark: dark)
            m.cancelApproval()
        }
    }
}
