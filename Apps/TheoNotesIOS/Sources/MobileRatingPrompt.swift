// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import TheoNotesCore

/// Keeps `RatingPromptState` in this device's UserDefaults (never synced, never sent). Only the person's own typing
/// counts: notes that arrive through iCloud or an import never reach `recordEdit`.
@MainActor final class MobileRatingPrompt {
    static let shared = MobileRatingPrompt()
    static let key = "ratingPromptState"

    private let defaults: UserDefaults
    private let calendar: Calendar
    private let enabled: Bool
    /// An edit since the person last left a note; the prompt is considered only at that moment.
    private(set) var editedSinceLeaving = false

    init(defaults: UserDefaults = .standard, calendar: Calendar = .current, enabled: Bool = MobileRatingPrompt.enabledInThisLaunch()) {
        self.defaults = defaults
        self.calendar = calendar
        self.enabled = enabled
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

    private func load() -> RatingPromptState {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(RatingPromptState.self, from: $0) } ?? RatingPromptState()
    }

    private func save(_ state: RatingPromptState) {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: Self.key) }
    }
}
