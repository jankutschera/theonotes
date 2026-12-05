// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Observation
import TheoNotesCore

/// The app's two global shortcuts.
enum HotKeySlot: CaseIterable {
    case capture, openApp

    var title: String {
        switch self {
        case .capture: "Capture Thought"
        case .openApp: "Open Theo Notes"
        }
    }

    var other: HotKeySlot { self == .capture ? .openApp : .capture }
}

/// Per-Mac capture preferences: `UserDefaults`, not the synced library.
@MainActor
@Observable
final class CaptureSettings {
    private let defaults: UserDefaults

    var shortcutEnabled: Bool { didSet { defaults.set(shortcutEnabled, forKey: Key.shortcutEnabled) } }
    var combo: KeyCombo {
        didSet { defaults.set(try? JSONEncoder().encode(combo), forKey: Key.combo) }
    }
    /// Open Theo Notes from any app; off until turned on.
    var openShortcutEnabled: Bool { didSet { defaults.set(openShortcutEnabled, forKey: Key.openShortcutEnabled) } }
    var openCombo: KeyCombo {
        didSet { defaults.set(try? JSONEncoder().encode(openCombo), forKey: Key.openCombo) }
    }
    var showInMenuBar: Bool { didSet { defaults.set(showInMenuBar, forKey: Key.showInMenuBar) } }
    var openAtLogin: Bool { didSet { defaults.set(openAtLogin, forKey: Key.openAtLogin) } }

    init(defaults: UserDefaults = .standard, identity: AppIdentity = .current) {
        self.defaults = defaults
        // The dev build never steals the real shortcut.
        shortcutEnabled = defaults.object(forKey: Key.shortcutEnabled) as? Bool ?? (identity != .dev)
        combo = defaults.data(forKey: Key.combo).flatMap { try? JSONDecoder().decode(KeyCombo.self, from: $0) }
            ?? .defaultCapture
        openShortcutEnabled = defaults.object(forKey: Key.openShortcutEnabled) as? Bool ?? false
        openCombo = defaults.data(forKey: Key.openCombo).flatMap { try? JSONDecoder().decode(KeyCombo.self, from: $0) }
            ?? .defaultOpenApp
        showInMenuBar = defaults.object(forKey: Key.showInMenuBar) as? Bool ?? true
        openAtLogin = defaults.object(forKey: Key.openAtLogin) as? Bool ?? false
    }

    func isEnabled(_ slot: HotKeySlot) -> Bool { slot == .capture ? shortcutEnabled : openShortcutEnabled }
    func setEnabled(_ on: Bool, _ slot: HotKeySlot) {
        switch slot {
        case .capture: shortcutEnabled = on
        case .openApp: openShortcutEnabled = on
        }
    }
    func combo(_ slot: HotKeySlot) -> KeyCombo { slot == .capture ? combo : openCombo }
    func setCombo(_ new: KeyCombo, _ slot: HotKeySlot) {
        switch slot {
        case .capture: combo = new
        case .openApp: openCombo = new
        }
    }

    private enum Key {
        static let shortcutEnabled = "Capture.shortcutEnabled"
        static let combo = "Capture.combo"
        static let openShortcutEnabled = "Capture.openShortcutEnabled"
        static let openCombo = "Capture.openCombo"
        static let showInMenuBar = "Capture.showInMenuBar"
        static let openAtLogin = "Capture.openAtLogin"
    }
}
