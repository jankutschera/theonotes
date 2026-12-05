// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import SwiftUI
import Testing
import TheoNotesCore
import UIKit
@testable import BaerchenIOS

@Suite(.serialized) @MainActor struct MobileWave13IOSTests {
    private func makePaths() -> AppPaths {
        AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("ios-13-" + UUID().uuidString))
    }

    @Test func lockGraceExpiresOnlyAfterTheChosenDelay() {
        var grace = MobileLockGrace()
        let start = ContinuousClock.now
        grace.leave(at: start)
        grace.leave(at: start + .seconds(50)) // a second window leaving does not restart the clock
        #expect(!grace.expired(now: start + .seconds(59), delay: 60))
        #expect(grace.expired(now: start + .seconds(60), delay: 60))
        #expect(!grace.expired(now: start + .seconds(9999), delay: 0), "0 locked on leaving; nothing runs out later")
        let back = grace.back(at: start + .seconds(400), appDelay: 900, noteDelay: 300)
        #expect(!back.app && back.notes && !grace.isAway)
        #expect(MobileLockDelays.label(0) == "Immediately" && MobileLockDelays.label(60) == "1 minute")
        #expect(MobileLockDelays.label(300) == "5 minutes" && MobileLockDelays.label(3600) == "1 hour")
    }

    @Test func appLockWaitsForTheDelayAndDeviceLockEndsIt() async throws {
        let paths = makePaths()
        let library = try MobileLibrary(paths: paths)
        defer { try? library.close(); try? FileManager.default.removeItem(at: paths.root) }
        var now = ContinuousClock.now
        library.lockClock = { now }
        try await library.setAppLock(true) {}
        #expect(library.appLockDelay == 0, "iOS keeps locking at once until a delay is chosen")
        #expect(library.leaveForeground() && library.appLocked)
        library.unlockAppForTesting(); _ = library.returnToForeground(); library.unlockAppForTesting()

        library.setAppLockDelay(300)
        library.setAppLockDelay(7) // not an offered delay
        #expect(library.appLockDelay == 300)
        #expect(!library.leaveForeground() && !library.appLocked)
        now += .seconds(299)
        #expect(!library.returnToForeground() && !library.appLocked)
        _ = library.leaveForeground()
        now += .seconds(300)
        #expect(library.appLocked, "a request that arrives before a window returns sees the lock")
        #expect(library.returnToForeground() && library.appLocked)
        library.unlockAppForTesting()
        #expect(!library.deviceDidLock(), "a device-lock notice with a window on screen changes nothing")
        _ = library.leaveForeground()
        #expect(library.deviceDidLock() && library.appLocked)
    }

    @Test func lockDelaysAreStored() throws {
        let paths = makePaths()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let library = try MobileLibrary(paths: paths)
        #expect(library.noteRelockDelay == 0)
        library.setAppLockDelay(900); library.setNoteRelockDelay(60)
        try library.close()
        let again = try MobileLibrary(paths: paths)
        defer { try? again.close() }
        #expect(again.appLockDelay == 900 && again.noteRelockDelay == 60)
    }

    @Test func oneStartPickerHoldsContentAndTemplate() {
        #expect(MobileStartChoice.value(content: "date", template: "", known: ["t"]) == "date")
        #expect(MobileStartChoice.value(content: "date", template: "gone", known: ["t"]) == "date")
        let chosen = MobileStartChoice.value(content: "date", template: "t", known: ["t"])
        #expect(MobileStartChoice.parts(chosen, content: "date") == (content: "date", template: "t"))
        #expect(MobileStartChoice.parts("heading", content: "date") == (content: "heading", template: ""))
    }

    @Test func restoreDefaultsResetsTypographyOnly() {
        var preferences = MobilePreferences()
        preferences.fontSize += 4; preferences.lineHeight += 0.2; preferences.useDynamicType.toggle()
        preferences.keepTagsOnExport.toggle()
        let tags = preferences.keepTagsOnExport
        #expect(!preferences.hasDefaultTypography)
        preferences.restoreTypographyDefaults()
        #expect(preferences.hasDefaultTypography && preferences.fontSize == MobilePreferences().fontSize)
        #expect(preferences.keepTagsOnExport == tags)
    }

    @Test(arguments: [UIUserInterfaceStyle.light, .dark]) func filledAccentCarriesItsLabel(style: UIUserInterfaceStyle) throws {
        let traits = UITraitCollection(userInterfaceStyle: style)
        func luminance(_ name: String) throws -> Double {
            let color = try #require(UIColor(named: name, in: .main, compatibleWith: traits)).resolvedColor(with: traits)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            func channel(_ v: CGFloat) -> Double { v <= 0.04045 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4) }
            return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
        }
        let accent = try luminance("AccentColor"), label = try luminance("OnAccentColor")
        #expect((max(accent, label) + 0.05) / (min(accent, label) + 0.05) >= 4.5)
        #expect(MobileSurface.list.color(themeID: ThemeCatalog.defaultDarkId) != nil && MobileSurface.list.color(themeID: "dracula") == nil)
    }

    @Test(arguments: [320.0, 375.0, 700.0]) func eightBarCellsFitTheWidth(width: Double) {
        let host = UIHostingController(rootView: HStack(spacing: 0) { ForEach(0..<8, id: \.self) { _ in MobileBarIcon(name: "link") } })
        let size = host.sizeThatFits(in: CGSize(width: width, height: 60))
        #expect(size.width <= width + 0.5, "eight cells need \(size.width) of \(width) points")
    }

    @Test func tryAgainReplacesOnlyAPageThatNeverBecameReady() throws {
        let paths = makePaths()
        let library = try MobileLibrary(paths: paths)
        defer { try? library.close(); try? FileManager.default.removeItem(at: paths.root) }
        let note = try library.store.create(text: "# Stuck")
        let editor = MobileEditor(library: library)
        defer { try? editor.closeForPrivacy() }
        editor.webView.configuration.userContentController.removeAllScriptMessageHandlers()
        try editor.open(note.id)
        let session = try #require(editor.session)
        let stuck = editor.webView
        editor.retryOpening()
        #expect(editor.webView !== stuck && editor.session === session && !editor.ready)
        editor.webView.configuration.userContentController.removeAllScriptMessageHandlers()
        try editor.receive(.ready(version: EditorBridge.version), from: editor.webView)
        let ready = editor.webView
        editor.retryOpening()
        #expect(editor.webView === ready)
    }
}
