// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import XCTest

/// 1.3 wave 2: merge (B1), table cell menu (B8), share (B6), tag order (B9), typing and search keys (U1),
/// current section (U2), list extras (C12).
@MainActor final class Wave2IOSUITests: XCTestCase {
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

    private func waitForValue(_ element: XCUIElement, containing text: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 30), .completed, "\(element.value ?? "nil") must contain \(text)")
    }

    private func newNote(_ text: String, _ app: XCUIApplication) {
        app.buttons["new-note"].tap()
        let editor = noteText(app)
        XCTAssertTrue(editor.waitForExistence(timeout: 90))
        editor.tap(); editor.typeText(text)
    }

    private func showList(_ app: XCUIApplication) {
        let key = app.buttons["toolbar-dismiss-keyboard"].firstMatch
        if key.exists && key.isHittable { key.tap() }
        let select = app.buttons["select-notes"].firstMatch
        if !(select.exists && select.isHittable) { app.navigationBars.buttons.firstMatch.tap() }
        XCTAssertTrue(select.waitForExistence(timeout: 30))
    }

    private func showSidebar(_ app: XCUIApplication) {
        let options = app.buttons["Library Options"].firstMatch
        for _ in 0..<5 where !(options.exists && options.isHittable) {
            let toggle = app.buttons.matching(NSPredicate(format: "label IN %@", ["Show Sidebar", "Toggle sidebar"])).firstMatch
            if toggle.exists && toggle.isHittable { toggle.tap() } else { app.navigationBars.buttons.firstMatch.tap() }
            _ = options.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(options.exists)
    }

    private func noteActions(_ app: XCUIApplication) {
        let actions = app.descendants(matching: .any)["Note Actions"].firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 30)); actions.tap()
    }

    private func tap(_ label: String, _ app: XCUIApplication) {
        let button = app.buttons[label].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30), "\(label) must be on screen")
        button.tap()
    }

    /// The menu's Select All, never the hidden ⌘A button of the same name.
    private func selectAll(_ app: XCUIApplication) {
        let query = app.buttons.matching(NSPredicate(format: "label == %@", "Select All"))
        XCTAssertTrue(query.firstMatch.waitForExistence(timeout: 30))
        let entry = query.allElementsBoundByIndex.last { $0.isHittable }
        XCTAssertNotNil(entry); entry?.tap()
    }

    func testMergeSelectionAndUndo() {
        let app = launch()
        newNote("Merge one\nfirst body", app); showList(app)
        newNote("Merge two\nsecond body", app); showList(app)
        tap("select-notes", app)
        tap("Actions", app); selectAll(app)
        XCTAssertTrue(app.staticTexts["2 Selected"].waitForExistence(timeout: 30) || app.navigationBars["2 Selected"].exists)
        shot("Selection", app)
        tap("Actions", app)
        XCTAssertTrue(app.buttons["selection-merge"].firstMatch.waitForExistence(timeout: 30))
        shot("Selection actions", app)
        app.buttons["selection-merge"].firstMatch.tap()
        let undo = app.buttons["undo-merge"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["select-notes"].firstMatch.exists, "merging ends select mode")
        shot("Merged", app)
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 30))
        for title in ["Merge one", "Merge two"] { XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 30)) }
        shot("Undone", app)
    }

    func testShareSheetAppears() {
        let app = launch()
        newNote("Share fixture\nbody", app)
        waitForValue(noteText(app), containing: "Share fixture")
        app.buttons["toolbar-dismiss-keyboard"].firstMatch.tap()
        noteActions(app); tap("More", app)
        // A submenu entry keeps no accessibility identifier.
        let share = app.buttons.matching(NSPredicate(format: "label == %@", "Share")).firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 30), "Share must be in Note Actions ▸ More")
        shot("Note actions More", app)
        share.tap()
        _ = app.otherElements["ActivityListView"].firstMatch.waitForExistence(timeout: 20)
        shot("After share", app)
        let sheet = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ OR label CONTAINS %@", "ActivityListView", "Share fixture.md")).firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 60), "the system share sheet must show the exported file")
        shot("Share sheet", app)
    }

    func testTagOrderAndExpandAll() {
        let app = launch()
        newNote("Tags one\n#alpha/child #zeta ", app); showList(app)
        newNote("Tags two\n#zeta ", app); showList(app)
        showSidebar(app)
        let zeta = app.staticTexts["zeta"].firstMatch, alpha = app.staticTexts["alpha"].firstMatch
        XCTAssertTrue(zeta.waitForExistence(timeout: 30) && alpha.exists)
        XCTAssertLessThan(alpha.frame.minY, zeta.frame.minY, "by name first")
        tap("tag-list-options", app); tap("Expand All Tags", app)
        let child = app.staticTexts["child"].firstMatch
        XCTAssertTrue(child.waitForExistence(timeout: 30))
        shot("Tags expanded by name", app)
        tap("tag-list-options", app)
        shot("Tag list options", app)
        tap("Sort Tags by Note Count", app)
        let reordered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in zeta.frame.minY < alpha.frame.minY }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [reordered], timeout: 30), .completed)
        tap("tag-list-options", app); tap("Collapse All Tags", app)
        XCTAssertTrue(child.waitForNonExistence(timeout: 30))
        shot("Tags collapsed by count", app)
        // A row inside the outline still selects its scope.
        zeta.tap()
        XCTAssertTrue(app.staticTexts["Tags two"].firstMatch.waitForExistence(timeout: 30))
    }

    func testListOptionsHideSubtagNotes() {
        let app = launch()
        newNote("Parent note\n#top ", app); showList(app)
        newNote("Child note\n#top/sub ", app); showList(app)
        showSidebar(app); app.staticTexts["top"].firstMatch.tap()
        shot("Parent tag tapped", app)
        let child = app.staticTexts["Child note"].firstMatch
        XCTAssertTrue(child.waitForExistence(timeout: 30))
        tap("List Options", app)
        let toggle = app.buttons["Hide Notes of Subtags"].firstMatch
        if !toggle.waitForExistence(timeout: 30) || !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["Hide Attachment Previews"].firstMatch.exists)
        shot("List Options", app)
        toggle.tap()
        XCTAssertTrue(child.waitForNonExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Parent note"].firstMatch.exists)
        shot("Subtag notes hidden", app)
    }

    func testTypingBarAppearsForTagsAndLinksAndTypes() {
        let app = launch()
        newNote("Typing fixture\n#ta", app)
        let hash = app.buttons["typing-#"].firstMatch
        XCTAssertTrue(hash.waitForExistence(timeout: 30), "typing a tag shows the bar")
        shot("Typing bar tag", app)
        app.buttons["typing-/"].firstMatch.tap()
        waitForValue(noteText(app), containing: "#ta/")
        app.buttons["typing-left"].firstMatch.tap()
        noteText(app).typeText("g")
        waitForValue(noteText(app), containing: "#tag/")
        app.buttons["typing-right"].firstMatch.tap()
        noteText(app).typeText("x done\n[[Ty")
        XCTAssertTrue(hash.waitForExistence(timeout: 30), "typing a wiki link shows the bar")
        app.buttons["typing-]"].firstMatch.tap()
        waitForValue(noteText(app), containing: "Ty]")
        // The first bracket ends the link being typed.
        XCTAssertTrue(app.buttons["toolbar-format"].firstMatch.waitForExistence(timeout: 30), "the formatting bar returns")
        shot("Formatting bar again", app)
    }

    func testSearchFieldHasTypingKeys() {
        let app = launch()
        newNote("Search fixture\nbody", app); showList(app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30)); field.tap()
        field.typeText("ab")
        let hash = app.buttons["search-#"].firstMatch
        XCTAssertTrue(hash.waitForExistence(timeout: 30), "the search keyboard has the keys")
        app.buttons["search-left"].firstMatch.tap()
        hash.tap()
        waitForValue(field, containing: "a#b")
        for key in ["search-]", "search-/"] { XCTAssertTrue(app.buttons[key].firstMatch.isHittable, "\(key) fits the phone") }
        shot("Search keys", app)
    }

    func testContentsMarksTheCurrentSection() {
        let app = launch()
        newNote("# Alpha section\nbody\n## Beta section\nmore", app)
        waitForValue(noteText(app), containing: "more")
        app.buttons["toolbar-dismiss-keyboard"].firstMatch.tap()
        noteActions(app); tap("Note Info", app)
        let beta = app.buttons["Beta section"].firstMatch
        for _ in 0..<4 where !(beta.exists && beta.isHittable) { app.swipeUp() }
        XCTAssertTrue(beta.waitForExistence(timeout: 30))
        shot("Contents", app)
        XCTAssertTrue(beta.isSelected, "the caret is in Beta")
        XCTAssertFalse(app.buttons["Alpha section"].firstMatch.isSelected)
    }

    func testTableCellMenuAddsAndAligns() {
        let app = launch()
        newNote("Table fixture\n", app)
        tap("toolbar-format", app); tap("Insert", app); tap("Table", app); tap("Insert Table", app)
        // With the caret outside the table it is drawn as a grid.
        noteText(app).coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 60, dy: 24)).tap()
        app.buttons["toolbar-dismiss-keyboard"].firstMatch.tap()
        shot("Table", app)
        openCellMenu(app)
        for entry in ["Add Row Below", "Add Column Before", "Add Column After", "Align Column Left", "Align Column Center", "Align Column Right"] {
            XCTAssertTrue(app.buttons[entry].firstMatch.waitForExistence(timeout: 30), "\(entry) must be in the cell menu")
        }
        shot("Cell menu", app)
        app.buttons["Align Column Center"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Add Column After"].firstMatch.waitForNonExistence(timeout: 30))
        // Reopened: the page forgets which button the last tap left hovered.
        showList(app)
        app.staticTexts["Table fixture"].firstMatch.tap()
        XCTAssertTrue(app.buttons["toolbar-format"].firstMatch.waitForExistence(timeout: 60))
        waitForValue(noteText(app), containing: "Table fixture")
        shot("Reopened", app)
        openCellMenu(app)
        XCTAssertTrue(app.buttons["Align Column Center"].firstMatch.isSelected)
        XCTAssertFalse(app.buttons["Align Column Left"].firstMatch.isSelected)
        shot("Cell menu aligned", app)
    }

    /// The cell's ⋯ is hidden from accessibility, so the tap goes where an iPhone 17 draws it: the second header cell's.
    private func openCellMenu(_ app: XCUIApplication) {
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 205, dy: 206)).tap()
        XCTAssertTrue(app.buttons["Add Column After"].firstMatch.waitForExistence(timeout: 30), "the table cell menu must open")
    }

    func testEmptyTemplatePickerHasNoEmptyHeader() {
        let app = launch()
        tap("list-from-template", app)
        XCTAssertTrue(app.staticTexts["No templates yet"].firstMatch.waitForExistence(timeout: 30))
        XCTAssertFalse(app.staticTexts["All Templates"].firstMatch.exists)
        shot("No templates", app)
    }

    func testPasswordHintIsAskedForAndShownAtUnlock() {
        let app = launch()
        newNote("Hint fixture\n", app)
        app.descendants(matching: .any)["Note Actions"].firstMatch.tap()
        tap("Lock Note", app)
        let password = app.secureTextFields["note-password"]
        XCTAssertTrue(password.waitForExistence(timeout: 30))
        password.tap(); password.typeText("hint-test-password")
        let confirmation = app.secureTextFields["confirm-note-password"]
        confirmation.tap(); confirmation.typeText("hint-test-password")
        let hint = app.textFields["note-password-hint"]
        hint.tap(); hint.typeText("the usual one")
        shot("Password hint field", app)
        app.buttons["submit-note-password"].tap()
        tap("unlock-note", app)
        XCTAssertTrue(app.staticTexts["saved-password-hint"].waitForExistence(timeout: 30))
        shot("Password hint at unlock", app)
    }
}
