// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import TheoNotesCore
import UIKit

/// Keeps `RatingPromptState` in this device's UserDefaults (never synced, never sent). Only the person's own typing
/// counts: notes that arrive through iCloud or an import never reach `recordEdit`.
@MainActor final class MobileRatingPrompt {
    static let shared = MobileRatingPrompt()
    static let key = "ratingPromptState"

    private let defaults: UserDefaults
    private let calendar: Calendar
    private let enabled: Bool
    private var cached: RatingPromptState?
    /// An edit since the person last left a note; the prompt is considered only at that moment.
    private(set) var editedSinceLeaving = false
    /// Counts every edit, so a caller can tell that typing went on while it waited.
    private(set) var editCount = 0
    /// The software keyboard is up (any field: editor, search, a sheet).
    private(set) var keyboardVisible = false

    init(defaults: UserDefaults = .standard, calendar: Calendar = .current, enabled: Bool = MobileRatingPrompt.enabledInThisLaunch()) {
        self.defaults = defaults
        self.calendar = calendar
        self.enabled = enabled
        guard enabled else { return }
        let center = NotificationCenter.default
        center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboardVisible = true }
        }
        center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboardVisible = false }
        }
    }

    /// Off in UI tests and screenshot runs.
    nonisolated static func enabledInThisLaunch(arguments: [String] = ProcessInfo.processInfo.arguments,
                                                environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil { return false }
        return !arguments.contains { $0.hasSuffix("ui-testing") }
    }

    func recordEdit(now: Date = Date()) {
        guard enabled else { return }
        var state = load()
        state.recordEdit(at: now, calendar: calendar)
        save(state)
        editedSinceLeaving = true
        editCount += 1
    }

    /// True once, when the system prompt should be requested now; the ask is stored first so it cannot repeat.
    func takeDue(calm: Bool, version: String, now: Date = Date()) -> Bool {
        guard enabled, editedSinceLeaving else { return false }
        editedSinceLeaving = false
        var state = load()
        guard state.shouldAsk(at: now, version: version, calm: calm, calendar: calendar) else { return false }
        state.didAsk(at: now, version: version)
        save(state)
        return true
    }

    /// Read from the defaults once; every later call uses the copy in memory.
    private func load() -> RatingPromptState {
        if let cached { return cached }
        let state = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(RatingPromptState.self, from: $0) } ?? RatingPromptState()
        cached = state
        return state
    }

    /// Writes only a real change: the state moves at most once a day, a write per keystroke would wake observers while typing.
    private func save(_ state: RatingPromptState) {
        guard state != cached else { return }
        cached = state
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: Self.key) }
    }
}
