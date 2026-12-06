// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import GRDB
import SwiftUI
import Testing
@testable import TheoNotesCore
@testable import TheoNotes

/// 1.3 wave 3, Mac shell: the attachment browser and the fixes from the wave-2 design pass.
@MainActor
@Suite(.serialized) struct MacShellWave3Tests {
    private func file(_ name: String, note: String, size: Int? = 1_200_000, uti: String? = nil) -> LibraryAttachment {
        LibraryAttachment(
            id: name, noteId: note, noteTitle: note, filename: name, uti: uti, byteSize: size,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test func viewMenuHasAttachments() {
        let view = NSApp.mainMenu?.items.first { $0.submenu?.title == "View" }?.submenu
        view?.delegate?.menuNeedsUpdate?(view!)
        #expect(view?.items.contains { $0.title == AttachmentBrowserText.title } == true)
    }

    @Test func browserFiltersByFileAndNoteNameAndDescribesARow() {
        let files = [file("Map.pdf", note: "Trip"), file("photo.png", note: "Holiday", size: nil)]
        #expect(AttachmentBrowserText.matching(files, query: "  ") == files)
        #expect(AttachmentBrowserText.matching(files, query: "map").map(\.filename) == ["Map.pdf"])
        #expect(AttachmentBrowserText.matching(files, query: "holi").map(\.filename) == ["photo.png"])
        #expect(AttachmentBrowserText.matching(files, query: "zzz").isEmpty)
        #expect(AttachmentBrowserText.detail(files[0]).hasPrefix("Trip · "))
        #expect(AttachmentBrowserText.detail(files[0]).components(separatedBy: " · ").count == 3)
        #expect(AttachmentBrowserText.detail(files[1]).components(separatedBy: " · ").count == 2)
        #expect(AttachmentBrowserText.detail(file("a", note: "")).hasPrefix("Untitled · "))
        #expect(AttachmentBrowserText.symbol(files[0]) == "doc.richtext")
        #expect(AttachmentBrowserText.symbol(files[1]) == "photo")
        #expect(AttachmentBrowserText.symbol(file("noextension", note: "x")) == "doc")
        #expect(AttachmentBrowserText.count(1) == "1 file" && AttachmentBrowserText.count(2) == "2 files")
    }

    @Test func openingFromTheBrowserClosesItAndShowsTheNote() throws {
        let env = try AppSocketServerTests.Env()
        let id = try env.store.create(text: "Filed").id
        _ = try env.store.create(text: "Other")
        try env.store.archive([id])
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        main.model.refresh()
        main.showsAttachments = true

        main.openFromAttachments(id)

        #expect(!main.showsAttachments)
        #expect(main.model.scope == .archive)
        #expect(main.model.focusedNoteID == id)
    }

    @Test func openingFromTheBrowserEndsASearchThatWouldLeaveTheNote() async throws {
        let env = try AppSocketServerTests.Env()
        let id = try env.store.create(text: "Filed").id
        _ = try env.store.create(text: "Needle")
        try env.store.archive([id])
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        main.model.refresh()
        main.model.search.query = "needle"
        try await waitUntil("search results") { main.model.search.resultIDs != nil }

        main.openFromAttachments(id)

        #expect(!main.model.search.isActive)
        #expect(main.model.scope == .archive)
        #expect(main.model.focusedNoteID == id)
        #expect(main.model.items.contains { $0.id == id })
    }

    @Test func listFollowsWritesOfAnotherProcess() async throws {
        let env = try AppSocketServerTests.Env()
        let list = AttachmentList()
        let following = Task { await list.followOtherProcesses(env.environment) }
        defer { following.cancel() }
        // A second connection with no notifier: only the post below tells the list.
        let other = NoteStore(db: try AppDatabase(path: env.environment.paths.database), notifier: nil, paths: env.environment.paths)
        _ = try other.create(text: "# CLI\n" + AttachmentMarkdown.link(for: "from-cli.pdf"))

        try await waitUntil("the file written elsewhere") {
            env.environment.notifier.post()
            return list.files?.map(\.filename) == ["from-cli.pdf"]
        }
    }

    @Test func linkPreviewsAreOffUntilTurnedOnInGeneralSettings() async throws {
        let env = try AppSocketServerTests.Env()
        #expect(!TheoNotesCore.Settings(db: env.environment.database).loadLinkPreviews)
        let settings = SettingsModel(database: env.environment.database)
        let pane = SettingsPane(tab: .general, settings: settings, environment: env.environment)
        try await UISnapshot.write(pane.frame(width: 500), size: CGSize(width: 500, height: 760), name: "settings-general-light")
        try await UISnapshot.write(
            pane.frame(width: 500), size: CGSize(width: 500, height: 760), name: "settings-general-dark", appearance: .darkAqua)
    }

    @Test func attachmentBrowserRenders() async throws {
        let env = try AppSocketServerTests.Env()
        for (title, name) in [
            ("Trip to Lisbon", "boarding-pass.pdf"), ("Trip to Lisbon", "tram-map.png"), ("Interview", "recording.m4a"),
            ("Invoices", "a-very-long-file-name-for-the-invoice-of-the-first-quarter-final-version.zip"),
        ] {
            _ = try env.store.create(text: "# \(title)\n" + AttachmentMarkdown.link(for: name))
        }
        let browser = AttachmentBrowser(environment: env.environment, open: { _ in }, close: {})
        try await UISnapshot.write(browser, size: AttachmentBrowser.size, name: "attachments-light")
        try await UISnapshot.write(browser, size: AttachmentBrowser.size, name: "attachments-dark", appearance: .darkAqua)

        let empty = try AppSocketServerTests.Env()
        try await UISnapshot.write(
            AttachmentBrowser(environment: empty.environment, open: { _ in }, close: {}),
            size: AttachmentBrowser.size, name: "attachments-empty")

        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        main.model.refresh()
        try await UISnapshot.write(SidebarRows(state: main), size: CGSize(width: 240, height: 420), name: "sidebar-attachments")
    }

    @Test func removeLockWorksOnAnOpenNoteTheListNoLongerShows() throws {
        let env = try AppSocketServerTests.Env()
        let id = try env.store.create(text: "Kept #t").id
        _ = try env.store.create(text: "Other #t")
        try env.lock(id)
        let (main, _, _) = try env.mainWindow()
        defer { main.close() }
        main.model.selectScope(.tag("t"))
        main.model.refresh()
        main.model.selectNotes([id])
        main.showFocusedNote()
        try env.environment.database.pool.write {
            try $0.execute(sql: "DELETE FROM note_tag WHERE noteId = ?", arguments: [id])
        }
        main.model.refresh()
        #expect(main.model.unlistedFocusedItem?.id == id)
        let entry = try #require(NoteActions.entries(for: main).first { $0.title == NotePrivacyMenu.removeLock })
        #expect(entry.isEnabled)
        // A search that doesn't match the note must not keep it off the list Remove Lock works on.
        main.model.search.query = "other"
        entry.run()
        #expect(!main.model.search.isActive)
        #expect(main.model.items.contains { $0.id == id })
        #expect(main.model.selectedNoteIDs == [id])
    }
}

private struct SidebarRows: View {
    let state: MainWindowState
    @FocusState private var pane: Pane?

    var body: some View {
        SidebarView(model: state.model, showNoteCounts: true, pane: $pane, showAttachments: {})
    }
}
