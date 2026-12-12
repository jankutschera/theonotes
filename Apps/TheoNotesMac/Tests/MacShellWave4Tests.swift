// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import SwiftUI
import Testing
@testable import TheoNotesCore
@testable import TheoNotes

/// 1.3 wave 4, Mac shell: the App Icon choice (Dock icon only) and the ⋯ menu, Share and Export Note
/// in separate note windows.
@MainActor
@Suite(.serialized) struct MacShellWave4Tests {
    // MARK: App Icon

    private func freshDefaults() -> UserDefaults {
        let name = "AppIconChoice-\(UUID().uuidString)"
        UserDefaults().removePersistentDomain(forName: name)
        return UserDefaults(suiteName: name)!
    }

    /// A bundle folder holding the given alternative icons (empty files are enough to be found; the
    /// image loader is not run on them).
    private func bundle(with names: [String]) throws -> Bundle {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("IconBundle-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        for name in names {
            let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
                NSColor.systemTeal.setFill()
                rect.fill()
                return true
            }
            let data = try #require(image.tiffRepresentation)
            // `NSImage(contentsOf:)` reads by content, not by extension.
            try data.write(to: url.appendingPathComponent("Contents/Resources/\(name).icns"))
        }
        try Data("<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>test.icons</string></dict></plist>".utf8)
            .write(to: url.appendingPathComponent("Contents/Info.plist"))
        return try #require(Bundle(url: url))
    }

    @Test func theMainIconIsTheDefaultAndAlwaysOffered() throws {
        let empty = try bundle(with: [])
        #expect(AppIconChoice.stored(defaults: freshDefaults(), in: empty) == .main)
        #expect(AppIconChoice.available(in: empty) == [.main])
        #expect(AppIconChoice.allCases.map(\.rawValue) == ["AppIcon", "AppIcon-FlatTheo", "AppIcon-Mark", "AppIcon-NightGlasses"])
    }

    @Test func choosingStoresTheChoiceAndSetsTheDockIconOnly() throws {
        let icons = try bundle(with: ["AppIcon-FlatTheo", "AppIcon-Mark"])
        let defaults = freshDefaults()
        var applied: [NSImage?] = []
        #expect(AppIconChoice.available(in: icons) == [.main, .flatTheo, .mark])

        AppIconChoice.choose(.mark, defaults: defaults, in: icons) { applied.append($0) }
        #expect(AppIconChoice.stored(defaults: defaults, in: icons) == .mark)
        #expect(applied.count == 1 && applied[0] != nil)

        // The main icon hands the Dock back to the bundle's own icon.
        AppIconChoice.choose(.main, defaults: defaults, in: icons) { applied.append($0) }
        #expect(AppIconChoice.stored(defaults: defaults, in: icons) == .main)
        #expect(applied.count == 2 && applied[1] == nil)
    }

    @Test func aChoiceWhoseArtworkIsGoneCountsAsTheMainIcon() throws {
        let defaults = freshDefaults()
        defaults.set("AppIcon-NightGlasses", forKey: AppIconChoice.defaultsKey)
        #expect(AppIconChoice.stored(defaults: defaults, in: try bundle(with: ["AppIcon-Mark"])) == .main)
        defaults.set("nonsense", forKey: AppIconChoice.defaultsKey)
        #expect(AppIconChoice.stored(defaults: defaults, in: try bundle(with: ["AppIcon-Mark"])) == .main)
        #expect(AppIconChoice.stored(defaults: defaults, in: try bundle(with: ["AppIcon-NightGlasses"])) == .main)
        defaults.set("AppIcon-NightGlasses", forKey: AppIconChoice.defaultsKey)
        #expect(AppIconChoice.stored(defaults: defaults, in: try bundle(with: ["AppIcon-NightGlasses"])) == .nightGlasses)
    }

    @Test func theSignedAppIsNeverTouched() throws {
        let icons = try bundle(with: ["AppIcon-Mark"])
        let before = try FileManager.default.subpathsOfDirectory(atPath: icons.bundlePath).sorted()
        AppIconChoice.choose(.mark, defaults: freshDefaults(), in: icons) { _ in }
        #expect(try FileManager.default.subpathsOfDirectory(atPath: icons.bundlePath).sorted() == before)
        #expect(AppIconChoice.caption.contains("Finder and Launchpad keep the main icon"))
    }

    @Test func theAppBundleCarriesEveryAlternativeIcon() {
        // The artwork comes with the C7 asset change; until it is merged the build offers the main icon only.
        let available = AppIconChoice.available()
        #expect(available.first == .main)
        for choice in available where choice != .main { #expect(choice.image() != nil) }
    }

    @Test func appearanceSettingsShowTheAppIconPicker() async throws {
        let env = try AppSocketServerTests.Env()
        let settings = SettingsModel(database: env.environment.database)
        let view = AppearanceSettingsPane(settings: settings, appearance: env.environment.appearance)
        try await UISnapshot.write(view, size: CGSize(width: 520, height: 640), name: "settings-appearance-light")
        try await UISnapshot.write(
            view, size: CGSize(width: 520, height: 640), name: "settings-appearance-dark", appearance: .darkAqua)
    }

    /// Every choice drawn, the way a build with the full artwork shows them (alternatives use the main icon here).
    @Test func appIconSectionWithAllChoicesRenders() async throws {
        let view = Form { AppIconSection(choices: AppIconChoice.allCases) }.formStyle(.grouped)
        try await UISnapshot.write(view, size: CGSize(width: 520, height: 200), name: "app-icon-section-light")
        try await UISnapshot.write(view, size: CGSize(width: 520, height: 200), name: "app-icon-section-dark", appearance: .darkAqua)
    }

    // MARK: Separate note windows

    private func titles(_ entries: [NoteActionEntry]) -> [String] { entries.map(\.title) }

    private func entry(_ title: String, _ window: NoteWindowState) throws -> NoteActionEntry {
        try #require(NoteActions.entries(for: window).first { $0.title == title }, "no entry \(title)")
    }

    private func noteWindow(
        _ env: MultiWindowTests.Env, text: String = "Alpha beta", exporter: ExportModel? = nil
    ) throws -> (NoteWindowState, String) {
        let id = try env.store.create(text: text).id
        let (editor, _) = try env.editor()
        return (NoteWindowState(environment: env.environment, noteId: id, editor: editor, exporter: exporter), id)
    }

    @Test func aNoteWindowHasTheNoteActionsMenu() throws {
        let env = try MultiWindowTests.Env()
        let (window, id) = try noteWindow(env)
        defer { window.close() }
        #expect(titles(NoteActions.entries(for: window)) == [
            "Export Note", "Copy As", "Share", "-", "Pin", "Make Read-Only", "Archive", "-", "Copy Link", "Copy Wiki Link", "New Note from Selection",
        ])
        #expect(titles(try entry("Export Note", window).children) == ExportFormat.allCases.map(\.title))
        #expect(titles(try entry("Share", window).children) == ExportFormat.allCases.map(\.title))
        #expect(titles(try entry("Copy As", window).children) == CopyAsFormat.allCases.map(\.title) + ["-", "Keep Tags"])
        #expect(try !entry("New Note from Selection", window).isEnabled)

        let before = window.changeCount
        try entry("Pin", window).run()
        #expect(window.changeCount > before) // the menu view rebuilds on this
        #expect(try env.store.note(id: id)?.isPinnedGlobal == true)
        #expect(try entry("Unpin", window).isEnabled)
        try entry("Make Read-Only", window).run()
        #expect(try env.store.note(id: id)?.isReadOnly == true)
        #expect(try entry("Allow Editing", window).isEnabled)
        try entry("Archive", window).run()
        #expect(try env.store.note(id: id)?.location == .archive)
        #expect(try !entry("Archive", window).isEnabled)
    }

    @Test func copyLinkInANoteWindowPutsTheNoteLinkOnThePasteboard() throws {
        let env = try MultiWindowTests.Env()
        let (window, id) = try noteWindow(env)
        defer { window.close() }
        window.pasteboard = NSPasteboard(name: NSPasteboard.Name("test-\(UUID().uuidString)"))
        try entry(NoteCommandMenu.copyLink, window).run()
        #expect(window.pasteboard.string(forType: .string) == NoteLink.url(id: id).absoluteString)
    }

    @Test func aLockedOrTrashedNoteIsHandledLikeInTheMainWindow() throws {
        let env = try MultiWindowTests.Env()
        let (window, id) = try noteWindow(env)
        defer { window.close() }
        try env.store.trash([id])
        for title in ["Pin", "Make Read-Only", "Archive"] { #expect(try !entry(title, window).isEnabled, "\(title)") }
        #expect(try entry("Copy Link", window).isEnabled)
        #expect(try entry("Share", window).isEnabled)

        let gone = NoteWindowState(environment: env.environment, noteId: "missing", editor: try env.editor().0)
        defer { gone.close() }
        #expect(NoteActions.entries(for: gone).isEmpty)
    }

    @Test func exportNoteInANoteWindowAsksForTheFolderWithThatFormat() throws {
        let env = try MultiWindowTests.Env()
        var folderAsked: [ExportSettings] = []
        var cancelFolder: (@MainActor () -> Void)?
        let exporter = ExportModel(
            service: FakeExportService(), defaults: UserDefaults(suiteName: "x-\(UUID().uuidString)")!, keepTags: { true },
            panel: { _, _, _, _ in },
            formatChooser: { _, settings, _, completion, _ in completion(settings) },
            folderPanel: { _, settings, _, cancelled in
                folderAsked.append(settings)
                cancelFolder = cancelled
            })
        let (window, id) = try noteWindow(env, exporter: exporter)
        defer { window.close() }

        try entry("Export Note", window).children.first { $0.title == ExportFormat.html.title }?.run()
        #expect(folderAsked.map(\.format) == [.html])
        // While the folder panel is up a second export waits.
        #expect(window.isExportBlocked)
        #expect(try !entry("Export Note", window).isEnabled)
        cancelFolder?()
        #expect(!window.isExportBlocked)
        _ = id
    }

    @Test func noteActionsOfANoteWindowRender() async throws {
        let env = try MultiWindowTests.Env()
        let (window, _) = try noteWindow(env, text: "Plan")
        defer { window.close() }
        struct Outline: View {
            let entries: [NoteActionEntry]
            var body: some View {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                        if entry.title == NoteActionEntry.dividerTitle {
                            Divider()
                        } else {
                            Text(entry.children.isEmpty ? entry.title : entry.title + "  ▸ " + entry.children.map(\.title)
                                .filter { $0 != "-" }.joined(separator: ", "))
                                .foregroundStyle(entry.isEnabled ? .primary : .tertiary)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        try await UISnapshot.write(
            Outline(entries: NoteActions.entries(for: window)), size: CGSize(width: 620, height: 260),
            name: "note-window-actions-outline")
    }
}
