// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import Testing
@testable import TheoNotesCore

/// Obsidian, Drafts and Day One imports over the synthetic samples in `Fixtures/import`.
@Suite struct OtherAppImporterTests {
    let tmp: TempPaths
    let scratch: Scratch
    let db: AppDatabase
    let store: NoteStore
    let importer: FileImporter

    init() throws {
        tmp = try TempPaths()
        scratch = try Scratch()
        db = try AppDatabase.inMemory()
        store = NoteStore(db: db, notifier: nil, paths: tmp.paths)
        importer = FileImporter(
            store: store, paths: tmp.paths, now: { Date(timeIntervalSince1970: 1_792_670_400) },
            temporaryDirectory: scratch.temp)
    }

    private func fixture(_ path: String) -> URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("Fixtures/import").appendingPathComponent(path)
    }

    private func notes() throws -> [Note] {
        try db.pool.read { try Note.fetchAll($0, sql: "SELECT * FROM note ORDER BY createdAt, id") }
    }

    private func note(titled title: String) throws -> Note {
        try #require(try notes().first { NoteParser.metadata(for: $0.text).title == title })
    }

    private func attachments(_ note: Note) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(
            atPath: tmp.paths.attachments.appendingPathComponent(note.id).path)) ?? []).sorted()
    }

    private func zipped(_ folder: URL) throws -> URL {
        let archive = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = folder
        process.arguments = ["-q", "-r", "-X", archive.path, "."]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return archive
    }

    // MARK: - Obsidian

    @Test func notesSharingAFileNameGetDistinctTitlesAndTheirLinksFollow() throws {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("vault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: vault) }
        for (path, text) in [("Work/Index.md", "work body"), ("Personal/Index.md", "personal body"),
                             ("Home.md", "[[Work/Index]] and [[Personal/Index|mine]]")] {
            let url = vault.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let report = try importer.importObsidianVaults([vault])
        #expect(report.created == 3)
        let texts = try notes().map(\.text)
        let home = try #require(texts.first { $0.hasPrefix("# Home") })
        // Personal sorts before Work and keeps the plain name.
        #expect(home.contains("[[Index (Work)]] and [[Index|mine]]"))
        #expect(texts.contains { $0.hasPrefix("# Index (Work)\n") && $0.contains("work body") })
        #expect(texts.contains { $0.hasPrefix("# Index\n") && $0.contains("personal body") })
        #expect(report.warnings.contains { $0.contains("Index (Work)") })
    }

    @Test func relativeLinksResolveFromTheNotesOwnFolder() throws {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("vault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: vault) }
        for (path, text) in [("Personal/Index.md", "p"), ("Work/Index.md", "w"),
                             ("Work/Today.md", "[md](Index.md)"), ("Work/Plans/Soon.md", "[[../Index|up]] [md](../Index.md)")] {
            let url = vault.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        #expect(try importer.importObsidianVaults([vault]).errors == [])
        let texts = try notes().map(\.text)
        #expect(try #require(texts.first { $0.hasPrefix("# Today") }).contains("[[Index (Work)|md]]"))
        #expect(try #require(texts.first { $0.hasPrefix("# Soon") }).contains("[[Index (Work)|up]] [[Index (Work)|md]]"))
    }

    @Test(arguments: [false, true]) func anObsidianVaultKeepsTitlesFoldersAndLinks(asZip: Bool) throws {
        let vault = fixture("obsidian-vault")
        let report = try importer.importObsidianVaults([asZip ? try zipped(vault) : vault])
        #expect(report.errors == [])
        #expect(report.created == 2)
        #expect(try notes().count == 2, "hidden folders are not read")

        let home = try note(titled: "Home")
        #expect(home.text.contains("- [[Seed list]]\n"))
        #expect(home.text.contains("- [[Seed list/Spring|spring seeds]]\n"))
        #expect(home.text.contains("- [[Seed list]]\n- [[Seed list]]\n- [[Seed list|markdown link]]\n"))
        #expect(home.text.contains("- [[Not written yet/Later]]\n"))
        #expect(home.text.contains("`[[Projects/Garden/Seed list]]` stays code"))
        #expect(home.text.contains("![plot.png](plot.png)"))
        #expect(home.text.hasSuffix("#start #weekly review#"))
        #expect(attachments(home) == ["plot.png"])

        let seeds = try note(titled: "Seed list")
        #expect(seeds.text.contains("[[Home\\|start page]]") || seeds.text.contains("[[Home|start page]]"))
        #expect(seeds.text.contains("Back to [[/Spring]] or [[Home]]."))
        #expect(seeds.text.hasPrefix("# Seed list\n\n|"), "no second title")
        #expect(NoteParser.metadata(for: seeds.text).tags.contains("Projects/Garden"))
    }

    // MARK: - Drafts

    @Test func aDraftsExportKeepsTextDatesTagsAndState() throws {
        let report = try importer.importDrafts([fixture("drafts/Sample.draftsExport")])
        #expect(report.errors == [])
        #expect(report.created == 2)
        #expect(report.skipped == 1, "the empty draft")
        let all = try notes()
        let old = all[0], bakery = all[1]
        #expect(old.location == .archive)
        #expect(bakery.text == "Call the bakery\n\nAsk about rye bread.\n\n#errands #to buy#")
        #expect(bakery.isPinnedGlobal)
        #expect(bakery.createdAt == ISO8601DateFormatter().date(from: "2026-03-01T08:15:00Z"))
        #expect(bakery.modifiedAt == ISO8601DateFormatter().date(from: "2026-03-02T09:00:00Z"))
    }

    @Test func aFileThatIsNoDraftsExportIsReported() throws {
        let bad = try scratch.write("bad.json", Data("{\"entries\": []}".utf8))
        let report = try importer.importDrafts([bad])
        #expect(report.created == 0)
        #expect(report.errors == ["bad.json: not a Drafts export"])
    }

    // MARK: - Day One

    @Test func dayOneEscapesGoOnlyFromProse() {
        #expect(DayOneEntry.unescaping(#"Use `a\.b` here\."#) == #"Use `a\.b` here."#)
        #expect(DayOneEntry.unescaping("~~~\nkeep\\.this\n~~~\ndone\\.") == "~~~\nkeep\\.this\n~~~\ndone.")
        #expect(DayOneEntry.unescaping(#"1\. not a list \(really\)"#) == #"1\. not a list (really)"#)
        #expect(DayOneEntry.unescaping(#"a literal \\. stays"#) == #"a literal \\. stays"#)
    }

    @Test(arguments: [false, true]) func aDayOneExportBringsTextTagsAndMedia(asZip: Bool) throws {
        let folder = fixture("day-one")
        let report = try importer.importDayOne([asZip ? try zipped(folder) : folder])
        #expect(report.errors == [])
        #expect(report.created == 2)
        #expect(report.attachmentsCopied == 2)
        #expect(report.warnings == ["Walks.json #2: a file of this entry is not in the export"])

        let walk = try note(titled: "Evening walk")
        #expect(walk.isPinnedGlobal)
        #expect(walk.text.contains("We saw a heron. It was great!\n1\\. not a list\n```\nkeep\\.this\n```"))
        #expect(!walk.text.contains("dayone-moment"))
        #expect(walk.text.hasSuffix("#day-one/Walks #walks"))
        #expect(attachments(walk).count == 1)

        let map = try #require(try notes().first { $0.text.hasPrefix("Map attached later") })
        #expect(map.text.contains(".pdf) <!-- {\"preview\":\"true\",\"embed\":\"true\"} -->"))
        #expect(attachments(map).count == 1)
    }

    @Test func aFolderWithoutAJournalIsReported() throws {
        let report = try importer.importDayOne([fixture("obsidian-vault")])
        #expect(report.errors == ["obsidian-vault: no Day One journal found"])
    }
}
