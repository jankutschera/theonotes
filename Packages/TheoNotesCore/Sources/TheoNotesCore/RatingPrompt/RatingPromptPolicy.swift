// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// When the iPhone and iPad app may ask for an App Store rating. Everything is counted on the device and nothing
/// leaves it: edit days, the first day, and when and in which version the system prompt was last requested.
public struct RatingPromptState: Codable, Equatable, Sendable {
    public static let minimumDays = 4
    public static let minimumSpanDays = 7
    public static let cooldownDays = 120

    public private(set) var firstDay: Date?
    public private(set) var lastDay: Date?
    public private(set) var dayCount = 0
    public private(set) var askedVersion: String?
    public private(set) var askedAt: Date?

    public init() {}

    /// A person's own edit counts once per calendar day. A clock set back adds nothing.
    public mutating func recordEdit(at now: Date, calendar: Calendar) {
        let day = calendar.startOfDay(for: now)
        if let lastDay, day <= lastDay { return }
        firstDay = firstDay ?? day
        lastDay = day
        dayCount += 1
    }

    public mutating func didAsk(at now: Date, version: String) {
        askedVersion = version
        askedAt = now
    }

    /// `calm` is the caller's "nothing else is going on" (no typing, sheet or error); when false the answer is no and
    /// nothing is lost, the next calm moment asks again.
    public func shouldAsk(at now: Date, version: String, calm: Bool, calendar: Calendar) -> Bool {
        guard calm, dayCount >= Self.minimumDays, let firstDay else { return false }
        func days(from start: Date) -> Int { calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: now)).day ?? 0 }
        guard days(from: firstDay) >= Self.minimumSpanDays else { return false }
        if askedVersion == version { return false }
        if let askedAt, days(from: calendar.startOfDay(for: askedAt)) < Self.cooldownDays { return false }
        return true
    }
}
