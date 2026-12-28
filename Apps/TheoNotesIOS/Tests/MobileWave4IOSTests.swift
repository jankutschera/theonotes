// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import TheoNotesCore
import Foundation
import Testing
import UIKit
@testable import BaerchenIOS

/// Wave 4 on iPhone and iPad: the App Icon picker and the Import From entries.
@MainActor private final class FakeIconSwitcher: MobileIconSwitching {
    var supportsAlternateIcons = true
    var alternateIconName: String?
    var failure: Error?
    func setAlternateIconName(_ name: String?) async throws {
        if let failure { throw failure }
        alternateIconName = name
    }
}

@Suite(.serialized) @MainActor struct MobileWave4IOSTests {
    // MARK: App icon (C7)

    @Test func theIconNamesAreTheAssetNamesAndTheMainIconIsNil() {
        #expect(MobileAppIcon.allCases.map(\.iconName) == [nil, "AppIcon-FlatTheo", "AppIcon-Mark", "AppIcon-NightGlasses"])
        #expect(MobileAppIcon(iconName: "AppIcon-Mark") == .mark)
        #expect(MobileAppIcon(iconName: "Retired") == .theo)
        for icon in MobileAppIcon.allCases { #expect(UIImage(named: icon.preview) != nil, "\(icon.preview) is missing") }
    }

    @Test func theCurrentIconIsCheckedAndAChoiceIsPassedToTheSystem() async {
        let system = FakeIconSwitcher()
        system.alternateIconName = "AppIcon-NightGlasses"
        let model = MobileAppIconModel(switcher: system)
        #expect(model.selected == .nightGlasses)
        await model.choose(.theo)
        #expect(system.alternateIconName == nil && model.selected == .theo)
        await model.choose(.flatTheo)
        #expect(system.alternateIconName == "AppIcon-FlatTheo" && model.selected == .flatTheo)
    }

    @Test func aRefusedChangeKeepsTheOldIconAndSaysSo() async {
        let system = FakeIconSwitcher()
        system.failure = CocoaError(.userCancelled)
        let model = MobileAppIconModel(switcher: system)
        await model.choose(.mark)
        #expect(model.selected == .theo && model.errorMessage != nil)
        system.failure = nil
        await model.choose(.mark)
        #expect(model.selected == .mark && model.errorMessage == nil)
    }

    @Test func theSectionIsHiddenWhereTheSystemOffersNoAlternateIcons() {
        let system = FakeIconSwitcher()
        system.supportsAlternateIcons = false
        #expect(!MobileAppIconModel(switcher: system).isAvailable)
    }

    // MARK: Import From (C5)

    private func makeLibrary() throws -> MobileLibrary {
        try MobileLibrary(paths: AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("wave4-import-" + UUID().uuidString)))
    }

    @Test func eachImportSourceOffersItsOwnFileTypes() {
        #expect(MobileImportSource.obsidian.allowedTypes.contains(.folder) && MobileImportSource.obsidian.allowedTypes.contains(.zip))
        #expect(MobileImportSource.drafts.allowedTypes.count == 2 && MobileImportSource.drafts.allowedTypes.contains { $0.preferredFilenameExtension == "json" })
        #expect(MobileImportSource.dayOne.allowedTypes == [.zip, .folder])
        #expect(MobileImportSource.notes.allowedTypes == [.item])
        #expect(!MobileImportSource.obsidian.offersFirstLineTitle && MobileImportSource.drafts.offersFirstLineTitle)
    }

    /// The shared sample exports the core importer tests use (`Fixtures/import`).
    private func sample(_ path: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/import").appendingPathComponent(path)
    }

    @Test func theNewSourcesOfferTheirOwnFilesAndSayWhichFileToChoose() {
        let allSources: [MobileImportSource] = [.notes, .bear, .appleNotesExport, .evernote, .notion, .obsidian, .drafts, .dayOne]
        #expect(allSources.dropFirst().allSatisfy { $0.message != nil && $0.title.hasPrefix("Import From ") })
        // Bear and Evernote offer any file: their extensions are not declared by the app, so a typed filter could grey out a valid file.
        #expect(MobileImportSource.bear.allowedTypes == [.item] && MobileImportSource.evernote.allowedTypes == [.item])
        #expect(MobileImportSource.bear.message?.contains("backup") == true && MobileImportSource.bear.message?.contains("TextBundle") == true)
        #expect(MobileImportSource.appleNotesExport.allowedTypes.contains(.folder) && MobileImportSource.appleNotesExport.allowedTypes.contains(.zip))
        #expect(MobileImportSource.notion.allowedTypes == [.zip, .folder])
        #expect(!MobileImportSource.appleNotesExport.offersFirstLineTitle && !MobileImportSource.appleNotesExport.offersNumberedTags)
        #expect(MobileImportSource.bear.offersFirstLineTitle && MobileImportSource.notion.offersNumberedTags)
    }

