// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import XCTest

/// 1.3 wave 1: hardware keys (F2), voice note button (B16), lock delays (B11), select mode (F3).
@MainActor final class Wave13IOSUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-library"]
        app.launch()
        XCTAssertTrue(app.buttons["new-note"].waitForExistence(timeout: 90))
        return app
    }

    private func shot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func createNote(_ text: String, _ app: XCUIApplication) {
        app.buttons["new-note"].tap()
        let editor = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Note text")).firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 90))
        editor.tap(); editor.typeText(text)
        let typed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", String(text.prefix(6))), object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [typed], timeout: 30), .completed)
        app.buttons["toolbar-dismiss-keyboard"].firstMatch.tap()
        let select = app.buttons["select-notes"].firstMatch
        if !(select.exists && select.isHittable) { app.navigationBars.buttons.firstMatch.tap() }
        XCTAssertTrue(select.waitForExistence(timeout: 30))
    }

    private func openSettings(_ app: XCUIApplication) {
        let options = app.buttons["Library Options"].firstMatch
        for _ in 0..<5 where !(options.exists && options.isHittable) {
            let toggle = app.buttons.matching(NSPredicate(format: "label IN %@", ["Show Sidebar", "Toggle sidebar"])).firstMatch
            if toggle.exists && toggle.isHittable { toggle.tap() } else { app.navigationBars.buttons.firstMatch.tap() }
            _ = options.waitForExistence(timeout: 5)
        }
        shot("Sidebar", app)
        options.tap()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 30)); settings.tap()
    }

    func testCommandFFocusesSearch() {
        let app = launch()
        createNote("Keyboard fixture\nBody", app)
        app.typeKey("f", modifierFlags: .command)
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: app.searchFields.firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 30), .completed, "⌘F must focus the search field")
    }

    func testEscapeClosesQuickOpenWhileItsFieldHasTheKeyboard() {
        let app = launch()
        createNote("Escape fixture\nBody", app)
        app.typeKey("o", modifierFlags: .command)
        let title = app.staticTexts["Quick Open"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 30), "⌘O opens Quick Open")
        let field = app.textFields["quick-open-query"].firstMatch
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 30), .completed)
        shot("Quick Open", app)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(title.waitForNonExistence(timeout: 30), "Escape closes Quick Open")
    }

    func testKeyCommandsWaitWhileASheetIsUp() {
        let app = launch()
        createNote("Sheet fixture\nBody", app)
        openSettings(app)
        XCTAssertTrue(app.buttons["General"].firstMatch.waitForExistence(timeout: 30))
        shot("Settings root", app)
        app.typeKey("o", modifierFlags: .command)
        XCTAssertFalse(app.textFields["quick-open-query"].firstMatch.waitForExistence(timeout: 5), "⌘O waits while Settings is up")
        XCTAssertTrue(app.buttons["General"].firstMatch.exists)
    }

    func testLockSettingsOfferTheDelays() {
        let app = launch()
        openSettings(app)
        let lock = app.buttons["Lock and Password"].firstMatch
        XCTAssertTrue(lock.waitForExistence(timeout: 30)); lock.tap()
        let relock = app.descendants(matching: .any)["note-relock-delay"].firstMatch
        XCTAssertTrue(relock.waitForExistence(timeout: 30))
        XCTAssertTrue(app.descendants(matching: .any)["app-lock-delay"].firstMatch.exists)
        shot("Lock and Password", app)
        relock.tap()
        let five = app.buttons["5 minutes"].firstMatch
        XCTAssertTrue(five.waitForExistence(timeout: 30))
        shot("Relock delay choices", app)
        five.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "5 minutes", "5 minutes")).firstMatch.waitForExistence(timeout: 30))
    }

    func testTypographyOffersRestoreDefaultsAndGeneralOneStartPicker() {
        let app = launch()
        openSettings(app)
        let general = app.buttons["General"].firstMatch
        XCTAssertTrue(general.waitForExistence(timeout: 30)); general.tap()
        XCTAssertTrue(app.switches["Checked To-Dos at Bottom"].firstMatch.waitForExistence(timeout: 30))
        shot("Settings General", app)
        XCTAssertFalse(app.staticTexts["New Note Template"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        let typography = app.buttons["Typography"].firstMatch
        XCTAssertTrue(typography.waitForExistence(timeout: 30)); typography.tap()
        let restore = app.buttons["typography-restore-defaults"].firstMatch
        for _ in 0..<5 where !restore.exists { app.swipeUp() }
        XCTAssertTrue(restore.waitForExistence(timeout: 30))
        XCTAssertFalse(restore.isEnabled, "nothing to restore on a fresh library")
        shot("Settings Typography", app)
    }

    func testVoiceNoteButtonOpensTheVoiceSheetAndSelectModeHidesIt() {
        let app = launch()
        createNote("Voice fixture\n#getting started", app)
        shot("Note list", app)
        app.buttons["select-notes"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Select Notes"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["list-voice-note"].exists || app.buttons["new-note"].exists)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Voice fixture")).firstMatch.tap()
        shot("Select mode", app)
        app.navigationBars.buttons["Done"].firstMatch.tap()
        let voice = app.buttons["list-voice-note"].firstMatch
        XCTAssertTrue(voice.waitForExistence(timeout: 30)); voice.tap()
        XCTAssertTrue(app.staticTexts["Voice Note"].firstMatch.waitForExistence(timeout: 60), app.debugDescription)
        shot("Voice note sheet", app)
    }
}
