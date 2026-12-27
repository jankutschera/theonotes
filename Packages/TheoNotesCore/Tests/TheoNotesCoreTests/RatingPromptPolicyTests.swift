// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

@Suite struct RatingPromptPolicyTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    private func day(_ offset: Int, hour: Int = 10) -> Date {
        let start = calendar.date(from: DateComponents(year: 2027, month: 3, day: 1, hour: hour))!
        return calendar.date(byAdding: .day, value: offset, to: start)!
    }

    private func state(editedOn offsets: [Int]) -> RatingPromptState {
        var state = RatingPromptState()
        for offset in offsets { state.recordEdit(at: day(offset), calendar: calendar) }
        return state
    }

    private func ask(_ state: RatingPromptState, on offset: Int, version: String = "1.5.0", calm: Bool = true) -> Bool {
        state.shouldAsk(at: day(offset), version: version, calm: calm, calendar: calendar)
    }

    @Test func manyEditsOnOneDayCountOnce() {
        var state = RatingPromptState()
        for hour in 8..<20 { state.recordEdit(at: day(0, hour: hour), calendar: calendar) }
        #expect(state.dayCount == 1)
    }

    @Test func asksAfterFourDaysAndSevenDays() {
        #expect(ask(state(editedOn: [0, 1, 3, 7]), on: 7))
    }

    @Test func threeDaysAreNotEnough() {
        #expect(!ask(state(editedOn: [0, 3, 7]), on: 8))
    }

    @Test func fourDaysInsideSixDaysAreNotEnough() {
        #expect(!ask(state(editedOn: [0, 1, 2, 3]), on: 6))
    }

    @Test func daysAreCountedByCalendarDayNotBy24Hours() {
        var state = RatingPromptState()
        state.recordEdit(at: day(0, hour: 23), calendar: calendar)
        state.recordEdit(at: day(1, hour: 1), calendar: calendar)
        #expect(state.dayCount == 2)
    }

    @Test func notNowStaysSilentWithoutLosingTheChance() {
        let state = state(editedOn: [0, 1, 3, 7])
        #expect(!ask(state, on: 7, calm: false))
        #expect(ask(state, on: 7))
    }

    @Test func aClockSetBackDoesNotAddDays() {
        var state = state(editedOn: [5])
        state.recordEdit(at: day(2), calendar: calendar)
        #expect(state.dayCount == 1)
    }

    @Test func onceAskedNotAgainInTheSameVersion() {
        var state = state(editedOn: [0, 1, 3, 7])
        state.didAsk(at: day(7), version: "1.5.0")
        #expect(!ask(state, on: 400, version: "1.5.0"))
    }

    @Test func aNewVersionAsksOnlyAfter120Days() {
        var state = state(editedOn: [0, 1, 3, 7])
        state.didAsk(at: day(7), version: "1.5.0")
        #expect(!ask(state, on: 126, version: "1.6.0"))
        #expect(ask(state, on: 127, version: "1.6.0"))
    }

    @Test func storedStateRoundTrips() throws {
        var state = state(editedOn: [0, 1])
        state.didAsk(at: day(7), version: "1.5.0")
        let decoded = try JSONDecoder().decode(RatingPromptState.self, from: JSONEncoder().encode(state))
        #expect(decoded == state)
    }
}
