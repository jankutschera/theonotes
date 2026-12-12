// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

/// Folder sync on temporary libraries and temporary folders only.
@Suite struct FolderSyncTests {
    final class Fixture {
        let library: TempPaths
        let store: NoteStore
        let vault: URL
        let sync: FolderSync

        /// `settle` 0: files the test just wrote count as finished (the settle tests pass their own).
        init(vault shared: URL? = nil, settle: TimeInterval = 0) throws {
            library = try TempPaths()
            store = NoteStore(db: try AppDatabase(path: library.paths.database), notifier: nil, paths: library.paths)
            vault = shared ?? FileManager.default.temporaryDirectory.appendingPathComponent("folder-sync-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
            sync = FolderSync(store: store, folder: vault, settle: settle)
        }

        deinit {
            // Undo any permission a test took away, so the folder can be removed.
            if let walker = FileManager.default.enumerator(atPath: vault.path) {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: vault.path)
                for case let path as String in walker {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: vault.appendingPathComponent(path).path)
                }
            }
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: vault.path)
            try? FileManager.default.removeItem(at: vault)
        }

        @discardableResult
        func run(allowingLargeChanges: Bool = false) throws -> FolderSyncReport {
            try sync.run(allowingLargeChanges: allowingLargeChanges)
        }

        func file(_ path: String) -> String? { try? String(contentsOf: vault.appendingPathComponent(path), encoding: .utf8) }
        func write(_ path: String, _ text: String) throws {
            let url = vault.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: vault.appendingPathComponent(path).path) }
        func markdownFiles() -> [String] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: vault.path)) ?? []
            return names.filter { $0.hasSuffix(".md") }.sorted()
        }
        func notes(_ location: NoteLocation = .notes) throws -> [Note] { try store.allNotes(location: location) }
    }

    @Test func exportsNotesAndASecondRunChangesNothing() throws {
        let f = try Fixture()
        let plan = try f.store.create(text: "# Plan\nfirst [[Ideas/Later]] #work")
        _ = try f.store.create(text: "# Ideas\n## Later\nsoon")
        let first = try f.run()
        #expect(first.filesCreated == 2 && first.changes == 2)
        #expect(f.file("Plan.md") == "---\ntheo-id: \(plan.id)\n---\n# Plan\nfirst [[Ideas#Later]] #work")
        let second = try f.run()
        #expect(second.changes == 0 && second.warnings.isEmpty)
    }

    @Test func anEditInTheFolderReachesTheNote() throws {
        let f = try Fixture()
        let note = try f.store.create(text: "# Plan\nold")
        try f.run()
        try f.write("Plan.md", "---\ntheo-id: \(note.id)\n---\n# Plan\nnew from Obsidian [[Plan#Top]]")
        let report = try f.run()
        #expect(report.notesUpdated == 1 && report.changes == 1)
        #expect(try f.store.note(id: note.id)?.text == "# Plan\nnew from Obsidian [[Plan/Top]]")
        #expect(try f.run().changes == 0)
    }

    @Test func anEditInTheAppReachesTheFileAndATitleChangeRenamesIt() throws {
        let f = try Fixture()
        let note = try f.store.create(text: "# Plan\nold")
        try f.run()
        _ = try f.store.updateText(id: note.id, text: "# Roadmap\nnew", expectedRevision: note.revision)
        let report = try f.run()
        #expect(report.filesUpdated == 1)
        #expect(!f.exists("Plan.md"))
        #expect(f.file("Roadmap.md") == "---\ntheo-id: \(note.id)\n---\n# Roadmap\nnew")
        #expect(try f.run().changes == 0)
    }

    /// The file is never rewritten (it may be open in an editor): the note takes its text and the app's
    /// text becomes a new note with a file of its own.
    @Test func bothSidesChangedKeepsBothTextsAndLeavesTheFileAlone() throws {
        let f = try Fixture()
        let note = try f.store.create(text: "# Plan\nbase")
        try f.run()
        _ = try f.store.updateText(id: note.id, text: "# Plan\napp version", expectedRevision: note.revision)
        let edited = "---\ntheo-id: \(note.id)\n---\n# Plan\nfolder version"
        try f.write("Plan.md", edited)
        let report = try f.run()
        #expect(report.conflicts == 1)
        #expect(f.file("Plan.md") == edited)
        #expect(try f.store.note(id: note.id)?.text == "# Plan\nfolder version")
        let copy = try #require(try f.notes().first { $0.id != note.id })
        #expect(copy.text == "# Plan\napp version")
        #expect(f.markdownFiles() == ["Plan 2.md", "Plan.md"])
        #expect(f.file("Plan 2.md") == "---\ntheo-id: \(copy.id)\n---\n# Plan\napp version")
        #expect(try f.run().changes == 0)
    }

    @Test func lineEndingsAloneAreNotAConflict() throws {
        let f = try Fixture()
        let note = try f.store.create(text: "# Plan\none\ntwo")
        try f.run()
        try FileManager.default.removeItem(at: FolderSyncFiles.state(f.library.paths, folder: f.vault.standardizedFileURL.path))
        try f.write("Plan.md", "---\r\ntheo-id: \(note.id)\r\n---\r\n# Plan\r\none\r\ntwo")
        let report = try f.run()
        #expect(report.conflicts == 0 && report.notesCreated == 0)
        #expect(try f.notes().count == 1)
    }

    @Test func aRenamedOrMovedFileStaysTheSameNote() throws {
        let f = try Fixture()
        let note = try f.store.create(text: "# Plan\nbody")
        try f.run()
        try FileManager.default.createDirectory(at: f.vault.appendingPathComponent("Work"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: f.vault.appendingPathComponent("Plan.md"), to: f.vault.appendingPathComponent("Work/Better name.md"))
        let report = try f.run()
        #expect(report.changes == 0)
        #expect(try f.notes().count == 1 && f.notes(.trash).isEmpty)
        _ = try f.store.updateText(id: note.id, text: "# Plan\nbody 2", expectedRevision: note.revision)
        try f.run()
        #expect(f.file("Work/Better name.md")?.hasSuffix("body 2") == true)
        #expect(!f.exists("Plan.md"))
    }

    @Test func deletesGoToTheOtherSidesTrash() throws {
        let f = try Fixture()
        let kept = try f.store.create(text: "# Kept\nx")
        let gone = try f.store.create(text: "# Gone\nx")
        let archived = try f.store.create(text: "# Archived\nx")
        try f.run()
        try FileManager.default.removeItem(at: f.vault.appendingPathComponent("Gone.md"))
        try f.store.archive([archived.id])
        let report = try f.run()
        #expect(report.notesTrashed == 1 && report.filesTrashed == 1)
        #expect(try f.store.note(id: gone.id)?.location == .trash)
        #expect(f.exists(".trash/Archived.md") && !f.exists("Archived.md"))
        #expect(try f.store.note(id: kept.id)?.location == .notes)
        #expect(try f.run().changes == 0)
    }

    @Test func anEditWinsOverADeleteOnTheOtherSide() throws {
        let f = try Fixture()
        let note = try f.store.create(text: "# Plan\nbase")
        try f.run()
        try FileManager.default.removeItem(at: f.vault.appendingPathComponent("Plan.md"))
        _ = try f.store.updateText(id: note.id, text: "# Plan\nedited", expectedRevision: note.revision)
        try f.run()
        #expect(f.file("Plan.md")?.hasSuffix("edited") == true)
        #expect(try f.store.note(id: note.id)?.location == .notes)

        try f.store.trash([note.id])
        try f.write("Plan.md", "---\ntheo-id: \(note.id)\n---\n# Plan\nedited in Obsidian")
        try f.run()
        #expect(try f.notes().map(\.text) == ["# Plan\nedited in Obsidian"])
        #expect(try f.store.note(id: note.id)?.location == .trash)
        #expect(try f.run().changes == 0)
    }

    @Test func aNewFileBecomesANoteAndGetsItsId() throws {
        let f = try Fixture()
        try f.write("Inbox/From Obsidian.md", "---\naliases: [x]\n---\nWritten in Obsidian #idea")
        try f.write("Untitled.md", "")
        let report = try f.run()
        #expect(report.notesCreated == 1)
        let note = try #require(try f.notes().first)
        #expect(note.text == "---\naliases: [x]\n---\nWritten in Obsidian #idea")
        #expect(f.file("Inbox/From Obsidian.md") == "---\ntheo-id: \(note.id)\naliases: [x]\n---\nWritten in Obsidian #idea")
        #expect(f.file("Untitled.md") == "")
        #expect(try f.run().changes == 0)
    }

    @Test func aCopiedFileBecomesASecondNote() throws {
        let f = try Fixture()
        _ = try f.store.create(text: "# Plan\nbody")
        try f.run()
        try FileManager.default.copyItem(at: f.vault.appendingPathComponent("Plan.md"), to: f.vault.appendingPathComponent("Plan copy.md"))
        let report = try f.run()
        #expect(report.notesCreated == 1)
        #expect(try f.notes().count == 2)
        let ids = Set(f.markdownFiles().compactMap { FolderSyncFormat.split(f.file($0) ?? "").id })
        #expect(ids.count == 2)
        #expect(try f.run().changes == 0)
    }

    @Test func lockedNotesStayOutOfTheFolder() throws {
        let f = try Fixture()
        let secret = try f.store.create(text: "# Secret\nplain")
        _ = try f.store.create(text: "# Open\nx")
        try f.run()
        #expect(f.exists("Secret.md"))
        let access = try NotePrivacy(store: f.store).setPassword("folder-sync-test-password")
        try access.lock(noteId: secret.id)
        let locked = try f.run()
        #expect(!f.exists("Secret.md") && f.exists(".trash/Secret.md"))
        #expect(locked.warnings.contains { $0.contains("Secret.md") && $0.contains("locked") && $0.contains(".trash") })
        try f.write("Copy.md", "---\ntheo-id: \(secret.id)\n---\n# Secret\nplain")
        let report = try f.run()
        #expect(report.notesCreated == 0 && report.warnings.contains { $0.contains("locked") })
        #expect(try f.notes().count == 2)
    }

    @Test func attachmentsAreCopiedAndLinksRoundTrip() throws {
        let f = try Fixture()
        let note = try f.store.create(text: "# Pic\n")
        let name = try AttachmentStore(paths: f.store.paths, database: f.store.db).add(data: Data([1, 2, 3]), filename: "photo.png", to: note.id)
        let text = "# Pic\n![](\(name))"
        _ = try f.store.updateText(id: note.id, text: text, expectedRevision: try #require(try f.store.note(id: note.id)).revision)
        try f.run()
        #expect(f.file("Pic.md")?.contains("![](Attachments/\(note.id)/\(name))") == true)
        #expect(try Data(contentsOf: f.vault.appendingPathComponent("Attachments/\(note.id)/\(name)")) == Data([1, 2, 3]))
        try f.write("Pic.md", "---\ntheo-id: \(note.id)\n---\n# Pic\n![](Attachments/\(note.id)/\(name))\nmore")
        try f.run()
        #expect(try f.store.note(id: note.id)?.text == text + "\nmore")
        try f.store.trash([note.id])
        try f.run()
        #expect(f.exists(".trash/Attachments \(note.id)/\(name)"))
    }

    @Test func aRunThatWouldTrashManyNotesAsksFirst() throws {
        let f = try Fixture()
        for n in 1...30 { _ = try f.store.create(text: "# Note \(n)\nx") }
        try f.run()
        for name in f.markdownFiles() { try FileManager.default.removeItem(at: f.vault.appendingPathComponent(name)) }
        let stopped = try f.run()
        #expect(stopped.needsConfirmation?.contains("30") == true && stopped.notesTrashed == 0)
        #expect(try f.notes().count == 30)
        let confirmed = try f.run(allowingLargeChanges: true)
        #expect(confirmed.notesTrashed == 30 && confirmed.needsConfirmation == nil)
        #expect(try f.notes().isEmpty && f.notes(.trash).count == 30)
    }

    /// A confirmation approves what the person saw: a change that grew since is held again, and while it
    /// waits everything else keeps syncing.
    @Test func aConfirmationCoversOnlyWhatWasShown() throws {
        let f = try Fixture()
        for n in 1...30 { _ = try f.store.create(text: "# Note \(n)\nx") }
        let kept = try f.store.create(text: "# Kept\nx")
        try f.run()
        let deleted = f.markdownFiles().filter { $0 != "Kept.md" }
        for name in deleted.prefix(27) { try FileManager.default.removeItem(at: f.vault.appendingPathComponent(name)) }
        try f.write("Kept.md", "---\ntheo-id: \(kept.id)\n---\n# Kept\nedited while a change waits")
        let first = try f.run()
        #expect(first.needsConfirmation?.contains("27") == true && first.notesUpdated == 1)
        #expect(try f.store.note(id: kept.id)?.text == "# Kept\nedited while a change waits")
        for name in deleted.suffix(3) { try FileManager.default.removeItem(at: f.vault.appendingPathComponent(name)) }
        let grown = try f.run(allowingLargeChanges: true)
        #expect(grown.needsConfirmation?.contains("30") == true && grown.notesTrashed == 0)
        #expect(try f.notes().count == 31)
        #expect(try f.run(allowingLargeChanges: true).notesTrashed == 30)
        #expect(try f.notes().map(\.id) == [kept.id])
    }

    @Test func anEmptiedFolderAsksEvenForAFewNotes() throws {
        let f = try Fixture()
        _ = try f.store.create(text: "# One\nx")
        try f.run()
        try FileManager.default.removeItem(at: f.vault.appendingPathComponent("One.md"))
        #expect(try f.run().needsConfirmation != nil)
        #expect(try f.notes().count == 1)
    }

    @Test func aFileNotDownloadedFromICloudIsNotADelete() throws {
        let f = try Fixture()
        _ = try f.store.create(text: "# Plan\nx")
        _ = try f.store.create(text: "# Other\nx")
        try f.run()
        try FileManager.default.moveItem(at: f.vault.appendingPathComponent("Plan.md"), to: f.vault.appendingPathComponent(".Plan.md.icloud"))
        let report = try f.run()
        #expect(report.changes == 0 && report.needsConfirmation == nil)
        #expect(try f.notes().count == 2)
    }

    @Test func aDryRunChangesNothing() throws {
        let f = try Fixture()
        _ = try f.store.create(text: "# Plan\nx")
        try f.write("New.md", "hello")
        let report = try f.sync.run(dryRun: true)
        #expect(report.dryRun && report.filesCreated == 1 && report.notesCreated == 1)
        #expect(f.markdownFiles() == ["New.md"] && f.file("New.md") == "hello")
        #expect(try f.notes().count == 1)
    }

    @Test func refusesAFolderInsideTheLibraryAndAMissingOne() throws {
        let f = try Fixture()
        #expect(throws: FolderSyncError.folderNotAllowed(f.library.paths.root.appendingPathComponent("Attachments").standardizedFileURL.path)) {
            try FolderSync(store: f.store, folder: f.library.paths.root.appendingPathComponent("Attachments")).run()
        }
        let missing = f.vault.appendingPathComponent("missing")
        #expect(throws: FolderSyncError.folderMissing(missing.standardizedFileURL.path)) {
            try FolderSync(store: f.store, folder: missing).run()
        }
    }

    @Test func oneRunAtATime() throws {
        let f = try Fixture()
        let lock = try #require(try FolderSyncFiles.lock(f.library.paths))
        defer { FolderSyncFiles.release(lock) }
        #expect(throws: FolderSyncError.busy) { try f.run() }
    }

    @Test func aLostStateAdoptsTheFilesWithoutDuplicates() throws {
        let f = try Fixture()
        let note = try f.store.create(text: "# Plan\nx")
        try f.run()
        try FileManager.default.removeItem(at: FolderSyncFiles.state(f.library.paths, folder: f.vault.standardizedFileURL.path))
        let report = try f.run()
        #expect(report.changes == 0)
        #expect(try f.notes().map(\.id) == [note.id] && f.markdownFiles() == ["Plan.md"])
    }

    @Test func aThousandNoteLibrary() throws {
        let f = try Fixture()
        for n in 1...1000 { _ = try f.store.create(text: "# Note \(n)\nbody \(n) [[Note \(n + 1)]] #tag\(n % 10)") }
        let clock = ContinuousClock()
        let started = clock.now
        let first = try f.run()
        let exported = clock.now - started
        #expect(first.filesCreated == 1000 && first.warnings.isEmpty)
        #expect(f.markdownFiles().count == 1000)
        let again = clock.now
        #expect(try f.run().changes == 0)
        let idle = clock.now - again
        #expect(exported < .seconds(60) && idle < .seconds(30), "export \(exported), idle run \(idle)")
    }
}
