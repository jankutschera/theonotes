// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import SwiftUI
import Testing
import TheoNotesCore
@testable import TheoNotes

/// 1.3 wave 2, Mac shell: the ⋯ menu on the open note, Share, Merge Notes, the list options, the
/// marked section in the contents list and New Note from Selection in the right-click menu.
@MainActor
@Suite(.serialized) struct MacShellWave2Tests {
    private func menuPaths() -> [String] {
        var found: [String] = []
        func walk(_ menu: NSMenu, path: String) {
            menu.delegate?.menuNeedsUpdate?(menu)
            for item in menu.items where !item.isHidden && !item.isSeparatorItem {
                found.append(path + item.title)
                if let submenu = item.submenu { walk(submenu, path: path + item.title + " > ") }
            }
        }
        for top in NSApp.mainMenu?.items ?? [] { if let submenu = top.submenu { walk(submenu, path: top.title + " > ") } }
        return found
    }

    /// The window's palette for a snapshot: the app's own follows the test host, which stays light.
    private static func palette(_ appearance: NSAppearance.Name) throws -> ShellPalette {
        let id = appearance == .darkAqua ? "baerchen-dark" : "baerchen-red"
        let theme = try #require(ThemeCatalog.all().first { $0.id == id })
        return ShellPalette.resolve(
            ResolvedAppearance(theme: theme, reduceMotion: false, reduceTransparency: false, increaseContrast: false))
    }

    private func titles(_ entries: [NoteActionEntry]) -> [String] { entries.map(\.title) }

    private func entry(_ title: String, _ window: MainWindowState) throws -> NoteActionEntry {
        try #require(NoteActions.entries(for: window).first { $0.title == title }, "no entry \(title)")
    }

    private func show(_ id: String, in window: MainWindowState, scope: SidebarScope = .notes) {
        window.model.selectScope(scope)
        window.model.refresh()
        window.model.selectNotes([id])
        window.showFocusedNote()
    }

    // MARK: Menu bar

    @Test func menuBarHasMergeExportShareAndTheListOptions() {
        let paths = menuPaths()
        #expect(paths.contains("Note > Merge Notes"), "\(paths)")
        for format in ExportFormat.allCases {
            #expect(paths.contains("Note > Export Note > \(format.title)"))
            #expect(paths.contains("Note > Share > \(format.title)"))
        }
        #expect(paths.contains("View > Hide Notes of Subtags"))
        #expect(paths.contains("View > Hide Attachment Previews"))
    }

    @Test func menuBarHasTheEditorExtras() {
        let paths = menuPaths()
        #expect(paths.contains("Edit > \(EditorExtras.endEditingTitle)"), "\(paths)")
        #expect(paths.contains("View > \(EditorExtras.tagQuickOpenTitle)"))
        #expect(paths.contains { $0.hasSuffix("Word Count") && $0.hasPrefix("View > ") })
        #expect(paths.contains { $0.hasSuffix("History Bar") && $0.hasPrefix("View > ") })
    }

    @Test func noteCommandStateForMergeAndOneNoteCommands() throws {
        let env = try AppSocketServerTests.Env()
        let a = try env.store.create(text: "A").id, b = try env.store.create(text: "B").id
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        main.model.refresh()
        func state(_ ids: Set<String>, _ scope: SidebarScope = .notes) -> NoteCommandState {
            NoteCommandState(scope: scope, items: main.model.items, selectedNoteIDs: ids, counts: SidebarCounts())
        }
        #expect(state([a, b]).canMerge && !state([a, b]).canExportOne)
        #expect(!state([a]).canMerge && state([a]).canExportOne)
        #expect(!state([a, b], .trash).canMerge)
        try env.lock(b)
        main.model.refresh()
        #expect(!state([a, b]).canMerge)
        #expect(!state([b]).canExportOne)
    }

    // MARK: ⋯ menu

