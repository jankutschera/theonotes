// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import Foundation
import SwiftUI
import TheoNotesCore
import Testing
@testable import TheoNotes

private func scratchDefaults() -> UserDefaults {
    UserDefaults(suiteName: "WhatsNew-\(UUID().uuidString)")!
}

private let sample = ReleaseNotes(version: "1.3.0", markdown: "- One.\n- Two.\n- Three.\n")!

@Suite struct AppVersionTests {
    @Test func comparesNumbersAndPadsMissingParts() throws {
        #expect(try #require(AppVersion("1.10")) > (try #require(AppVersion("1.9.9"))))
        #expect(AppVersion("1.2") == AppVersion("1.2.0"))
    }

    @Test(arguments: ["", "1.", "1.2-beta", "$(MARKETING_VERSION)", "1.2.3.4.5"])
    func refusesWhatIsNotAVersion(_ text: String) {
        #expect(AppVersion(text) == nil)
    }
}

@Suite struct ReleaseNotesTests {
    @Test func readsTheBulletLines() {
        #expect(ReleaseNotes(version: "1", markdown: "\n- A.\r\nnot a bullet\n-  B. \n- \n")?.bullets == ["A.", "B."])
        #expect(ReleaseNotes(version: "1", markdown: "# Nothing\n") == nil)
    }

    @Test func groupsBulletsUnderHeadings() {
        let notes = ReleaseNotes(version: "1", markdown: "## Mac\n- A.\n## Empty\n## Phone\n- B.\n- C.\n")
        #expect(notes?.sections == [.init(heading: "Mac", bullets: ["A."]), .init(heading: "Phone", bullets: ["B.", "C."])])
        #expect(notes?.bullets == ["A.", "B.", "C."])
    }

    @Test func theAppShipsNotesForItsOwnVersion() throws {
        let version = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let notes = try #require(ReleaseNotes.bundled(version: version))
        #expect((3...60).contains(notes.bullets.count))
    }
}

@MainActor
@Suite struct WhatsNewTests {
    private func launch(_ version: String, newLibrary: Bool = false, notes: ReleaseNotes? = sample, _ defaults: UserDefaults) -> WhatsNew {
        WhatsNew(version: version, notes: notes, isNewLibrary: newLibrary, defaults: defaults)
    }

    @Test func aFreshInstallShowsNothingThenOrLater() {
        let defaults = scratchDefaults()
        #expect(launch("1.3.0", newLibrary: true, defaults).takeDue() == nil)
        #expect(launch("1.3.0", defaults).takeDue() == nil)
    }

    @Test func anUpdateFromAVersionThatRecordedNothingShowsOnce() {
        let defaults = scratchDefaults()
        let first = launch("1.3.0", defaults)
        #expect(first.takeDue() == sample)
        #expect(first.takeDue() == nil)
        #expect(launch("1.3.0", defaults).takeDue() == nil)
    }

    @Test func aHigherVersionShowsAndALowerOrEqualOneDoesNot() {
        let defaults = scratchDefaults()
        defaults.set("1.3.0", forKey: WhatsNew.lastVersionKey)
        #expect(launch("1.2.0", defaults).takeDue() == nil)
        #expect(launch("1.3.0", defaults).takeDue() == nil)
        #expect(launch("1.4.0", defaults).takeDue() == sample)
        #expect(defaults.string(forKey: WhatsNew.lastVersionKey) == "1.4.0")
    }

    @Test func aLaunchWithoutAWindowAsksAgain() {
        let defaults = scratchDefaults()
        _ = launch("1.3.0", defaults)
        #expect(launch("1.3.0", defaults).takeDue() == sample)
    }

    @Test func aVersionWithoutNotesIsOnlyRecorded() {
        let defaults = scratchDefaults()
        #expect(launch("1.3.1", notes: nil, defaults).takeDue() == nil)
        #expect(defaults.string(forKey: WhatsNew.lastVersionKey) == "1.3.1")
    }