    @Test func aBearBackupBecomesNotes() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        let report = try await library.importNotes([sample("sample.bear2bk")], source: .bear)
        #expect(report.created >= 1 && report.errors.isEmpty)
        #expect(try library.store.allNotes().contains { $0.text.contains("First backed up note") })
    }

    @Test func anEvernoteExportBecomesNotes() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        let report = try await library.importNotes([sample("evernote/Travel.enex")], source: .evernote)
        #expect(report.created == 2 && report.errors.isEmpty)
        #expect(try library.store.allNotes().contains { $0.text.contains("Packing list") })
    }

    @Test func aNotionExportFolderBecomesNotes() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        let report = try await library.importNotes([sample("notion/markdown-export")], source: .notion)
        #expect(report.created >= 1 && report.errors.isEmpty)
        #expect(try library.store.allNotes().contains { $0.text.contains("Standup agenda") })
    }

    @Test func anAppleNotesExportKeepsItsFoldersAsTags() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        let export = library.paths.root.appendingPathComponent("Export", isDirectory: true)
        try FileManager.default.createDirectory(at: export.appendingPathComponent("Recipes"), withIntermediateDirectories: true)
        try Data("# Pancakes\n\nFlour and milk.\n".utf8).write(to: export.appendingPathComponent("Recipes/Pancakes.md"))
        let report = try await library.importNotes([export], source: .appleNotesExport)
        #expect(report.created == 1 && report.errors.isEmpty)
        let note = try #require(try library.store.allNotes().first)
        #expect(note.text.contains("Flour and milk") && note.text.lowercased().contains("#apple-notes/"))
    }

    @Test func anObsidianVaultKeepsFoldersAsTagsAndLinks() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        let vault = library.paths.root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vault.appendingPathComponent("Projects"), withIntermediateDirectories: true)
        try Data("Start here, see [[Plan]].\n".utf8).write(to: vault.appendingPathComponent("Home.md"))
        try Data("Steps\n".utf8).write(to: vault.appendingPathComponent("Projects/Plan.md"))
        let report = try await library.importNotes([vault], source: .obsidian)
        #expect(report.created == 2 && report.errors.isEmpty)
        let notes = try library.store.allNotes()
        let home = try #require(notes.first { $0.text.contains("Start here") })
        #expect(home.text.hasPrefix("# Home") && home.text.contains("[[Plan]]"))
        #expect(try #require(notes.first { $0.text.contains("Steps") }).text.lowercased().contains("#projects"))
    }

    @Test func aDraftsExportKeepsTagsAndPinsAFlaggedDraft() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        try FileManager.default.createDirectory(at: library.paths.root, withIntermediateDirectories: true)
        let file = library.paths.root.appendingPathComponent("Backup.draftsExport")
        try Data(#"[{"content":"Call the bakery","created_at":"2026-03-01T08:15:00Z","modified_at":"2026-03-02T09:00:00Z","tags":["errands"],"flagged":true,"folder":0}]"#.utf8).write(to: file)
        let report = try await library.importNotes([file], source: .drafts)
        #expect(report.created == 1 && report.errors.isEmpty)
        let note = try #require(try library.store.allNotes().first)
        #expect(note.text.contains("Call the bakery") && note.text.contains("#errands") && note.isPinnedGlobal)
    }

    @Test func aDayOneJournalBecomesOneNotePerEntry() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        try FileManager.default.createDirectory(at: library.paths.root, withIntermediateDirectories: true)
        let file = library.paths.root.appendingPathComponent("Journal.json")
        try Data(#"{"metadata":{"version":"1.0"},"entries":[{"uuid":"A","creationDate":"2026-04-10T18:30:00Z","text":"Evening walk\n\nWe saw a heron\\.","tags":["walks"]}]}"#.utf8).write(to: file)
        let report = try await library.importNotes([file], source: .dayOne)
        #expect(report.created == 1 && report.errors.isEmpty)
        let note = try #require(try library.store.allNotes().first)
        #expect(note.text.contains("We saw a heron.") && note.text.contains("#walks"))
    }

    // MARK: Wave 3 findings

    @Test func aTappedReminderIsHandledOnlyOnceTheEditorShowsTheNote() throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        let note = try library.store.create(text: "Water the plants")
        _ = try library.store.setPing(noteId: note.id, anchor: nil, fireAt: Date.now.addingTimeInterval(-60), now: Date.now.addingTimeInterval(-3600))
        library.refreshNextUp()
        guard case .reminder? = library.nextUp else { Issue.record("no reminder offered"); return }
        try library.openNextUp(in: MobileSceneNavigation())
        // No editor yet: the reminder is still there, and the card still shows it.
        #expect(library.nextUpAwaitingEditor != nil)
        if case .reminder? = library.nextUp {} else { Issue.record("the reminder was dropped before the note was shown") }
        library.finishNextUpOpen(noteId: "another-note")
        #expect(library.nextUpAwaitingEditor != nil)
        library.finishNextUpOpen(noteId: note.id)
        #expect(library.nextUpAwaitingEditor == nil)
        if case .reminder? = library.nextUp { Issue.record("the reminder was not handled when the note was shown") }
    }

    @Test func aSwipeThatBeganInAWideTableDoesNotOpenNoteInfo() async {
        let swipe = MobileNoteSwipe()
        var opened = 0
        swipe.action = { opened += 1 }
        swipe.touchStart = CGPoint(x: 200, y: 300)
        swipe.insideSidewaysScroller = { $0 == CGPoint(x: 200, y: 300) }
        await swipe.recognized()
        #expect(opened == 0)
        swipe.insideSidewaysScroller = { _ in false }
        await swipe.recognized()
        #expect(opened == 1)
        swipe.allowed = { false }
        await swipe.recognized()
        #expect(opened == 1)
        #expect(MobileNoteSwipe.sidewaysScrollerScript(at: CGPoint(x: 12, y: 34)).contains("elementFromPoint(12.0, 34.0)"))
    }
}
