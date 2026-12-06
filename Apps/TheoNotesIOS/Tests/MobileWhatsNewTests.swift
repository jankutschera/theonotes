// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import BaerchenIOS

@Suite(.serialized) @MainActor struct MobileWhatsNewTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "MobileWhatsNew-\(UUID().uuidString)")! }
    private let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""

    @Test func theAppBundlesTheNotesOfItsOwnVersion() throws {
        let notes = try #require(ReleaseNotes.bundled(version: version))
        #expect(!notes.bullets.isEmpty)
    }

    @Test func aFreshInstallSkipsTheSheetAndRecordsTheVersion() throws {
        let store = defaults()
        let whatsNew = try #require(WhatsNew.forLaunch(isNewLibrary: true, defaults: store))
        #expect(whatsNew.takeDue() == nil)
        #expect(store.string(forKey: WhatsNew.lastVersionKey) == version)
    }

    @Test func anUpdateShowsTheSheetOnceThenNeverForThisVersion() throws {
        let store = defaults()
        store.set("0.0.1", forKey: WhatsNew.lastVersionKey)
        let first = try #require(WhatsNew.forLaunch(isNewLibrary: false, defaults: store))
        #expect(first.takeDue()?.version == version)
        #expect(first.takeDue() == nil)
        let relaunch = try #require(WhatsNew.forLaunch(isNewLibrary: false, defaults: store))
        #expect(relaunch.takeDue() == nil)
    }

    @Test func aVersionWithoutNotesShowsNothing() throws {
        let store = defaults()
        store.set("0.0.1", forKey: WhatsNew.lastVersionKey)
        let whatsNew = WhatsNew(version: "9.9.9", notes: ReleaseNotes.bundled(version: "9.9.9"), isNewLibrary: false, defaults: store)
        #expect(whatsNew.takeDue() == nil)
    }

    @Test func theMacOnlySectionIsLeftOut() throws {
        let notes = try #require(ReleaseNotes(version: "1.3.0", markdown: "## On Mac, iPhone and iPad\n- A.\n## On Mac\n- B.\n"))
        #expect(MobileWhatsNewList.sections(of: notes).map(\.heading) == ["On Mac, iPhone and iPad"])
    }
}