    @Test func theFirstMainWindowGetsTheSheetAndHelpReopensIt() throws {
        let root = URL(fileURLWithPath: "/tmp/theo-whatsnew-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppModel(environment: try AppEnvironment(paths: AppPaths(root: root)), defaults: scratchDefaults())
        app.activate = {}
        app.whatsNew = launch("1.3.0", scratchDefaults())
        let first = app.makeMainWindow()
        let second = app.makeMainWindow()
        #expect(first.whatsNew == sample)
        #expect(second.whatsNew == nil)
        first.whatsNew = nil
        app.showWhatsNew()
        #expect(first.whatsNew == sample || second.whatsNew == sample)
    }

    @Test func helpWithNoMainWindowAsksForExactlyOne() throws {
        let root = URL(fileURLWithPath: "/tmp/theo-whatsnew-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppModel(environment: try AppEnvironment(paths: AppPaths(root: root)), defaults: scratchDefaults())
        app.activate = {}
        app.whatsNew = launch("1.3.0", newLibrary: true, scratchDefaults())
        var requests = 0
        app.openWindowRequest = { _ in requests += 1 }
        app.showWhatsNew()
        #expect(requests == 1)
        #expect(app.makeMainWindow().whatsNew == sample)
    }
}

@MainActor
@Suite struct UpdateSetupTests {
    @Test func onlyAnExplicitYesTurnsUpdatesOn() {
        #expect(UpdatesController.isAvailable(infoDictionary: [UpdatesController.availableInfoKey: "YES"]))
        for value in ["NO", "$(THEONOTES_UPDATES)", ""] {
            #expect(!UpdatesController.isAvailable(infoDictionary: [UpdatesController.availableInfoKey: value]))
        }
        #expect(!UpdatesController.isAvailable(infoDictionary: nil))
    }

    /// The test host is a Debug build: it must never be able to replace itself with the published app.
    @Test func theDevelopmentBuildMakesNoUpdater() {
        #expect(Bundle.main.object(forInfoDictionaryKey: UpdatesController.availableInfoKey) as? String == "NO")
        #expect(!UpdatesController.live().isAvailable)
    }

    @Test func infoPlistAsksDailyAndRequiresSignatures() throws {
        func value(_ key: String) -> Any? { Bundle.main.object(forInfoDictionaryKey: key) }
        #expect(value("SUFeedURL") as? String == "https://download.theonotes.app/appcast.xml")
        #expect(Data(base64Encoded: try #require(value("SUPublicEDKey") as? String))?.count == 32)
        #expect(value("SUEnableAutomaticChecks") as? Bool == true)
        #expect(value("SUScheduledCheckInterval") as? Int == 86400)
        #expect(value("SUAutomaticallyUpdate") == nil)
        #expect(value("SUVerifyUpdateBeforeExtraction") as? Bool == true)
        #expect(value("SURequireSignedFeed") as? Bool == true)
        // Without the zero, Sparkle accepts a badly signed feed after 20 days of failures.
        #expect(value("SUSignedFeedFailureExpirationInterval") as? Int == 0)
    }

    /// Offscreen renders for the design pass; the window is never ordered front.
    /// `TEST_RUNNER_THEONOTES_SNAPSHOT_DIR=<dir> xcodebuild … test`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["THEONOTES_SNAPSHOT_DIR"] != nil))
    func renderWhatsNewSheet() async throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["THEONOTES_SNAPSHOT_DIR"]))
        let version = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("release-notes/1.3.0.md")
        let next = try #require(ReleaseNotes(version: "1.3.0", markdown: String(contentsOf: url, encoding: .utf8)))
        let current = try #require(ReleaseNotes.bundled(version: version))
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for notes in [next, current] {
                let hosting = NSHostingView(
                    rootView: WhatsNewSheet(notes: notes, close: {}).background(Color(nsColor: .windowBackgroundColor)))
                hosting.appearance = NSAppearance(named: appearance)
                hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
                let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: appearance)
                window.contentView = hosting
                hosting.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(400))
                let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:]))
                    .write(to: directory.appendingPathComponent("whats-new-\(notes.version)-\(name).png"))
                window.contentView = nil
                window.close()
            }
        }
    }
}
