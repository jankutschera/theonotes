// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import Foundation
import TheoNotesCore
import Testing
@testable import TheoNotes

/// A8 on the shared writer (B4): the DOCX checks of 1.1 (links, tables, headings, runs, lists,
/// fonts, the system reader) against the real export page and `TheoNotesCore.DocxWriter`. The
/// writer's own goldens are in `DocxWriterTests` (Core).
@MainActor
@Suite(.serialized) final class DocxExportTests {
    let root: URL
    let environment: AppEnvironment

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TheoNotesDocx-\(UUID().uuidString)")
        environment = try AppEnvironment(paths: AppPaths(root: root))
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    static let note = """
        Fixture Note

        # Heading one

        ## Heading two

        Some **bold** and *italic* and ~~gone~~ text with a [link](https://example.com/page?a=1&b=2).

        Tricky & <b> "quoted" café 😀

        - fruit
            - apples
                - green
            - pears
        - veg

        1. one
        2. two

        | Name | Qty |
        |------|-----|
        | Tea  | 2   |
        | Milk | 5   |

        ```
        let x = 1
        ```

        ![](photo.png)
        """

    private func export(_ text: String = DocxExportTests.note) async throws -> URL {
        let png = try #require(NoteRendererTests.redPNG())
        let note = try environment.store.importNote(ImportedNoteDraft(
            text: text, createdAt: .now, modifiedAt: .now,
            attachments: [ImportedAttachment(filename: "photo.png", data: png)]))
        let out = root.appendingPathComponent("out-\(UUID().uuidString)", isDirectory: true)
        let plan = ExportPlan.selection(try environment.store.exportCandidates(ids: [note.id]))
        let report = await ExportJob(environment: environment, renderer: NoteRenderer(environment: environment))
            .run(plan, settings: ExportSettings(format: .docx, keepTags: true), destination: out, progress: { _, _ in }, isCancelled: { false })
        #expect(report.errors == [] && report.missingAttachments == [])
        return out.appendingPathComponent(plan.items[0].stem + ".docx")
    }

    private static func run(_ tool: String, _ arguments: [String]) throws -> (status: Int32, out: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, out)
    }

    static func parts(_ url: URL) throws -> [String] {
        String(decoding: try run("/usr/bin/unzip", ["-Z1", url.path]).out, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    private static func part(_ name: String, of url: URL) throws -> String {
        String(decoding: try run("/usr/bin/unzip", ["-p", url.path, name.replacingOccurrences(of: "[", with: "\\[")]).out, as: UTF8.self)
    }

    @Test func theFileIsAValidPackageWithTheNotesStructure() async throws {
        let url = try await export()
        let test = try Self.run("/usr/bin/unzip", ["-t", url.path])
        #expect(test.status == 0, "\(String(decoding: test.out, as: UTF8.self))")
        for name in try Self.parts(url) where name.hasSuffix(".xml") || name.hasSuffix(".rels") {
            #expect((try? XMLDocument(xmlString: try Self.part(name, of: url), options: [])) != nil, "\(name) is not well-formed")
        }
        let document = try Self.part("word/document.xml", of: url)
        let rels = try Self.part("word/_rels/document.xml.rels", of: url)
        let styles = try Self.part("word/styles.xml", of: url)
        #expect(try Self.part("word/settings.xml", of: url).contains("w:val=\"15\""))
        #expect(rels.contains("Target=\"https://example.com/page?a=1&amp;b=2\" TargetMode=\"External\""))
        #expect(rels.contains("Target=\"media/image1.png\"") && document.contains("<w:drawing>"))
        #expect(document.components(separatedBy: "<w:tbl>").count == 2)
        #expect(document.components(separatedBy: "<w:tr>").count == 4)
        #expect(document.components(separatedBy: "<w:tc>").count == 7)
        #expect(document.contains("<w:pStyle w:val=\"Heading1\"/>") && document.contains("<w:pStyle w:val=\"Heading2\"/>"))
        #expect(styles.contains("w:styleId=\"Heading1\"") && !styles.contains("Heading3"))
        #expect(document.contains("<w:b/></w:rPr><w:t xml:space=\"preserve\">bold</w:t>"))
        #expect(document.contains("<w:i/></w:rPr><w:t xml:space=\"preserve\">italic</w:t>"))
        #expect(document.contains("<w:strike/></w:rPr><w:t xml:space=\"preserve\">gone</w:t>"))
        #expect(document.contains("Tricky &amp; &lt;b&gt; &quot;quoted&quot; caf\u{e9} \u{1F600}"))
        for level in 0...2 { #expect(document.contains("<w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"1\"/>")) }
        #expect(document.contains("<w:numId w:val=\"2\"/>"), "the ordered list numbers itself")
        // Body text follows the document default; only code names a face.
        #expect(styles.contains("w:styleId=\"Code\"") && styles.contains("Courier New") && !document.contains("Times New Roman"))
        UISnapshot.copy(url, name: "note-word-sample.docx")
    }

    @Test func theSystemReaderOpensItAndReadsTheText() async throws {
        let url = try await export()
        let converted = try Self.run("/usr/bin/textutil", ["-convert", "txt", "-stdout", url.path])
        #expect(converted.status == 0)
        let text = String(decoding: converted.out, as: UTF8.self)
        for word in ["Fixture Note", "Heading two", "link", "apples", "green", "two", "Milk", "let x = 1"] {
            #expect(text.contains(word), "\(word)")
        }
    }

    @Test func withoutAttachmentsThePictureIsItsName() async throws {
        let png = try #require(NoteRendererTests.redPNG())
        let note = try environment.store.importNote(ImportedNoteDraft(
            text: "N\n\n![](photo.png)", createdAt: .now, modifiedAt: .now,
            attachments: [ImportedAttachment(filename: "photo.png", data: png)]))
        let out = root.appendingPathComponent("plain", isDirectory: true)
        let plan = ExportPlan.selection(try environment.store.exportCandidates(ids: [note.id]))
        let report = await ExportJob(environment: environment, renderer: NoteRenderer(environment: environment)).run(
            plan, settings: ExportSettings(format: .docx, keepTags: true, includeAttachments: false), destination: out,
            progress: { _, _ in }, isCancelled: { false })
        #expect(report.errors == [])
        let url = out.appendingPathComponent("N.docx")
        #expect(try !Self.parts(url).contains { $0.hasPrefix("word/media/") })
        #expect(try Self.part("word/document.xml", of: url).contains("[photo.png]"))
    }
}
