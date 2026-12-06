// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import TheoNotesCore
import Foundation
import Testing
@testable import TheoNotes

/// C1: e-books made by the real export page. With a snapshot directory the three fixture books are
/// kept in `<dir>/epub/`, where CI runs epubcheck over them.
@MainActor
@Suite(.serialized) final class EpubExportTests {
    let root: URL
    let environment: AppEnvironment
    let out: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TheoNotesEpub-\(UUID().uuidString)")
        environment = try AppEnvironment(paths: AppPaths(root: root))
        out = root.appendingPathComponent("out", isDirectory: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private static let png: Data = NoteRendererTests.redPNG() ?? Data([0x89, 0x50, 0x4E, 0x47])

    private func add(_ text: String, files: [(String, Data)] = []) throws -> Note {
        try environment.store.importNote(ImportedNoteDraft(
            text: text, createdAt: Date(timeIntervalSince1970: 1_760_000_000), modifiedAt: Date(timeIntervalSince1970: 1_760_000_500),
            attachments: files.map { ImportedAttachment(filename: $0.0, data: $0.1) }))
    }

    private func run(_ plan: ExportPlan.Result, progress: (Int, Int) -> Void = { _, _ in }) async -> ExportJobReport {
        await ExportJob(environment: environment, renderer: NoteRenderer(environment: environment))
            .run(plan, settings: ExportSettings(format: .epub, keepTags: true), destination: out,
                 progress: progress, isCancelled: { false })
    }

    private func book(_ name: String) throws -> (names: [String], text: (String) throws -> String) {
        let file = out.appendingPathComponent(name)
        if let kept = ProcessInfo.processInfo.environment["THEONOTES_SNAPSHOT_DIR"] {
            let folder = URL(fileURLWithPath: kept).appendingPathComponent("epub", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(name))
        }
        let unpacked = root.appendingPathComponent("unpacked-" + UUID().uuidString, isDirectory: true)
        try PortableZIP.extract(file, to: unpacked)
        let names = try FileManager.default.subpathsOfDirectory(atPath: unpacked.path)
        return (names, { try String(contentsOf: unpacked.appendingPathComponent($0), encoding: .utf8) })
    }

    private func selection(_ notes: [Note]) throws -> ExportPlan.Result {
        ExportPlan.selection(try environment.store.exportCandidates(ids: notes.map(\.id)))
    }

    @Test func aPlainNoteIsAOneChapterBook() async throws {
        let note = try add("# Plain fixture\n\n## Part\n\nWords with **weight**, a [link](https://example.com/?a=1&b=2) and a #tag.\n\n> quoted\n\n- [x] done\n\n3. three\n\nA footnote.[^1]\n\n```swift\nlet x = 1 < 2\n```\n\n[^1]: foot\n")
        let report = await run(try selection([note]))
        #expect(report.errors == [])
        #expect(report.exported == 1 && report.merged == 0)
        let made = try book("Plain fixture.epub")
        #expect(made.names.contains("OEBPS/chapter-1.xhtml"))
        #expect(try made.text("OEBPS/nav.xhtml").contains("chapter-1.xhtml#h-2\">Part</a>"))
        #expect(try made.text("OEBPS/content.opf").contains("<dc:title>Plain fixture</dc:title>"))
    }

    @Test func severalNotesAreOneBookWithPicturesTablesAndLinksBetweenThem() async throws {
        let first = try add("# Pictures fixture\n\nSee [[Tables fixture]] and [[Elsewhere]].\n\n![](photo.png)<!-- {\"width\":120} -->\n\n[a.pdf](a.pdf)\n",
                            files: [("photo.png", Self.png), ("a.pdf", Data("%PDF-1.4".utf8))])
        let second = try add("# Tables fixture\n\n| Name | Qty |\n|:-----|----:|\n| Tea  | 2<br>3 |\n")
        _ = try add("# Elsewhere\n")
        var seen: [Int] = []
        let report = await run(try selection([first, second]), progress: { done, _ in seen.append(done) })
        #expect(report.errors == [])
        #expect(report.exported == 1 && report.merged == 2)
        #expect(report.missingAttachments == [])
        #expect(seen.first == 0 && seen.last == 2)
        let made = try book("Theo Notes export.epub")
        #expect(made.names.filter { $0.hasPrefix("OEBPS/images/") } == ["OEBPS/images/image-1.png"])
        let one = try made.text("OEBPS/chapter-1.xhtml")
        #expect(one.contains("href=\"chapter-2.xhtml\""))
        #expect(!one.contains("chapter-3"))
        #expect(one.contains("a.pdf") && !one.contains("href=\"a.pdf"))
        #expect(try made.text("OEBPS/chapter-2.xhtml").contains("<table>"))
    }

    @Test func aTagIsABookWithMathAndDiagramsAsDrawings() async throws {
        _ = try add("# Maths fixture\n\n#fixtures\n\nInline $E = mc^2$ and again $E = mc^2$.\n\n$$\n\\int_0^1 x\\,dx\n$$\n\n```mermaid\nflowchart LR\n  A[Start] --> B{Choice}\n```\n")
        let plan = ExportPlan.tagTree(root: "fixtures", notes: try environment.store.exportCandidates(tagTree: "fixtures"))
        let report = await run(plan)
        #expect(report.errors == [])
        #expect(report.exported == 1)
        let made = try book("fixtures.epub")
        #expect(try made.text("OEBPS/chapter-1.xhtml").contains("<svg"))
        #expect(made.names.contains("OEBPS/images/image-1.svg"))
        #expect(try made.text("OEBPS/content.opf").contains("properties=\"svg\""))
    }

    @Test func aNoteLockedWhileTheBookIsBuiltStopsTheFile() async throws {
        let first = try add("# One\n")
        let second = try add("# Two\n")
        var job = ExportJob(environment: environment, renderer: NoteRenderer(environment: environment))
        job.beforeStageWrite = { [environment] _ in
            try? environment.database.pool.write {
                try $0.execute(sql: "UPDATE note SET isLocked = 1, text = '', encryptedPayload = x'0102' WHERE id = ?", arguments: [second.id])
            }
        }
        let report = await job.run(try selection([first, second]), settings: ExportSettings(format: .epub, keepTags: true),
                                   destination: out, progress: { _, _ in }, isCancelled: { false })
        #expect(report.exported == 0)
        #expect(report.skippedLocked == 1)
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test func aLockAndUnlockWhileTheBookIsZippedWritesNothing() async throws {
        let env = try AppSocketServerTests.Env()
        let note = try env.store.create(text: "# One\n")
        env.authenticator.script(.success)
        _ = await env.environment.appLock.setEnabled(true)
        var rendered = false
        var engaged = false
        let report = await ExportJob(environment: env.environment, renderer: NoteRenderer(environment: env.environment)).run(
            ExportPlan.selection(try env.store.exportCandidates(ids: [note.id])), settings: ExportSettings(format: .epub, keepTags: true),
            destination: out, progress: { done, total in rendered = done == total },
            isCancelled: {
                // Queued at the last check before zipping, so it runs while that work is away.
                if rendered, !engaged {
                    engaged = true
                    Task { @MainActor in
                        env.environment.appLock.lock()
                        env.authenticator.script(.success)
                        _ = await env.environment.appLock.unlock()
                    }
                }
                return false
            })
        #expect(engaged)
        #expect(report.exported == 0)
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }
}
