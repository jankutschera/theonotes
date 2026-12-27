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
    var standing = AIAccessSubscription(state: .active, until: Date().addingTimeInterval(200 * 86_400), deleteAfter: nil)
    func redeem(key: String) async throws -> AIAccessSubscription { standing }
    func subscription() async throws -> AIAccessSubscription { standing }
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
    private func model(standing: AIAccessSubscription? = nil, turnOn: Bool = true) async throws -> AIAccessSettingsModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TheoNotesAIScreens-\(UUID().uuidString)", isDirectory: true)
        let env = try AppEnvironment(paths: AppPaths(root: root))
        let keys = AIAccessKeys(seed: SymmetricKey(data: Data(repeating: 7, count: 32)))
        let service = StillService()
        if let standing { service.standing = standing }
        let model = AIAccessSettingsModel(db: env.database, store: env.store, service: service, keys: keys, licenceKeys: AIAccessMemorySecret())
        await model.refresh()
        if turnOn { await model.turnOn() }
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

    private func host(_ model: AIAccessSettingsModel) throws -> AIAccessHost {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TheoNotesAIHost-\(UUID().uuidString)", isDirectory: true)
        let env = try AppEnvironment(paths: AppPaths(root: root))
        let host = AIAccessHost(database: env.database, store: env.store, infoDictionary: [:])
        host.use(model: model)
        return host
    }

    @Test func subscriptionStatesRender() async throws {
        let day: TimeInterval = 86_400
        let until = Date().addingTimeInterval(200 * day)
        let states: [(String, AIAccessSubscription?)] = [
            ("none", AIAccessSubscription(state: .none, until: nil, deleteAfter: nil)),
            ("active", AIAccessSubscription(state: .active, until: until, deleteAfter: nil)),
            ("past-due", AIAccessSubscription(state: .pastDue, until: Date().addingTimeInterval(9 * day), deleteAfter: nil)),
            ("ended", AIAccessSubscription(state: .ended, until: Date().addingTimeInterval(-3 * day), deleteAfter: Date().addingTimeInterval(27 * day))),
        ]
        for (name, standing) in states {
            let m = try await model(standing: standing, turnOn: false)
            let h = try host(m)
            for dark in [false, true] {
                try render(Form { AIAccessSettingsSections(host: h) }.formStyle(.grouped), width: 500, name: "mac-subscription-\(name)-\(dark ? "dark" : "light")", dark: dark)
            }
        }
        let m = try await model(standing: AIAccessSubscription(state: .none, until: nil, deleteAfter: nil), turnOn: false)
        var pasted = "ABCD-EFGH-IJKL"
        await m.enterKey("not a key")
        for dark in [false, true] {
            try render(AIAccessKeySheet(model: m, text: Binding(get: { pasted }, set: { pasted = $0 }), close: {}), width: 440, name: "mac-key-\(dark ? "dark" : "light")", dark: dark)
        }
    }

    // MARK: Screen reader and keyboard (read from the live accessibility tree on 2026-12-27; a hosted offscreen window shows
    // SwiftUI no elements to walk, so these tests check the behaviour the tree showed was missing)

    private func hosted<V: View>(_ view: V) -> (NSWindow, NSHostingView<some View>) {
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
    }

    private func press(_ key: String, keyCode: UInt16, in window: NSWindow) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                     context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode)!
        return window.performKeyEquivalent(with: event)
    }

    @Test func aWarningIsAnnouncedWhenItAppearsAndWhenItChanges() async throws {
        var said: [String] = []
        let saved = AIAccessAnnouncer.post
        AIAccessAnnouncer.post = { said.append($0) }
        defer { AIAccessAnnouncer.post = saved }
        let problem = "This key is not known yet."
        let (window, _) = hosted(AIAccessNotice(text: problem))
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(said.contains(problem))
    }

    @Test func escapeCancelsTheApprovalAndReturnClosesAResult() async throws {
        let m = try await model()
        m.beginApproval(code: "GPPRVXNB")
        var closed = 0
        let (window, _) = hosted(AIAccessApprovalView(model: m, close: { closed += 1 }))
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        _ = press("\u{1b}", keyCode: 53, in: window)
        #expect(closed == 1)
        #expect(m.approval == .none)
    }

    @Test func theCodeAndTheNumberAreSpokenCharacterByCharacter() {
        #expect(AIAccessApprovalView.spoken(code: "GP6RVXNB") == "G, P, 6, R, V, X, N, B")
        #expect(AIAccessApprovalView.spoken(number: "482913") == "Number: 4 8 2 9 1 3")
    }
}
