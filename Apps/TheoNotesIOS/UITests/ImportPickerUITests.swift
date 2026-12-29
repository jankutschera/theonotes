// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import XCTest

/// The system picker of the Bear and Evernote entries must let the right file be chosen (it must not grey it out).
/// Opt-in, on a disposable simulator with ImportSample.bear2bk and ImportTravel.enex staged in Files ▸ On My iPhone.
@MainActor
final class ImportPickerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        #if targetEnvironment(simulator)
        try XCTSkipUnless(ProcessInfo.processInfo.environment["THEONOTES_LOCAL_FILES_IMPORT"] == "1",
                          "Enable only on a disposable simulator with the sample files staged in Files.")
        #else
        throw XCTSkip("Local Files fixtures are restricted to disposable simulators.")
        #endif
    }

    func testBearAndEvernotePickersLetTheirFilesBeChosen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-library"]
        app.launch()
        XCTAssertTrue(app.buttons["new-note"].waitForExistence(timeout: 90))
        try choose("Bear", file: "ImportSample", title: "Import From Bear", in: app)
        try choose("Evernote", file: "ImportTravel", title: "Import From Evernote", in: app)
    }

    private func choose(_ entry: String, file: String, title: String, in app: XCUIApplication) throws {
        if !app.buttons["Library Options"].waitForExistence(timeout: 30) { app.navigationBars.buttons.firstMatch.tap() }
        app.buttons["Library Options"].tap()
        let from = app.buttons["Import From"].firstMatch
        XCTAssertTrue(from.waitForExistence(timeout: 15)); from.tap()
        XCTAssertTrue(app.buttons[entry].firstMatch.waitForExistence(timeout: 15)); app.buttons[entry].firstMatch.tap()
        if app.buttons["Browse"].waitForExistence(timeout: 10) { app.buttons["Browse"].tap() }
        let local = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "On My iPhone")).firstMatch
        if !local.waitForExistence(timeout: 5), app.navigationBars.buttons["Browse"].exists { app.navigationBars.buttons["Browse"].tap() }
        if local.waitForExistence(timeout: 15) { local.tap() }
        let cell = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", file)).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 20), app.debugDescription)
        let tree = XCTAttachment(screenshot: app.screenshot()); tree.name = "\(entry) picker"; tree.lifetime = .keepAlways; add(tree)
        XCTAssertTrue(cell.isEnabled, "\(file) is greyed out in the \(entry) picker")
        cell.tap()
        if app.buttons["Open"].exists { app.buttons["Open"].tap() }
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 30), "the options step for \(entry) did not open")
        app.buttons["Cancel"].tap()
    }
}
