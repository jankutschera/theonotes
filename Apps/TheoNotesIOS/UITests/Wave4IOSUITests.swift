// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import XCTest

/// 1.3 wave 4: the App Icon picker (C7), the Import From entries (C5) and the grouped export menu.
@MainActor final class Wave4IOSUITests: XCTestCase {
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

    private func openLibraryOptions(_ app: XCUIApplication) {
        if !app.buttons["Library Options"].waitForExistence(timeout: 60) { app.navigationBars.buttons.firstMatch.tap() }
        app.buttons["Library Options"].tap()
    }

    func testAppIconPickerListsFourIconsAndChecksTheChosenOne() {
        let app = launch()
        openLibraryOptions(app)
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 30)); settings.tap()
        let themes = app.buttons["Themes"].firstMatch
        XCTAssertTrue(themes.waitForExistence(timeout: 30)); themes.tap()
        let rows = ["theo", "flatTheo", "mark", "nightGlasses"].map { app.buttons["app-icon-\($0)"].firstMatch }
        XCTAssertTrue(rows[0].waitForExistence(timeout: 30))
        for row in rows { XCTAssertTrue(row.exists) }
        XCTAssertTrue(rows[0].isSelected, "the main icon is checked on a fresh install")
        shot("App Icon picker", app)
        rows[2].tap()
        let selected = NSPredicate(format: "isSelected == true")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: selected, object: rows[2])], timeout: 30), .completed)
        shot("App Icon picker, Mark chosen", app)
        rows[0].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: selected, object: rows[0])], timeout: 30), .completed)
    }

    func testImportFromListsObsidianDraftsAndDayOne() {
        let app = launch()
        openLibraryOptions(app)
        shot("Library Options", app)
        let from = app.buttons["Import From"].firstMatch
        XCTAssertTrue(from.waitForExistence(timeout: 30)); from.tap()
        for name in ["Obsidian Vault", "Drafts", "Day One"] { XCTAssertTrue(app.buttons[name].firstMatch.waitForExistence(timeout: 30), name) }
        shot("Import From", app)
    }

    func testExportMenuIsGroupedIntoThreeLists() {
        let app = launch()
        app.buttons["new-note"].tap()
        let actions = app.descendants(matching: .any)["Note Actions"].firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 90)); actions.tap()
        let export = app.buttons["Export Note"].firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 30)); export.tap()
        for name in ["Markdown", "TextBundle", "Plain Text", "HTML", "PDF", "Rich Text", "Word (DOCX)", "ePub", "JPG Image"] {
            XCTAssertTrue(app.buttons[name].firstMatch.waitForExistence(timeout: 30), name)
        }
        shot("Export Note menu", app)
    }
}
