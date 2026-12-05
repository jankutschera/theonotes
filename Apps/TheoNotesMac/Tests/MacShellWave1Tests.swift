// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import Foundation
import SwiftUI
import Testing
import TheoNotesCore
@testable import TheoNotes

/// Like Carbon, a combo another registrar of the same `system` holds cannot be registered.
@MainActor
private final class FakeSystem { var registrars: [FakeRegistrar] = [] }

private final class FakeRegistrar: HotKeyRegistering {
    var current: KeyCombo?
    private let system: FakeSystem
    init(_ system: FakeSystem) {
        self.system = system
        system.registrars.append(self)
    }
    func register(_ combo: KeyCombo, handler: @escaping @MainActor () -> Void) throws {
        guard !system.registrars.contains(where: { $0 !== self && $0.current == combo }) else { throw GlobalHotKeyError.taken }
        current = combo
    }
    func unregister() { current = nil }
}

private final class InertLogin: LoginItemControlling {
    var isEnabled: Bool { false }
    var requiresApproval: Bool { false }
    func setEnabled(_ on: Bool) throws {}
    func openSystemSettings() {}
}

/// 1.3 wave 1, Mac shell: New Note from Selection, the Help links, Lock Theo Notes Now, the Open
/// Theo Notes global shortcut and the tag list order.
@MainActor
@Suite(.serialized) struct MacShellWave1Tests {
    private func menuItems() -> [(path: String, item: NSMenuItem)] {
        var found: [(String, NSMenuItem)] = []
        func walk(_ menu: NSMenu, path: String) {
            menu.delegate?.menuNeedsUpdate?(menu)
            for item in menu.items where !item.isHidden && !item.isSeparatorItem {
                found.append((path + item.title, item))
                if let submenu = item.submenu { walk(submenu, path: path + item.title + " > ") }
            }
        }
        for top in NSApp.mainMenu?.items ?? [] { if let submenu = top.submenu { walk(submenu, path: top.title + " > ") } }
        return found
    }

    // MARK: New Note from Selection

