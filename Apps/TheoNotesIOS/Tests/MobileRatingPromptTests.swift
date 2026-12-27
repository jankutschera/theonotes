// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import BaerchenIOS

private final class CountingDefaults: UserDefaults {
    private(set) var writes = 0
    override func set(_ value: Any?, forKey defaultName: String) { writes += 1; super.set(value, forKey: defaultName) }
}

@Suite(.serialized) @MainActor struct MobileRatingPromptTests {
    private var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private func day(_ offset: Int) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + Double(offset) * 86_400) }
    private func prompt(enabled: Bool = true) -> MobileRatingPrompt {
        MobileRatingPrompt(defaults: UserDefaults(suiteName: "MobileRatingPrompt-\(UUID().uuidString)")!, calendar: calendar, enabled: enabled)
    }

    private func edits(_ prompt: MobileRatingPrompt, on offsets: [Int]) { for offset in offsets { prompt.recordEdit(now: day(offset)) } }

    @Test func asksOnceAfterTheFourthDayAndTheSeventhThenNeverForThisVersion() {
        let prompt = prompt()
        edits(prompt, on: [0, 1, 3, 7])
        #expect(prompt.takeDue(calm: true, version: "1.5.0", now: day(7)))
        prompt.recordEdit(now: day(8))
        #expect(!prompt.takeDue(calm: true, version: "1.5.0", now: day(8)))
    }

    @Test func aNotCalmMomentSpendsNothing() {
        let prompt = prompt()
        edits(prompt, on: [0, 1, 3, 7])
        #expect(!prompt.takeDue(calm: false, version: "1.5.0", now: day(7)))
        prompt.recordEdit(now: day(7))
        #expect(prompt.takeDue(calm: true, version: "1.5.0", now: day(7)))
    }

    @Test func noEditSinceLeavingNoAsk() {
        let prompt = prompt()
        edits(prompt, on: [0, 1, 3, 7])
        _ = prompt.takeDue(calm: false, version: "1.5.0", now: day(7))
        #expect(!prompt.takeDue(calm: true, version: "1.5.0", now: day(7)))
    }

    @Test func aDisabledPromptCountsAndAsksNothing() {
        let prompt = prompt(enabled: false)
        edits(prompt, on: [0, 1, 3, 7])
        #expect(!prompt.editedSinceLeaving)
        #expect(!prompt.takeDue(calm: true, version: "1.5.0", now: day(7)))
    }

    @Test func everyEditIsCountedSoTypingDuringTheWaitCanBeSeen() {
        let prompt = prompt()
        let before = prompt.editCount
        prompt.recordEdit(now: day(0))
        prompt.recordEdit(now: day(0))
        #expect(prompt.editCount == before + 2)
    }

    @Test func manyEditsOnOneDayWriteOnceAndANewDayWritesAgain() {
        let defaults = CountingDefaults(suiteName: "MobileRatingPrompt-\(UUID().uuidString)")!
        let prompt = MobileRatingPrompt(defaults: defaults, calendar: calendar, enabled: true)
        for minute in 0..<50 { prompt.recordEdit(now: day(0).addingTimeInterval(Double(minute) * 60)) }
        #expect(defaults.writes == 1)
        #expect(prompt.editCount == 50)
        prompt.recordEdit(now: day(1))
        #expect(defaults.writes == 2)
        // A relaunch reads what was stored.
        let relaunched = MobileRatingPrompt(defaults: defaults, calendar: calendar, enabled: true)
        relaunched.recordEdit(now: day(1))
        #expect(defaults.writes == 2)
    }

    @Test func uiTestAndScreenshotLaunchesAreDisabled() {
        #expect(!MobileRatingPrompt.enabledInThisLaunch(arguments: ["--ui-testing"], environment: [:]))
        #expect(!MobileRatingPrompt.enabledInThisLaunch(arguments: ["--multiwindow-ui-testing"], environment: [:]))
        #expect(!MobileRatingPrompt.enabledInThisLaunch(arguments: [], environment: ["XCTestConfigurationFilePath": "/x"]))
        #expect(MobileRatingPrompt.enabledInThisLaunch(arguments: ["app"], environment: [:]))
    }
}
