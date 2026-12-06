// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppIntents
import AppKit
import CoreSpotlight
import Foundation
import GRDB
import Testing
import TheoNotesCore
@testable import TheoNotes

/// The Mac's Shortcuts actions, Spotlight index and on-screen note (C2, U3, U4) against a test library.
@Suite(.serialized) @MainActor struct MacShortcutTests {
    typealias Env = AppSocketServerTests.Env

    private func withEnv(_ body: (Env) async throws -> Void) async throws {
        let env = try Env()
        let live = MacShortcutRuntime.app
        MacShortcutRuntime.app = { env.app }
        defer { MacShortcutRuntime.app = live }
        try await body(env)
    }

    private func note(_ env: Env, _ id: String) throws -> Note { try #require(try env.store.note(id: id)) }

    @Test func theActionsCreateFindReadAppendPinTagArchiveAndTrash() async throws {
        try await withEnv { env in
            var create = CreateShortcutNote()
            create.text = "body zqx"
            create.noteTitle = "Plan"
            let made = try #require(try await create.perform().value)
            #expect(try note(env, made.id).text == "# Plan\nbody zqx")

            var find = FindShortcutNotes()
            find.query = "zqx"
            #expect(try await find.perform().value?.map(\.id) == [made.id])
            #expect(try await ShortcutNoteQuery().entities(for: [made.id, "missing"]).map(\.id) == [made.id])
            #expect(try await ShortcutNoteQuery().suggestedEntities().map(\.id) == [made.id])
            #expect(try await ShortcutNoteQuery().entities(matching: "zqx").map(\.id) == [made.id])

            var append = AppendToShortcutNote()
            append.note = made
            append.text = " more"
            _ = try await append.perform()
            var read = ReadShortcutNote()
            read.note = made
            #expect(try await read.perform().value == "# Plan\nbody zqx more")

            var file = AppendFileToShortcutNote()
            file.note = made
            file.file = IntentFile(data: Data("hello".utf8), filename: "hello.txt")
            _ = try await file.perform()
            #expect(try note(env, made.id).text.hasSuffix("\n" + AttachmentMarkdown.link(for: "hello.txt")))

            var pin = PinShortcutNote()
            pin.note = made
            pin.pinned = true
            _ = try await pin.perform()
            #expect(try note(env, made.id).isPinnedGlobal)

            var tags = AddTagsToShortcutNote()
            tags.note = made
            tags.tags = ["work/ideas"]
            _ = try await tags.perform()
            #expect(NoteParser.metadata(for: try note(env, made.id).text).tags.contains("work/ideas"))

            var archive = ArchiveShortcutNote()
            archive.note = made
            _ = try await archive.perform()
            #expect(try note(env, made.id).location == .archive)

            var trash = TrashShortcutNote()
            trash.note = made
            _ = try await trash.perform()
            #expect(try note(env, made.id).location == .trash)
            await #expect(throws: (any Error).self) { _ = try await read.perform() }
        }
    }

    @Test func openingShowsTheNoteTheTagAndTheWorkspace() async throws {
        try await withEnv { env in
            let id = try env.store.create(text: "# Route\n#Work/Ideas").id
            let (main, _, _) = try env.mainWindow()
            defer { main.close() }
            var activated = 0
            env.app.activate = { activated += 1 }

            var open = OpenShortcutNote()
            open.note = ShortcutNote(id: id, title: "Route")
            _ = try await open.perform()
            #expect(main.model.focusedNoteID == id)

            var tag = OpenShortcutTag()
            tag.tag = "#work/ideas"
            _ = try await tag.perform()
            #expect(main.model.scope == .tag("Work/Ideas"))

            var workspace = OpenShortcutWorkspace()
            workspace.tag = "work"
            _ = try await workspace.perform()
            #expect(main.model.workspace == Workspace(path: "Work"))
            _ = try await CloseShortcutWorkspace().perform()
            #expect(main.model.workspace == nil)

            tag.tag = "nothing"
            await #expect(throws: (any Error).self) { _ = try await tag.perform() }

            try env.store.recordOpened(noteId: id)
            #expect(try await LastViewedShortcutNote().perform().value?.id == id)
            #expect(activated > 0)
        }
    }

    @Test func exportAndBackupReturnFiles() async throws {
        try await withEnv { env in
            let id = try env.store.create(text: "# Ferry\n\nBook it").id
            var export = ExportShortcutNote()
            export.note = ShortcutNote(id: id, title: "Ferry")
            export.format = .markdown
            let file = try #require(try await export.perform().value)
            #expect(file.filename == "Ferry.md")
            #expect(String(decoding: file.data, as: UTF8.self).contains("Book it"))
            let backup = try #require(try await BackUpShortcutLibrary().perform().value)
            #expect(backup.filename.hasPrefix("Theo Notes Backup "))
            #expect(!backup.data.isEmpty)
        }
    }

    @Test func aLockedAppAndALockedNoteGiveNothingAway() async throws {
        try await withEnv { env in
            let open = try env.store.create(text: "# Open zqx").id
            let secret = try env.store.create(text: "# Secret zqx").id
            try env.lock(secret)
            #expect(try await ShortcutNoteQuery().suggestedEntities().map(\.id) == [open])
            #expect(env.environment.noteForSystem(id: secret) == nil)
            #expect(env.environment.noteForSystem(id: open) != nil)

            await env.engageAppLock()
            #expect(try await ShortcutNoteQuery().suggestedEntities().isEmpty)
            #expect(try await ShortcutNoteQuery().entities(for: [open]).isEmpty)
            #expect(env.environment.noteForSystem(id: open) == nil)
            var create = CreateShortcutNote()
            create.text = "x"
            await #expect(throws: MacShortcutService.Failure.accessDenied) { _ = try await create.perform() }
            await #expect(throws: MacShortcutService.Failure.accessDenied) { _ = try await BackUpShortcutLibrary().perform() }
            #expect(!MacSystemSearch.open(
                identifier: NoteIndexItem.identifier(noteID: open, paths: env.paths), in: env.app))
        }
    }

    // MARK: Spotlight

    @MainActor final class FakeIndex: NoteSpotlightIndex {
        var items: [String: NoteIndexItem] = [:]
        func removeAll(completion: @escaping @MainActor (Error?) -> Void) {
            items = [:]
            completion(nil)
        }
        func index(_ entries: [NoteIndexItem], completion: @escaping @MainActor (Error?) -> Void) {
            for entry in entries { items[entry.noteID] = entry }
            completion(nil)
        }
        var titles: Set<String> { Set(items.values.map(\.title)) }
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test func theIndexFollowsEditsLocksTrashAndAppLock() async throws {
        try await withEnv { env in
            let id = try env.store.create(text: "# One").id
            let other = try env.store.create(text: "# Two").id
            let fake = FakeIndex()
            let search = MacSystemSearch(
                environment: env.environment, indexer: NoteSpotlightIndexer(index: fake, debounce: .milliseconds(10)))
            try await wait { fake.titles == ["One", "Two"] }
            let revision = try #require(try env.store.revision(id: id))
            _ = try env.store.updateText(id: id, text: "# Edited", expectedRevision: revision)
            try await wait { fake.titles == ["Edited", "Two"] }
            try env.lock(id)
            try await wait { fake.titles == ["Two"] }
            // Another process writes the library: only the change notification tells the app.
            let outside = try AppDatabase(path: env.paths.database)
            defer { try? outside.pool.close() }
            try NoteStore(db: outside, notifier: ChangeNotifier(), paths: env.paths).trash([other])
            try await wait { fake.items.isEmpty }
            _ = try env.store.create(text: "# Three")
            try await wait { fake.titles == ["Three"] }
            await env.engageAppLock()
            try await wait { fake.items.isEmpty }
            withExtendedLifetime(search) {}
        }
    }

    @Test func aSearchHitIsTheNoteItNames() async throws {
        try await withEnv { env in
            let id = try env.store.create(text: "# Hit").id
            let entry = try #require(try NoteIndexItem.load(database: env.environment.database, paths: env.paths)
                .first { $0.noteID == id })
            let item = MacSystemSpotlightIndex.item(entry)
            #expect(item.uniqueIdentifier == NoteIndexItem.identifier(noteID: id, paths: env.paths))
            #expect(item.expirationDate.timeIntervalSinceNow > 6 * 24 * 60 * 60)
            let (main, _, _) = try env.mainWindow()
            defer { main.close() }
            env.app.activate = {}
            #expect(MacSystemSearch.open(identifier: item.uniqueIdentifier, in: env.app))
            #expect(main.model.focusedNoteID == id)
            #expect(!MacSystemSearch.open(identifier: "someone.else." + id, in: env.app))
        }
    }

    /// AppKit finds the Spotlight hit handler by its selector; a near miss would compile and never run.
    @Test func theAppDelegateAnswersAContinuedActivity() {
        #expect(AppDelegate.instancesRespond(to: #selector(NSApplicationDelegate.application(_:continue:restorationHandler:))))
    }

    @Test func theNoteOnScreenIsNamedToTheSystem() async throws {
        try await withEnv { env in
            let made = try env.store.create(text: "# On screen")
            let activity = NSUserActivity(activityType: OpenNoteActivity.type)
            OpenNoteActivity.describe(activity, note: made)
            #expect(activity.title == "On screen")
            #expect(activity.appEntityIdentifier == EntityIdentifier(for: ShortcutNote(made)))
            #expect(!activity.isEligibleForSearch)
            #expect(!activity.isEligibleForHandoff)
        }
    }
}
