// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import TheoNotesCore
import Foundation
import Testing
@testable import BaerchenIOS

/// The 1.3 Shortcuts actions (C3, U3) against a test library.
@Suite @MainActor struct MobileShortcutActionTests {
    private func library() throws -> MobileLibrary {
        try MobileLibrary(paths: AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("actions-" + UUID().uuidString)))
    }

    private func close(_ library: MobileLibrary) {
        try? library.close()
        try? FileManager.default.removeItem(at: library.paths.root)
    }

    @Test func pinTagsArchiveAndTrashChangeOnlyWhatTheyName() throws {
        let library = try library()
        defer { close(library) }
        let service = MobileShortcutService(library: library)
        let note = try service.create(text: "# Plan\nbody", title: nil)
        #expect(try service.setPinned(true, id: note.id).isPinnedGlobal)
        #expect(try !service.setPinned(false, id: note.id).isPinnedGlobal)
        let tagged = try service.addTags([" work/ideas ", "two words", ""], to: note.id)
        #expect(NoteParser.metadata(for: tagged.text).tags.contains("work/ideas"))
        #expect(NoteParser.metadata(for: tagged.text).tags.contains("two words"))
        #expect(throws: MobileShortcutService.Failure.noTags) { try service.addTags(["  "], to: note.id) }
        #expect(try service.archive(id: note.id).location == .archive)
        #expect(throws: MobileShortcutService.Failure.readOnly) { try service.addTags(["late"], to: note.id) }
        #expect(throws: MobileShortcutService.Failure.readOnly) { try service.appendFile(data: Data("x".utf8), filename: "a.txt", to: note.id) }
        #expect(try service.trash(id: note.id).location == .trash)
        #expect(throws: MobileShortcutService.Failure.noteUnavailable) { try service.setPinned(true, id: note.id) }
    }

    @Test func anAppendedFileIsStoredAndLinkedOnItsOwnLine() throws {
        let library = try library()
        defer { close(library) }
        let service = MobileShortcutService(library: library)
        let note = try service.create(text: "# Files", title: nil)
        let updated = try service.appendFile(data: Data("hello".utf8), filename: "hello.txt", to: note.id)
        #expect(updated.text == "# Files\n" + AttachmentMarkdown.link(for: "hello.txt"))
        let url = try #require(try library.attachmentURL("hello.txt", noteID: note.id))
        #expect(try Data(contentsOf: url) == Data("hello".utf8))
    }

    @Test func tagsAndWorkspacesOpenOnlyWhenTheyExist() throws {
        let library = try library()
        defer { close(library) }
        let service = MobileShortcutService(library: library)
        _ = try service.create(text: "# A\n#Work/Ideas", title: nil)
        try service.openTag("#work/ideas")
        #expect(library.scope == .tag("Work/Ideas"))
        try service.openWorkspace("work")
        #expect(library.workspace == Workspace(path: "Work"))
        try service.closeWorkspace()
        #expect(library.workspace == nil)
        #expect(throws: MobileShortcutService.Failure.noSuchTag) { try service.openTag("nothing") }
        #expect(throws: MobileShortcutService.Failure.noSuchTag) { try service.openWorkspace("") }
    }

    @Test func theLastViewedNoteIsTheLatestEditorOpenThatIsStillThere() throws {
        let library = try library()
        defer { close(library) }
        let service = MobileShortcutService(library: library)
        let first = try service.create(text: "# First", title: nil)
        let second = try service.create(text: "# Second", title: nil)
        #expect(throws: MobileShortcutService.Failure.noRecentNote) { try service.lastViewedNote() }
        try library.store.recordOpened(noteId: first.id, now: Date(timeIntervalSince1970: 1_000))
        try library.store.recordOpened(noteId: second.id, now: Date(timeIntervalSince1970: 2_000))
        #expect(try service.lastViewedNote().id == second.id)
        try library.store.trash([second.id])
        #expect(try service.lastViewedNote().id == first.id)
    }

    @Test func exportReturnsOneFileAndBackupABackup() async throws {
        let library = try library()
        defer { close(library) }
        let service = MobileShortcutService(library: library)
        let note = try service.create(text: "# Export me\n\nbody", title: nil)
        let markdown = try await service.export(id: note.id, format: .markdown)
        #expect(markdown.filename == "Export me.md")
        #expect(markdown.data == Data(note.text.utf8))
        let pdf = try await service.export(id: note.id, format: .pdf)
        #expect(pdf.data.starts(with: Data("%PDF".utf8)))
        await #expect(throws: (any Error).self) { _ = try await service.export(id: note.id, format: .textBundle) }
        let backup = try await service.backup()
        defer { MobileBackupExportFile.discard(backup) }
        #expect(backup.pathExtension == LibraryBackup.backupExtension)
        #expect(FileManager.default.fileExists(atPath: backup.path))
    }
}
