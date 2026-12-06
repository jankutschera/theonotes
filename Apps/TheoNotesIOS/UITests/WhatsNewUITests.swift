// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import XCTest

/// What's New after an update: the sheet shows once, closes, and Settings opens the same notes again.
@MainActor final class WhatsNewUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func shot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testTheSheetShowsAfterAnUpdateAndCloses() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-library", "--whats-new-update"]
        app.launch()
        XCTAssertTrue(app.buttons["whats-new-done"].waitForExistence(timeout: 90))
        shot("whats-new-sheet", app)
        app.buttons["whats-new-done"].tap()
        XCTAssertTrue(app.buttons["new-note"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["whats-new-done"].exists)
    }

    func testSettingsOpensTheNotesAgain() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-library"]
        app.launch()
        XCTAssertTrue(app.buttons["new-note"].waitForExistence(timeout: 90))
        XCTAssertFalse(app.buttons["whats-new-done"].exists, "No sheet without an update.")
        if !app.buttons["Library Options"].waitForExistence(timeout: 60) { app.navigationBars.buttons.firstMatch.tap() }
        app.buttons["Library Options"].tap()
        app.buttons["Settings"].tap()
        let row = app.buttons["settings-whats-new"]
        var swipes = 0
        while !row.waitForExistence(timeout: 2) && swipes < 6 { app.swipeUp(); swipes += 1 }
        XCTAssertTrue(row.exists)
        row.tap()
        XCTAssertTrue(app.navigationBars["What\u{2019}s New"].waitForExistence(timeout: 30))
        shot("whats-new-settings", app)
    }
}