    @Test func noteActionsStructureAndAvailability() throws {
        let env = try AppSocketServerTests.Env()
        let (main, editor, _) = try env.mainWindow()
        defer { main.close() }
        #expect(NoteActions.entries(for: main).isEmpty)

        let id = try env.store.create(text: "Alpha beta").id
        show(id, in: main)
        #expect(titles(NoteActions.entries(for: main)) == [
            "Export Note", "Copy As", "Share", "-", "Pin", "Make Read-Only", "Archive", "Lock Note", "-",
            "Copy Link", "Copy Wiki Link", "New Note from Selection",
        ])
        #expect(titles(try entry("Export Note", main).children) == ExportFormat.allCases.map(\.title))
        #expect(titles(try entry("Share", main).children) == ExportFormat.allCases.map(\.title))
        #expect(titles(try entry("Copy As", main).children) == CopyAsFormat.allCases.map(\.title) + ["-", "Keep Tags"])
        #expect(try ["Export Note", "Copy As", "Share", "Pin", "Make Read-Only", "Archive", "Lock Note", "Copy Link"]
            .allSatisfy { try entry($0, main).isEnabled })
        #expect(try !entry("New Note from Selection", main).isEnabled)
        _ = editor.handle(.selectionChanged(noteId: id, anchor: 0, head: 5))
        #expect(try entry("New Note from Selection", main).isEnabled)

        try env.store.setReadOnly(id, readOnly: true)
        main.model.refresh()
        #expect(try entry("Allow Editing", main).isEnabled)
        #expect(try entry("Share", main).isEnabled)
        try env.store.setReadOnly(id, readOnly: false)

        try env.store.archive([id])
        show(id, in: main, scope: .archive)
        #expect(try !entry("Archive", main).isEnabled)
        #expect(try entry("Pin", main).isEnabled)

        try env.store.trash([id])
        show(id, in: main, scope: .trash)
        for title in ["Pin", "Make Read-Only", "Archive", "Lock Note"] { #expect(try !entry(title, main).isEnabled, "\(title)") }
        #expect(try entry("Copy Link", main).isEnabled && entry("Share", main).isEnabled)

        let locked = try env.store.create(text: "Secret").id
        try env.lock(locked)
        show(locked, in: main)
        for title in ["Export Note", "Copy As", "Share"] { #expect(try !entry(title, main).isEnabled, "\(title)") }
        #expect(try entry("Remove Lock from Note", main).isEnabled)
    }

    /// Typing changes the note's text on every key and the list refreshes each time; building the ⋯ menu
    /// for it must not go back to the database for the note's location and wiki link (1.3.x typing lag).
    @Test func typingDoesNotReadTheDatabaseForTheNoteActions() throws {
        let env = try AppSocketServerTests.Env()
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        var note = try env.store.create(text: "Alpha beta\n\nBody")
        show(note.id, in: main)
        _ = NoteActions.entries(for: main)
        let before = main.model.noteActionDatabaseReads

        for key in 1...20 {
            note = try env.store.updateText(id: note.id, text: "Alpha beta\n\nBody" + String(repeating: "x", count: key), expectedRevision: note.revision)
            main.model.refresh()
            #expect(try entry("Copy Wiki Link", main).isEnabled)
            #expect(try entry("Archive", main).isEnabled)
        }
        #expect(main.model.noteActionDatabaseReads == before, "reads while typing: \(main.model.noteActionDatabaseReads - before)")
    }

    @Test func copyWikiLinkFollowsTheTitleAndTheListAfterTheMenuWasCached() throws {
        let env = try AppSocketServerTests.Env()
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        let first = try env.store.create(text: "Alpha")
        show(first.id, in: main)
        #expect(try entry("Copy Wiki Link", main).isEnabled)
        let renamed = try env.store.updateText(id: first.id, text: "", expectedRevision: first.revision)
        main.model.refresh()
        #expect(try !entry("Copy Wiki Link", main).isEnabled, "an untitled note has no wiki link")
        _ = try env.store.updateText(id: first.id, text: "Beta", expectedRevision: renamed.revision)
        main.model.refresh()
        #expect(try entry("Copy Wiki Link", main).isEnabled)
    }

    /// With duplicate titles the most recently modified note is the link target, so typing in the older
    /// one makes it the target, and another note changing its title or date changes it too, with the
    /// focused note's own title and the list size unchanged.
    @Test func copyWikiLinkFollowsTheDuplicateTitleResolution() async throws {
        let env = try AppSocketServerTests.Env()
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let older = try env.store.create(text: "Dup\n\nolder", now: t0)
        let newer = try env.store.create(text: "Dup\n\nnewer", now: t0 + 10)
        show(older.id, in: main)
        #expect(try !entry("Copy Wiki Link", main).isEnabled, "the older of two notes is shadowed")

        // (a) typing in the older note makes it the newest, so it becomes the target
        let typed = try env.store.updateText(id: older.id, text: "Dup\n\nolder typed", expectedRevision: older.revision, now: t0 + 20)
        main.model.refresh()
        #expect(try entry("Copy Wiki Link", main).isEnabled, "typing in the older note makes it the target")

        // (b) the other note is edited later: the focused note is shadowed again, its title and the list unchanged
        let count = main.model.items.count
        _ = try env.store.updateText(id: newer.id, text: "Dup\n\nnewer typed", expectedRevision: newer.revision, now: t0 + 30)
        await settle { (try? self.entry("Copy Wiki Link", main).isEnabled) == false }
        #expect(try !entry("Copy Wiki Link", main).isEnabled, "a competing note edited later shadows the open note")
        #expect(main.model.items.count == count)

        // (c) the other note is renamed away: the open note is the only candidate again
        let renamed = try env.store.note(id: newer.id)!
        _ = try env.store.updateText(id: newer.id, text: "Other\n\nnewer typed", expectedRevision: renamed.revision, now: t0 + 40)
        await settle { (try? self.entry("Copy Wiki Link", main).isEnabled) == true }
        #expect(try entry("Copy Wiki Link", main).isEnabled, "a competing note renamed away frees the title")
        _ = typed
    }

    @Test func copyWikiLinkFollowsAnotherProcessesWrites() throws {
        let env = try AppSocketServerTests.Env()
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        // The CLI or MCP process writes through its own connection: this process's observations never see it.
        let cli = NoteStore(db: try AppDatabase(path: env.environment.paths.database), notifier: nil, paths: env.environment.paths)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let older = try env.store.create(text: "Dup\n\nolder", now: t0)
        let newer = try env.store.create(text: "Dup\n\nnewer", now: t0 + 10)
        show(older.id, in: main)
        #expect(try !entry("Copy Wiki Link", main).isEnabled, "the older of two notes is shadowed")

        // The newer note is renamed away by the other process: the open note is the only candidate.
        _ = try cli.updateText(id: newer.id, text: "Other\n\nnewer", expectedRevision: newer.revision, now: t0 + 20)
        main.model.refresh() // what the cross-process notifier calls
        #expect(try entry("Copy Wiki Link", main).isEnabled == (main.model.wikiLinkText(noteId: older.id) != nil))
        #expect(try entry("Copy Wiki Link", main).isEnabled, "a competing note renamed by another process frees the title")

        // The other process edits a note back to the same title, later: the open note is shadowed again.
        let renamed = try #require(try cli.note(id: newer.id))
        _ = try cli.updateText(id: newer.id, text: "Dup\n\nback", expectedRevision: renamed.revision, now: t0 + 30)
        main.model.refresh()
        #expect(try !entry("Copy Wiki Link", main).isEnabled, "a competing note edited by another process shadows the open note")
    }

    /// Lets the main run loop deliver database observations (they arrive asynchronously).
    private func settle(timeout: TimeInterval = 3, until condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func noteActionsActOnTheOpenNote() throws {
        let env = try AppSocketServerTests.Env()
        let other = try env.store.create(text: "Other").id
        let id = try env.store.create(text: "Alpha beta").id
        let (main, editor, _) = try env.mainWindow()
        defer { main.close() }
        let pasteboard = NSPasteboard(name: .init("test.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        main.model.pasteboard = pasteboard
        show(id, in: main)
        // The list's selection grew; the menu still acts on the note the editor shows.
        main.model.selectNotes([id, other])

        try entry("Pin", main).run()
        #expect(try env.store.note(id: id)?.isPinnedGlobal == true)
        #expect(try env.store.note(id: other)?.isPinnedGlobal == false)
        try entry("Make Read-Only", main).run()
        #expect(try env.store.note(id: id)?.isReadOnly == true)
        try entry("Allow Editing", main).run()
        try entry("Copy Link", main).run()
        #expect(pasteboard.string(forType: .string) == NoteLink.url(id: id).absoluteString)

        _ = editor.handle(.selectionChanged(noteId: id, anchor: 6, head: 10))
        try entry("New Note from Selection", main).run()
        let copy = try #require(main.model.focusedNoteID)
        #expect(copy != id)
        #expect(try env.store.note(id: copy)?.text == "beta")

        show(id, in: main)
        try entry("Archive", main).run()
        #expect(try env.store.note(id: id)?.location == .archive)
        #expect(try env.store.note(id: other)?.location == .notes)
    }

    @Test func pinAndReadOnlyKeepAnOpenNoteTheListNoLongerShows() throws {
        let env = try AppSocketServerTests.Env()
        let id = try env.store.create(text: "Kept #t").id
        _ = try env.store.create(text: "Other #t")
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        show(id, in: main, scope: .tag("t"))
        try env.store.removeTag("t", from: [id])
        main.model.refresh()
        #expect(main.model.unlistedFocusedItem?.id == id)

        try entry("Pin", main).run()
        #expect(main.model.focusedNoteID == id)
        try entry("Make Read-Only", main).run()
        #expect(main.model.focusedNoteID == id)
        let note = try #require(try env.store.note(id: id))
        #expect(note.isPinnedGlobal && note.isReadOnly)
    }

    // MARK: Merge

    @Test func mergeIsNotUndoneWhileTheMergedNoteCannotBeSaved() throws {
        let env = try AppSocketServerTests.Env()
        let a = try env.store.create(text: "A").id, b = try env.store.create(text: "B").id
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        main.model.refresh()
        main.model.selectNotes([a, b])
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        #expect(main.model.mergeSelected(undoManager: undo))
        undo.endUndoGrouping()
        let merged = try #require(main.model.focusedNoteID)
        let session = try env.environment.session(for: merged)
        let end = session.text.utf16.count
        _ = session.apply(
            txId: "tx-1", baseRevision: session.revision,
            changeSet: ChangeSet(sections: [.retain(end), .replace(deleteLength: 0, insert: " typed")]), origin: nil)
        env.environment.sessionFlushFault = { $0 == merged ? CocoaError(.fileWriteUnknown) : nil }

        undo.undo()

        #expect(try env.store.note(id: merged) != nil)
        #expect(try env.store.note(id: a)?.location == .trash)
        #expect(session.text.hasSuffix(" typed"))
        #expect(main.model.banner == .commandFailed(action: "undo merge"))
        env.environment.sessionFlushFault = nil
    }

    @Test func mergeTakesListOrderAndUndoesInOneStep() throws {
        let env = try AppSocketServerTests.Env()
        let first = try env.store.create(text: "First #red").id
        let second = try env.store.create(text: "Second #blue").id
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        main.model.refresh()
        let order = main.model.items.map(\.id)
        let texts = try order.map { try #require(try env.store.note(id: $0)).text }
        main.model.selectNotes([first, second])
        let undo = UndoManager()
        undo.groupsByEvent = false

        undo.beginUndoGrouping()
        #expect(main.model.mergeSelected(undoManager: undo))
        undo.endUndoGrouping()
        let merged = try #require(main.model.focusedNoteID)
        #expect(try env.store.note(id: merged)?.text == texts.joined(separator: "\n\n"))
        #expect(try env.store.note(id: first)?.location == .trash)
        #expect(try env.store.note(id: second)?.location == .trash)
        #expect(undo.undoActionName == "Merge Notes")

        undo.undo()
        #expect(try env.store.note(id: merged) == nil)
        #expect(try env.store.note(id: first)?.location == .notes)
        #expect(main.model.selectedNoteIDs == [first, second])

        undo.redo()
        #expect(try env.store.note(id: first)?.location == .trash)
        #expect(main.model.items.count == 1)
    }

    @Test func mergeOfOneNoteIsRefused() throws {
        let env = try AppSocketServerTests.Env()
        let id = try env.store.create(text: "Only").id
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        show(id, in: main)
        #expect(!main.model.mergeSelected(undoManager: nil))
        #expect(main.model.banner == .commandFailed(action: "merge"))
        #expect(try env.store.note(id: id)?.location == .notes)
    }

    // MARK: Share

    @Test func shareBuildsMarkdownWithItsAttachments() async throws {
        let env = try AppSocketServerTests.Env()
        let root = env.root.appendingPathComponent("share", isDirectory: true)
        let note = try env.store.importNote(ImportedNoteDraft(
            text: "# Trip\n\n![](photo.png)", createdAt: .now, modifiedAt: .now,
            attachments: [ImportedAttachment(filename: "photo.png", data: Data([0x89, 0x50, 0x4E, 0x47]))]))
        let urls = try await ShareNote.items(
            noteId: note.id, format: .markdown, keepTags: true, environment: env.environment, root: root)
        // The Markdown links to `Trip/photo.png`, so both travel in one archive that keeps the folder.
        #expect(urls.map(\.lastPathComponent) == ["Trip.zip"], "\(urls)")
        let archive = try Data(contentsOf: try #require(urls.first))
        for entry in ["Trip/Trip.md", "Trip/Trip/photo.png"] {
            #expect(archive.range(of: Data(entry.utf8)) != nil, "missing \(entry)")
        }

        let plain = try env.store.create(text: "# Plain").id
        let single = try await ShareNote.items(
            noteId: plain, format: .markdown, keepTags: true, environment: env.environment, root: root)
        #expect(single.map(\.lastPathComponent) == ["Plain.md"])

        // A fresh copy survives, an old one goes.
        ShareNote.removeCopies(in: root, olderThan: ShareNote.keptFor)
        #expect(FileManager.default.fileExists(atPath: urls[0].path))
        ShareNote.removeCopies(in: root, olderThan: ShareNote.keptFor, now: .now.addingTimeInterval(ShareNote.keptFor + 1))
        #expect(!FileManager.default.fileExists(atPath: urls[0].path))

        let bundle = try await ShareNote.items(
            noteId: note.id, format: .textBundle, keepTags: true, environment: env.environment, root: root)
        #expect(bundle.map(\.pathExtension) == ["textbundle"], "a package is shared whole")
    }

    @Test func aNoteLockedWhileItsExportRanIsNotOffered() async throws {
        let env = try AppSocketServerTests.Env()
        let root = env.root.appendingPathComponent("share", isDirectory: true)
        let id = try env.store.create(text: "# Late").id
        let urls = try await ShareNote.items(
            noteId: id, format: .markdown, keepTags: true, environment: env.environment, root: root)
        #expect(ShareNote.offerable(urls, noteId: id, environment: env.environment) == urls)

        try env.lock(id)

        #expect(ShareNote.offerable(urls, noteId: id, environment: env.environment).isEmpty)
        #expect(!urls.isEmpty && urls.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func shareNeverOffersALockedNote() async throws {
        let env = try AppSocketServerTests.Env()
        let root = env.root.appendingPathComponent("share", isDirectory: true)
        let id = try env.store.create(text: "Secret").id
        try env.lock(id)
        var offered: [[URL]] = []
        var failures = 0
        let presenter = ShareNote.present
        ShareNote.present = { urls, _ in offered.append(urls) }
        defer { ShareNote.present = presenter }
        await ShareNote.start(
            noteId: id, format: .markdown, keepTags: true, environment: env.environment, window: nil, root: root,
            failed: { failures += 1 }
        ).value
        #expect(offered.isEmpty && failures == 1)

        let open = try env.store.create(text: "Open").id
        await ShareNote.start(
            noteId: open, format: .plainText, keepTags: true, environment: env.environment, window: nil, root: root,
            failed: { failures += 1 }
        ).value
        #expect(offered.map { $0.map(\.pathExtension) } == [["txt"]])
        #expect(failures == 1)
    }

    // MARK: List options

    @Test func listOptionsNarrowTheTagListButNotSearch() async throws {
        let env = try AppSocketServerTests.Env()
        let parent = try env.store.create(text: "Parent apple #trip").id
        let child = try env.store.importNote(ImportedNoteDraft(
            text: "Child apple #trip/day\n\n![](photo.png)", createdAt: .now, modifiedAt: .now,
            attachments: [ImportedAttachment(filename: "photo.png", data: Data([0x89, 0x50, 0x4E, 0x47]))])).id
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        main.model.selectScope(.tag("trip"))
        main.model.refresh()
        #expect(Set(main.model.items.map(\.id)) == [parent, child])
        #expect(main.model.items.first { $0.id == child }?.firstImageFilename == "photo.png")

        env.app.settings.set(.hideSubtagNotes, true)
        env.app.settings.set(.hideAttachmentPreviews, true)
        main.model.refresh()
        #expect(main.model.items.map(\.id) == [parent])

        main.model.search.query = "apple"
        let deadline = ContinuousClock.now + .seconds(30)
        while main.model.search.isAwaitingNewResults, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(Set(main.model.items.map(\.id)) == [parent, child])
        #expect(main.model.items.allSatisfy { $0.firstImageFilename == nil && !$0.hasAttachments })

        main.model.search.query = ""
        struct List: View {
            let state: MainWindowState
            @FocusState private var pane: Pane?
            var body: some View { NoteListView(state: state, pane: $pane) }
        }
        env.app.settings.set(.hideSubtagNotes, false)
        main.model.refresh()
        try await UISnapshot.write(List(state: main), size: CGSize(width: 300, height: 320), name: "list-previews-hidden")
    }

    // MARK: Contents

    @Test func contentsMarksTheSectionTheEditorReports() async throws {
        let env = try AppSocketServerTests.Env()
        let id = try env.store.create(text: "# Plan\n\nText\n\n## Morning\n\nText\n\n## Evening\n\nText").id
        let (main, editor, _) = try env.mainWindow()
        defer { main.close() }
        show(id, in: main)
        main.info.tab = .contents
        main.info.refresh()
        #expect(main.info.headings.count == 3)
        #expect(main.info.currentHeading == nil)
        _ = editor.handle(.currentHeading(noteId: id, index: 1))
        #expect(main.info.currentHeading == 1)

        for (name, appearance) in [("contents-current-light", NSAppearance.Name.aqua), ("contents-current-dark", .darkAqua)] {
            for detached in [false, true] {
                let palette = try Self.palette(appearance)
                try await UISnapshot.write(
                    InfoPanelView(info: main.info, isDetached: detached).environment(\.shellPalette, palette),
                    size: CGSize(width: 320, height: 300), name: detached ? name + "-detached" : name, appearance: appearance)
            }
        }
    }

    // MARK: Hooks from lane SYS

    @Test func lockViewShowsThePasswordHint() async throws {
        let fixture = try await LockedFixture()
        defer { fixture.destroy() }
        let model = { LockedNoteModel(vault: fixture.vault, noteId: fixture.noteId, title: LockedFixture.title) }
        #expect(model().passwordHint == nil)
        try await fixture.vault.changePassword(old: LockedFixture.password, new: "next", hint: "the blue house by the ferry, second floor")
        fixture.vault.relock()
        let shown = model()
        #expect(shown.visibleStrings.contains(PasswordHintLine.text("the blue house by the ferry, second floor")))
        for (name, appearance) in [("locked-note-hint-light", NSAppearance.Name.aqua), ("locked-note-hint-dark", .darkAqua)] {
            let palette = try Self.palette(appearance)
            try await UISnapshot.write(
                LockedNoteView(model: shown).environment(\.shellPalette, palette),
                size: CGSize(width: 480, height: 360), name: name, appearance: appearance)
        }
    }

    @Test func openingANotePublishesItToTheWidgets() async throws {
        let env = try ShareInboxDrainTests.Env()
        let note = try env.store.create(text: "# Ferry")
        env.environment.recordOpened(noteId: note.id)
        await env.waitUntil { WidgetSnapshot.read(container: env.container)?.inbox.contains { $0.id == note.id } == true }
        #expect(WidgetSnapshot.read(container: env.container)?.inbox.contains { $0.id == note.id } == true)
    }

    // MARK: Right-click

    @Test func rightClickHasNewNoteFromSelectionAfterCopyAs() {
        var ran = 0
        let menu = NSMenu()
        let copy = NSMenuItem(title: "Copy", action: nil, keyEquivalent: "")
        copy.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierCopy")
        menu.addItem(copy)
        menu.addItem(NSMenuItem(title: "Paste", action: nil, keyEquivalent: ""))
        var shown = EditorMenuState.unavailable
        shown.canOpenLink = true
        EditorContextMenu.customize(
            menu, state: shown, perform: { _ in },
            copyAs: .init(perform: { _ in }, keepTags: true, setKeepTags: { _ in }),
            newNoteFromSelection: { ran += 1 })
        #expect(menu.items.map(\.title) == ["Copy", "Copy As", "New Note from Selection", "Paste"])
        let item = menu.items[2] as? ClosureMenuItem
        _ = item?.target?.perform(item?.action, with: item)
        #expect(ran == 1)
    }

    // MARK: Design pass

    /// A native menu has no offscreen render: this draws the ⋯ menu's data, enabled state included.
    @Test func noteActionsOutlineRenders() async throws {
        let env = try AppSocketServerTests.Env()
        let id = try env.store.create(text: "Plan").id
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        show(id, in: main)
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
            Outline(entries: NoteActions.entries(for: main)), size: CGSize(width: 620, height: 300), name: "note-actions-outline")
    }
}
