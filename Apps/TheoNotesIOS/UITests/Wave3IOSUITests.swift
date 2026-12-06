// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import XCTest

/// 1.3 wave 3: Note History, reminders and Next Up (C4, U5), swipes (C16, U6).
@MainActor final class Wave3IOSUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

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

    private func noteText(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Note text")).firstMatch
    }

    private func wait(_ element: XCUIElement, _ format: String, _ argument: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, argument), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 30), .completed, "\(element.value ?? "nil") must match \(argument)")
    }

    private func newNote(_ text: String, _ app: XCUIApplication) {
        app.buttons["new-note"].tap()
        let editor = noteText(app)
        XCTAssertTrue(editor.waitForExistence(timeout: 90))
        editor.tap(); editor.typeText(text)
        wait(editor, "value CONTAINS %@", String(text.prefix(5)))
    }

    private func dismissKeyboard(_ app: XCUIApplication) {
        let key = app.buttons["toolbar-dismiss-keyboard"].firstMatch
        if key.exists && key.isHittable { key.tap() }
    }

    private func showList(_ app: XCUIApplication) {
        dismissKeyboard(app)
        let select = app.buttons["select-notes"].firstMatch
        if !(select.exists && select.isHittable) { app.navigationBars.buttons.firstMatch.tap() }
        XCTAssertTrue(select.waitForExistence(timeout: 30))
    }

    /// An item of Note Actions ▸ More.
    private func noteAction(_ label: String, _ app: XCUIApplication) {
        let actions = app.descendants(matching: .any)["Note Actions"].firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 30)); actions.tap()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        shot("Note Actions", app)
        more.tap()
        let item = app.buttons[label].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 30))
        shot("Note Actions More", app)
        item.tap()
    }

    private func openRow(_ title: String, _ app: XCUIApplication) {
        let row = app.cells.containing(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30)); row.tap()
        XCTAssertTrue(noteText(app).waitForExistence(timeout: 90))
        wait(noteText(app), "value CONTAINS %@", title)
    }

    func testHistoryRestoresAnEarlierVersion() {
        let app = launch()
        newNote("Alpha draft", app)
        showList(app)
        // A version is saved when a note is left; on iPad the list stays beside the note, so leave it by hand.
        if UIDevice.current.userInterfaceIdiom == .pad { app.buttons["new-note"].tap() }
        openRow("Alpha draft", app)
        noteText(app).tap(); noteText(app).typeText(" changed")
        wait(noteText(app), "value CONTAINS %@", "changed")
        dismissKeyboard(app)
        noteAction("History", app)
        let version = app.buttons["history-version"].firstMatch
        XCTAssertTrue(version.waitForExistence(timeout: 30))
        shot("History list", app)
        version.tap()
        XCTAssertTrue(app.buttons["restore-version"].waitForExistence(timeout: 30))
        shot("History version", app)
        app.buttons["restore-version"].tap()
        let confirm = app.buttons["Restore Version"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 30))
        shot("Restore question", app)
        confirm.tap()
        XCTAssertTrue(app.buttons["restore-version"].waitForNonExistence(timeout: 30))
        wait(noteText(app), "NOT value CONTAINS %@", "changed")
        noteAction("History", app)
        XCTAssertTrue(app.buttons["history-version"].firstMatch.waitForExistence(timeout: 30))
        XCTAssertGreaterThanOrEqual(app.buttons.matching(identifier: "history-version").count, 2, "the replaced text is a version")
    }

    func testReminderSheetSavesAReminder() {
        let app = launch()
        newNote("Call the dentist", app)
        dismissKeyboard(app)
        noteAction("Remind Me…", app)
        let set = app.buttons["set-reminder"]
        XCTAssertTrue(set.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["In 1 Hour"].exists)
        shot("Reminder sheet", app)
        app.buttons["In 1 Hour"].tap()
        set.tap()
        XCTAssertTrue(set.waitForNonExistence(timeout: 30))
    }

    func testNextUpCardOffersATodoAndHidesForTheDay() {
        let app = launch()
        newNote("Plants\n- [ ] water the fern", app)
        showList(app)
        let open = app.buttons["next-up-open"]
        XCTAssertTrue(open.waitForExistence(timeout: 30))
        shot("Next Up card", app)
        app.buttons["next-up-done"].tap()
        let undo = app.buttons["undo-done"]
        XCTAssertTrue(undo.waitForExistence(timeout: 30))
        shot("Next Up done", app)
        undo.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 30))
        app.buttons["next-up-not-today"].tap()
        XCTAssertTrue(open.waitForNonExistence(timeout: 30))
    }

    func testSwipeLeftOnTheOpenNoteShowsNoteInfo() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone gesture")
        let app = launch()
        newNote("Swipe fixture", app)
        dismissKeyboard(app)
        noteText(app).swipeLeft()
        XCTAssertTrue(app.staticTexts["Note Info"].firstMatch.waitForExistence(timeout: 30))
        shot("Note Info by swipe", app)
    }

    func testBarSwipesGoBackForwardAndOpenQuickOpen() {
        let app = launch()
        newNote("First page", app)
        showList(app)
        newNote("Second page", app)
        dismissKeyboard(app)
        let bar = app.buttons["toolbar-camera"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 30))
        func swipe(_ x: CGFloat, _ y: CGFloat) {
            let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: x, dy: y)))
        }
        swipe(150, 0)
        wait(noteText(app), "value CONTAINS %@", "First page")
        swipe(-150, 0)
        wait(noteText(app), "value CONTAINS %@", "Second page")
        swipe(0, -150)
        XCTAssertTrue(app.textFields["quick-open-query"].firstMatch.waitForExistence(timeout: 30))
        shot("Quick Open by swipe", app)
    }

    func testLinkPreviewSwitchIsOffUntilTurnedOn() {
        let app = launch()
        if !app.buttons["Library Options"].waitForExistence(timeout: 60) { app.navigationBars.buttons.firstMatch.tap() }
        app.buttons["Library Options"].tap()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 30)); settings.tap()
        let general = app.buttons["General"].firstMatch
        XCTAssertTrue(general.waitForExistence(timeout: 30)); general.tap()
        let toggle = app.switches["Load link previews"].firstMatch
        for _ in 0..<4 where !(toggle.exists && toggle.isHittable) { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 30))
        XCTAssertEqual(toggle.value as? String, "0", "link previews are off by default")
        shot("Link previews switch", app)
        // The centre of a switch row is its label; the switch itself is at the right edge.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        wait(toggle, "value == %@", "1")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        wait(toggle, "value == %@", "0")
    }
}
