// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

/// Regression tests from the data-safety review of folder sync (PR #46). Temporary libraries and folders only.
@Suite struct FolderSyncSafetyTests {
    typealias Fixture = FolderSyncTests.Fixture

    /// Notes in the folder's top level, a subfolder and a sub-subfolder, synced once.
    private func spread() throws -> (Fixture, [String: String]) {
        let f = try Fixture()
        try f.write("Top.md", "# Top\nx")
        try f.write("sub/Deep.md", "# Deep\nx")
        try f.write("sub/inner/Deeper.md", "# Deeper\nx")
        try f.write("other/Side.md", "# Side\nx")
        #expect(try f.run().notesCreated == 4)
        let ids = Dictionary(uniqueKeysWithValues: try f.notes().map { ($0.title, $0.id) })
        return (f, ids)
    }

    private func setMode(_ mode: Int, _ path: String, in f: Fixture) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: f.vault.appendingPathComponent(path).path)
    }

    // MARK: M1, any path the run cannot read

    /// Whatever cannot be listed or read (a file, a folder at any depth, the folder itself, with or without
    /// search permission) never counts as deleted, even when the person confirms a large change.
    @Test(arguments: [
        ("Top.md", 0o000), ("sub/Deep.md", 0o000), ("sub", 0o000), ("sub", 0o100), ("sub/inner", 0o000),
        ("sub/inner", 0o300), ("", 0o000), ("", 0o300), ("", 0o100),
    ])
    func anUnreadablePathIsNeverADelete(path: String, mode: Int) throws {
        let (f, ids) = try spread()
        let before = try f.notes().map(\.text).sorted()
        try setMode(mode, path, in: f)
        for allowing in [false, true, true] {
            do {
                let report = try f.run(allowingLargeChanges: allowing)
                #expect(report.notesTrashed == 0 && report.filesTrashed == 0 && report.notesCreated == 0)
                #expect(report.needsConfirmation == nil, "\(path) \(String(mode, radix: 8)): \(report.needsConfirmation ?? "")")
            } catch let error as FolderSyncError {
                #expect(path.isEmpty, "only the folder itself stops the run, not \(path)")
                #expect(error == .folderUnreadable(f.vault.standardizedFileURL.path))
            }
        }
        #expect(try f.notes().map(\.text).sorted() == before)
        #expect(try f.notes(.trash).isEmpty)
        try setMode(0o755, path, in: f)
        let back = try f.run()
        #expect(back.changes == 0, "\(back)")
        #expect(Set(try f.notes().map(\.id)) == Set(ids.values))
    }

    @Test func anUnreadableFolderIsReportedNotTrashed() throws {
        let (f, _) = try spread()
        try setMode(0o000, "sub", in: f)
        let report = try f.run()
        #expect(report.warnings.contains { $0.hasPrefix("sub:") })
        try setMode(0o755, "sub", in: f)
    }

    // MARK: M2, any truncated, emptied or half-written file

    /// A known file that reads as empty (no bytes, only blank lines, only its id block) never empties its
    /// note, and the note syncs again once the file has text.
    @Test(arguments: ["", "\n\n  \n", "---\ntheo-id: ID\n---\n", "---\ntheo-id: ID\n---\n\n   \n", "---\r\ntheo-id: ID\r\n---\r\n"])
    func anEmptiedFileNeverEmptiesItsNote(damaged: String) throws {
        let f = try Fixture()
        let note = try f.store.create(text: "# Plan\nthe text that must survive")
        try f.run()
        try f.write("Plan.md", damaged.replacingOccurrences(of: "ID", with: note.id))
        let report = try f.run(allowingLargeChanges: true)
        #expect(report.notesUpdated == 0 && report.notesTrashed == 0 && report.conflicts == 0)
        #expect(report.warnings.contains { $0.contains("Plan.md") && $0.contains("empty") })
        #expect(try f.store.note(id: note.id)?.text == "# Plan\nthe text that must survive")
        try f.write("Plan.md", "---\ntheo-id: \(note.id)\n---\n# Plan\nrepaired")
        try f.run()
        #expect(try f.store.note(id: note.id)?.text == "# Plan\nrepaired")
    }

    /// A blank file never empties its note, but the note's newer text fills it again.
    @Test func aChangedNoteRefillsABlankFile() throws {
        let f = try Fixture()
        let note = try f.store.create(text: "# Plan\nold")
        try f.run()
        try f.write("Plan.md", "")
        _ = try f.store.updateText(id: note.id, text: "# Plan\nnewer", expectedRevision: try #require(try f.store.note(id: note.id)).revision)
        let report = try f.run()
        #expect(report.filesUpdated == 1 && report.notesUpdated == 0 && report.warnings.isEmpty)
        #expect(f.file("Plan.md")?.hasSuffix("# Plan\nnewer") == true)
    }

    /// A link put where a synced file was is not followed, and not taken as a delete either.
    @Test func aLinkAtAKnownPathKeepsTheNote() throws {
        let f = try Fixture()
        let note = try f.store.create(text: "# Plan\nx")
        try f.run()
        let plan = f.vault.appendingPathComponent("Plan.md")
        try FileManager.default.removeItem(at: plan)
        try FileManager.default.createSymbolicLink(atPath: plan.path, withDestinationPath: "/etc/hosts")
        let report = try f.run(allowingLargeChanges: true)
        #expect(report.notesTrashed == 0)
        #expect(try f.store.note(id: note.id)?.location == .notes)
    }

    /// A file modified moments ago may be half written: whatever it holds (a cut-off line, a lone id block,
    /// a new file) it waits, and is synced once it has been still for the settle time.
    @Test(arguments: ["---\ntheo-id: ID\n---\n# Pla", "# Plan\nthe text that must sur", "---\ntheo-id: ID\n"])
    func aFileBeingWrittenWaits(partial: String) throws {
        let f = try Fixture(settle: 30)
        let note = try f.store.create(text: "# Plan\nthe text that must survive")
        try f.run()
        try f.write("Plan.md", partial.replacingOccurrences(of: "ID", with: note.id))
        try f.write("New.md", "# New\nhalf")
        let report = try f.run()
        #expect(report.deferred == 2 && report.changes == 0)
        #expect(try f.store.note(id: note.id)?.text == "# Plan\nthe text that must survive")
        #expect(f.file("New.md") == "# New\nhalf")
        for name in ["Plan.md", "New.md"] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: f.vault.appendingPathComponent(name).path)
        }
        let later = try f.run()
        #expect(later.deferred == 0 && later.notesCreated == 1)
    }

    /// R1: a file dated in the future (a skewed clock on a share or another device) or far in the past
    /// syncs on the first run, changed or new, and never counts as being written.
    @Test(arguments: [31_536_000, 3600, 5, 0.5, -1_576_800_000] as [TimeInterval])
    func aSkewedFileDateNeverHoldsAFileBack(offset: TimeInterval) throws {
        let f = try Fixture(settle: 30)
        let note = try f.store.create(text: "# Plan\nold")
        try f.run()
        try f.write("Plan.md", "---\ntheo-id: \(note.id)\n---\n# Plan\nnew")
        try f.write("New.md", "# New\nx")
        for name in ["Plan.md", "New.md"] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: offset)], ofItemAtPath: f.vault.appendingPathComponent(name).path)
        }
        let report = try f.run()
        #expect(report.deferred == 0 && report.notesUpdated == 1 && report.notesCreated == 1)
        #expect(try f.store.note(id: note.id)?.text == "# Plan\nnew")
        #expect(try f.run().changes == 0)
    }

    // MARK: Should-fix

    /// S1: renaming a file onto the name a deleted file left keeps the renamed note (the id decides).
    @Test func aRenameOntoAFreedNameKeepsTheNote() throws {
        let f = try Fixture()
        let foo = try f.store.create(text: "# Foo\nx")
        let bar = try f.store.create(text: "# Bar\ny")
        try f.run()
        try FileManager.default.removeItem(at: f.vault.appendingPathComponent("Foo.md"))
        try FileManager.default.moveItem(at: f.vault.appendingPathComponent("Bar.md"), to: f.vault.appendingPathComponent("Foo.md"))
        let report = try f.run()
        #expect(report.notesTrashed == 1 && report.notesCreated == 0)
        #expect(try f.store.note(id: bar.id)?.location == .notes)
        #expect(try f.store.note(id: foo.id)?.location == .trash)
        #expect(try f.notes().map(\.id) == [bar.id])
        #expect(try f.run().changes == 0)
    }

    /// S2: each folder keeps its own state, so switching away and back neither resurrects nor duplicates.
    @Test func switchingFoldersAndBackKeepsEachFoldersState() throws {
        let f = try Fixture()
        let gone = try f.store.create(text: "# Gone\nx")
        let keep = try f.store.create(text: "# Keep\nold")
        try f.run()
        let other = f.vault.appendingPathComponent("../folder-sync-other-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        try FolderSync(store: f.store, folder: other, settle: 0).run()
        try f.store.trash([gone.id])
        _ = try f.store.updateText(id: keep.id, text: "# Keep\nnew", expectedRevision: try #require(try f.store.note(id: keep.id)).revision)
        try FolderSync(store: f.store, folder: other, settle: 0).run()
        let back = try f.run()
        #expect(back.conflicts == 0 && back.notesCreated == 0 && back.filesTrashed == 1 && back.filesUpdated == 1)
        #expect(try f.notes().map(\.id) == [keep.id])
        #expect(f.file("Keep.md")?.hasSuffix("# Keep\nnew") == true && f.exists(".trash/Gone.md"))
    }

    /// S4: broad folders are refused, and nested repositories and node_modules are not read or stamped.
    @Test func broadFoldersAreRefusedAndRepositoriesSkipped() throws {
        let f = try Fixture()
        let home = URL(fileURLWithPath: NSHomeDirectory())
        for broad in [home, home.appendingPathComponent("Documents"), home.appendingPathComponent("Desktop"),
                      home.appendingPathComponent("Downloads"), home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs"),
                      URL(fileURLWithPath: "/Users"), URL(fileURLWithPath: "/Volumes/Disk")] {
            #expect(throws: FolderSyncError.folderNotAllowed(broad.standardizedFileURL.path)) {
                try FolderSync(store: f.store, folder: broad).run(dryRun: true)
            }
        }
        let readme = "# Package\nreadme"
        try f.write("project/.git/HEAD", "ref")
        try f.write("project/README.md", readme)
        try f.write("node_modules/pkg/README.md", readme)
        try f.write("Notes/Real.md", "# Real\nx")
        let report = try f.run()
        #expect(report.notesCreated == 1)
        #expect(f.file("project/README.md") == readme && f.file("node_modules/pkg/README.md") == readme)
    }

    /// S5: the watcher starts runs only for changes that can matter.
    @Test func theWatcherIgnoresSettingsAndAttachments() {
        #expect(FolderSync.watches("Plan.md", isFile: true) && FolderSync.watches("Work/Plan.MD", isFile: true))
        #expect(FolderSync.watches("Work", isFile: false) && FolderSync.watches("", isFile: false) && FolderSync.watches("2026.12", isFile: false))
        #expect(FolderSync.watches("2026.12/Plan.md", isFile: false))  // removed: no longer there
        #expect(!FolderSync.watches(".obsidian/workspace.json", isFile: true) && !FolderSync.watches(".trash/Plan.md", isFile: true))
        #expect(!FolderSync.watches("Attachments/abc/photo.png", isFile: true) && !FolderSync.watches("board.canvas", isFile: true))
        #expect(!FolderSync.watches("Work/.DS_Store", isFile: true))
    }

    /// S8: a second library (another Mac, or another library on this one) cannot sync the same folder
    /// until the first lets it go.
    @Test func oneLibraryPerFolder() throws {
        let first = try Fixture()
        _ = try first.store.create(text: "# Plan\nx")
        try first.run()
        let second = try Fixture(vault: first.vault)
        _ = try second.store.create(text: "# Plan\nother library")
        #expect(throws: FolderSyncError.otherOwner(first.vault.standardizedFileURL.path)) { try second.run() }
        #expect(throws: FolderSyncError.otherOwner(first.vault.standardizedFileURL.path)) { try second.sync.run(dryRun: true) }
        #expect(first.markdownFiles() == ["Plan.md"])
        first.sync.releaseFolder()
        #expect(try second.run().notesCreated == 1)
    }
}