    @Test func noteMenuHasNewNoteFromSelectionWithAShortcutNobodyElseUses() {
        let users = menuItems().filter {
            let flags = $0.item.keyEquivalentModifierMask.intersection([.command, .option, .shift, .control])
            // AppKit may report ⇧ through an upper-case key equivalent instead of the mask.
            return $0.item.keyEquivalent.lowercased() == "n" && flags.contains([.command, .option])
                && (flags.contains(.shift) || $0.item.keyEquivalent == "N") && !flags.contains(.control)
        }
        #expect(users.map(\.path) == ["Note > New Note from Selection"], "\(users.map(\.path))")
        #expect(CaptureSettings(defaults: UserDefaults(suiteName: "w1-\(UUID())")!, identity: .production).combo
            != KeyCombo(keyCode: 45, modifiers: NSEvent.ModifierFlags([.command, .option, .shift]).rawValue))
    }

    @Test func theSelectionBecomesANewNoteAndTheSourceKeepsIt() async throws {
        let env = try AppSocketServerTests.Env()
        let source = try env.store.create(text: "Alpha beta gamma").id
        let (main, editor, _) = try env.mainWindow()
        defer { main.close() }
        try editor.open(noteId: source)
        _ = editor.handle(.selectionChanged(noteId: source, anchor: 6, head: 6))
        #expect(!NewNoteFromSelection.hasSelection(in: editor))
        #expect(NewNoteFromSelection.isDisabled(app: env.app, hasSelection: false))
        #expect(env.app.newNoteFromSelection(main: main, noteWindow: nil) == nil)

        _ = editor.handle(.selectionChanged(noteId: source, anchor: 10, head: 6))
        #expect(!NewNoteFromSelection.isDisabled(app: env.app, hasSelection: true))
        let copy = try #require(env.app.newNoteFromSelection(main: main, noteWindow: nil))
        #expect(try env.store.note(id: copy)?.text == "beta")
        #expect(try env.store.note(id: source)?.text == "Alpha beta gamma")
        #expect(main.model.focusedNoteID == copy)

        await env.engageAppLock()
        #expect(NewNoteFromSelection.isDisabled(app: env.app, hasSelection: true))
        #expect(env.app.newNoteFromSelection(main: main, noteWindow: nil) == nil)
        await env.unlockApp()
    }

    // MARK: Help

    @Test func helpMenuHasSupportAndWebsite() {
        let help = menuItems().map(\.path).filter { $0.hasPrefix("Help > ") }
        #expect(help.contains("Help > Theo Notes Support"), "\(help)")
        #expect(help.contains("Help > Website"), "\(help)")
        #expect(HelpLink.allCases.map(\.url.absoluteString) == ["https://theonotes.app/support/", "https://theonotes.app/"])
    }

    // MARK: Lock Theo Notes Now

    @Test func lockNowIsShownOnlyWithAppLockAndLocksWithoutAskingAtOnce() async throws {
        let env = try AppSocketServerTests.Env()
        #expect(!AppLockMenu.isShown(app: env.app))
        #expect(!AppLockMenu.isShown(app: nil))
        env.environment.appLock.lockNow()
        #expect(!env.app.isLocked)

        env.authenticator.script(.success)
        _ = await env.environment.appLock.setEnabled(true)
        #expect(AppLockMenu.isShown(app: env.app))
        let asked = env.authenticator.callCount
        env.environment.appLock.lockNow()
        #expect(env.app.isLocked)
        await env.environment.appLock.requestAutomaticUnlock()
        #expect(env.authenticator.callCount == asked)
        await env.unlockApp()
        #expect(!env.app.isLocked)
    }

    // MARK: Open Theo Notes shortcut

    private func capture() -> (CaptureSettings, CaptureSettingsModel, FakeRegistrar, FakeRegistrar) {
        let settings = CaptureSettings(defaults: UserDefaults(suiteName: "w1-\(UUID())")!, identity: .production)
        let system = FakeSystem()
        let captureKey = FakeRegistrar(system), openKey = FakeRegistrar(system)
        let first = CaptureHotKeyController(settings: settings, registrar: captureKey, onPress: {})
        let second = CaptureHotKeyController(slot: .openApp, settings: settings, registrar: openKey, onPress: {})
        first.apply()
        second.apply()
        let model = CaptureSettingsModel(settings: settings, hotKey: { $0 == .capture ? first : second }, loginItem: InertLogin())
        return (settings, model, captureKey, openKey)
    }

    @Test func openShortcutIsOffUntilTurnedOnAndRegistersNextToCapture() {
        let (settings, model, captureKey, openKey) = capture()
        #expect(!settings.openShortcutEnabled && openKey.current == nil)
        #expect(settings.openCombo.displayString == "⌃⌥⌘O")
        model.setShortcutEnabled(true, for: .openApp)
        #expect(openKey.current == .defaultOpenApp)
        #expect(captureKey.current == .defaultCapture)
    }

    @Test func openShortcutCannotTakeTheCaptureCombo() {
        let (settings, model, captureKey, openKey) = capture()
        model.setShortcutEnabled(true, for: .openApp)
        #expect(model.handle(keyCode: 45, modifiers: [.control, .option, .command], for: .openApp) == .rejected)
        #expect(model.message == "Capture Thought already uses this shortcut.")
        #expect(model.messageSlot == .openApp)
        #expect(settings.openCombo == .defaultOpenApp && openKey.current == .defaultOpenApp)
        #expect(model.handle(keyCode: 31, modifiers: [.control, .option, .command]) == .rejected)
        #expect(model.message == "Open Theo Notes already uses this shortcut.")
        #expect(model.messageSlot == .capture)
        #expect(captureKey.current == .defaultCapture)
    }

    @Test func captureKeepsASharedComboAndGivingItUpFreesTheOther() {
        let (settings, model, captureKey, openKey) = capture()
        model.setShortcutEnabled(false, for: .capture)
        #expect(model.handle(keyCode: 45, modifiers: [.control, .option, .command], for: .openApp) == .recorded)
        model.setShortcutEnabled(true, for: .openApp)
        #expect(openKey.current == .defaultCapture)
        model.setShortcutEnabled(true, for: .capture)
        #expect(captureKey.current == .defaultCapture && openKey.current == nil)
        model.setShortcutEnabled(false, for: .capture)
        #expect(openKey.current == .defaultCapture)
        #expect(settings.openShortcutEnabled)
    }

    // MARK: Tag list

    @Test func tagListSortsAndFolds() async throws {
        let env = try AppSocketServerTests.Env()
        _ = try env.store.create(text: "One #alpha/inner")
        _ = try env.store.create(text: "Two #beta")
        _ = try env.store.create(text: "Three #beta")
        _ = try env.store.create(text: "Four #zeta/deep/leaf")
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        main.model.refresh()
        let tree = main.model.tagTree
        #expect(env.app.settings.tagSortOrder == .name)
        #expect(env.app.settings.tagSortOrder.sorted(tree).map(\.path) == ["alpha", "beta", "zeta"])
        env.app.settings.setTagSortOrder(.noteCount)
        #expect(env.app.settings.tagSortOrder.sorted(tree).map(\.path) == ["beta", "alpha", "zeta"])
        #expect(SettingsModel(database: env.environment.database).tagSortOrder == .noteCount)

        #expect(main.model.canExpandTags && !main.model.canCollapseTags)
        main.model.expandAllTags()
        #expect(main.model.expandedTagIDs == ["alpha", "zeta", "zeta/deep"])
        #expect(!main.model.canExpandTags && main.model.canCollapseTags)

        struct Sidebar: View {
            let state: MainWindowState
            let settings: SettingsModel
            @FocusState private var pane: Pane?
            var body: some View { SidebarView(model: state.model, showNoteCounts: true, pane: $pane, settings: settings) }
        }
        for (name, appearance) in [("sidebar-tags-expanded-light", NSAppearance.Name.aqua), ("sidebar-tags-expanded-dark", .darkAqua)] {
            try await UISnapshot.write(
                Sidebar(state: main, settings: env.app.settings), size: CGSize(width: 240, height: 520), name: name,
                appearance: appearance)
        }
        main.model.collapseAllTags()
        #expect(main.model.expandedTagIDs.isEmpty)
        try await UISnapshot.write(
            Sidebar(state: main, settings: env.app.settings), size: CGSize(width: 180, height: 520), name: "sidebar-tags-collapsed-narrow")
    }

    @Test func viewMenuHasTheTagList() {
        #expect(menuItems().map(\.path).contains("View > Tag List"))
    }

    @Test func captureSettingsRender() async throws {
        let (_, model, _, _) = capture()
        for (name, appearance) in [("settings-capture-light", NSAppearance.Name.aqua), ("settings-capture-dark", .darkAqua)] {
            try await UISnapshot.write(CaptureSettingsView(model: model), size: CGSize(width: 500, height: 460), name: name, appearance: appearance)
        }
        model.setShortcutEnabled(true, for: .openApp)
        _ = model.handle(keyCode: 45, modifiers: [.control, .option, .command], for: .openApp)
        try await UISnapshot.write(CaptureSettingsView(model: model), size: CGSize(width: 500, height: 520), name: "settings-capture-conflict")
    }
}
