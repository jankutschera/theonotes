// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

/// F7: the embed cap and type list, and the export and import edge cases the 1.1 backlog listed.
@Suite struct ExportLeftoverTests {
    let lib: ExportRoundTripTests.Library
    let out: URL
    let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])

    init() throws {
        lib = try ExportRoundTripTests.Library()
        out = lib.tmp.paths.root.appendingPathComponent("leftover-out")
    }

    private func note(_ text: String, _ files: [(String, Data)]) throws -> Note {
        try lib.store.importNote(ImportedNoteDraft(
            text: text, createdAt: Date(), modifiedAt: Date(),
            attachments: files.map { ImportedAttachment(filename: $0.0, data: $0.1) }))
    }

    private func export(_ notes: [Note], _ format: FileExportFormat = .markdown, _ options: ExportOptions) throws -> [ExportedFiles] {
        let exporter = NoteExporter(store: lib.store, paths: lib.tmp.paths)
        return try ExportPlan.selection(try lib.store.exportCandidates(ids: notes.map(\.id))).items
            .map { try exporter.write($0, format: format, under: out, options: options) }
    }

    private func text(_ files: ExportedFiles) throws -> String { try String(contentsOf: files.primary, encoding: .utf8) }

    private func names(_ url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }

    @Test func anImageOverTheCapStaysInTheFolder() throws {
        let big = Data(count: ImageEmbedding.limit + 1), edge = Data(count: ImageEmbedding.limit)
        let one = try note("Big\n\n![](big.png)\n\n![](edge.png)\n", [("big.png", big), ("edge.png", edge)])
        let files = try #require(try export([one], options: ExportOptions(embedImages: true)).first)
        let written = try text(files)
        #expect(written.contains("![](Big/big.png)"))
        #expect(written.contains("![](data:image/png;base64,"))
        #expect(names(out.appendingPathComponent("Big")) == ["big.png"])
    }

    private func export(_ notes: [Note], options: ExportOptions) throws -> [ExportedFiles] { try export(notes, .markdown, options) }

    @Test(arguments: [("a.png", "image/png"), ("A.JPG", "image/jpeg"), ("a.jpeg", "image/jpeg"), ("a.gif", "image/gif"),
                      ("a.webp", "image/webp"), ("a.svg", "image/svg+xml")])
    func theseTypesAreEmbedded(_ name: String, _ mime: String) throws {
        let one = try note("T\n\n![](\(name))\n", [(name, png)])
        let files = try #require(try export([one], options: ExportOptions(embedImages: true)).first)
        #expect(try text(files).contains("![](data:\(mime);base64,\(png.base64EncodedString()))"))
        #expect(files.attachmentsFolder == nil)
    }

    @Test(arguments: ["a.heic", "a.tiff", "a.bmp"])
    func otherImageTypesStayInTheFolder(_ name: String) throws {
        let one = try note("T\n\n![](\(name))\n", [(name, png)])
        let files = try #require(try export([one], options: ExportOptions(embedImages: true)).first)
        #expect(try text(files).contains("![](T/\(name))"))
        #expect(names(out.appendingPathComponent("T")) == [name])
    }

    @Test func twoLinksANameWithSpacesAndKeepTagsOff() throws {
        let one = try note("T #tag\n\n![](my%20%28red%29.png)\n\n![](my%20%28red%29.png)\n", [("my (red).png", png)])
        let files = try #require(try export([one], options: ExportOptions(keepTags: false, embedImages: true)).first)
        let written = try text(files)
        #expect(written.components(separatedBy: "data:image/png;base64,").count == 3)
        #expect(!written.contains("#tag"))
        // Everything is in the file: no folder next to it. (The title still names the tag.)
        #expect(names(out) == ["T #tag.md"])
    }

    @Test func aMissingImageIsReportedAndKeepsItsFolderLink() throws {
        let one = try note("T\n\n![](gone.png)\n", [("gone.png", png)])
        try FileManager.default.removeItem(at: lib.tmp.paths.attachments.appendingPathComponent("\(one.id)/gone.png"))
        let files = try #require(try export([one], options: ExportOptions(embedImages: true)).first)
        #expect(files.missingAttachments == ["\(one.id)/gone.png"])
        #expect(try text(files).contains("![](T/gone.png)"))
    }

    @Test func aTextBundleNeverEmbeds() throws {
        let one = try note("T\n\n![](a.png)\n", [("a.png", png)])
        let files = try #require(try export([one], .textBundle, ExportOptions(embedImages: true)).first)
        #expect(try String(contentsOf: files.primary.appendingPathComponent("text.md"), encoding: .utf8) == "T\n\n![](assets/a.png)\n")
        #expect(names(files.primary.appendingPathComponent("assets")) == ["a.png"])
    }

    @Test func theDefaultExportIsByteForByteTheNoteWithFolderLinks() throws {
        let one = try note("T\r\n\r\n![](a.png)  \n", [("a.png", png)])
        let files = try #require(try export([one], options: ExportOptions()).first)
        #expect(try Data(contentsOf: files.primary) == Data(one.text.replacingOccurrences(of: "](a.png)", with: "](T/a.png)").utf8))
    }

    @Test func twoNotesWithTheSameAttachmentNameKeepTheirOwnFiles() throws {
        let one = try note("One\n\n![](a.png)\n", [("a.png", png)])
        let two = try note("Two\n\n![](a.png)\n", [("a.png", png + png)])
        _ = try export([one, two], options: ExportOptions())
        #expect(try Data(contentsOf: out.appendingPathComponent("One/a.png")) == png)
        #expect(try Data(contentsOf: out.appendingPathComponent("Two/a.png")) == png + png)
    }

    @Test func withAttachmentsOffAFolderNamedLikeTheNoteDoesNotBlock() throws {
        try FileManager.default.createDirectory(at: out.appendingPathComponent("T"), withIntermediateDirectories: true)
        let one = try note("T\n\n![](a.png)\n", [("a.png", png)])
        _ = try export([one], options: ExportOptions(includeAttachments: false))
        #expect(names(out) == ["T", "T.md"])
        #expect(names(out.appendingPathComponent("T")) == [])
    }

    @Test func anInlinedHTMLImageOverTheCapIsLinkedFromTheFolder() throws {
        let one = try note("T\n\n![](big.png)\n\n![](a.png)\n", [("big.png", Data(count: ImageEmbedding.limit + 1)), ("a.png", png)])
        let request = try RenderRequestBuilder(store: lib.store, paths: lib.tmp.paths).request(
            for: one, mode: .document, theme: [:], appearance: .light, typography: EditorTypography(),
            attachments: .inlineImages(folder: "T"), wikiLinks: .none, keepTags: true)
        #expect(request.attachmentSources["big.png"] == "T/big.png")
        #expect(request.attachmentSources["a.png"] == "data:image/png;base64,\(png.base64EncodedString())")
    }

    // MARK: - Import edge lines

    @Test(arguments: ["", "\n\n", "---\nk: v\n---\n", "---\nk: v\n---\n\n  \n"])
    func nothingToTitleStaysByteForByte(_ text: String) {
        #expect(FileImporter.makingFirstLineTheTitle(text) == text)
    }

    @Test func aByteOrderMarkDoesNotHideTheFirstLine() {
        let result = FileImporter.makingFirstLineTheTitle("\u{FEFF}Plan\nbody\n")
        #expect(result.unicodeScalars.filter { $0 == "#" }.count == 1 && result.contains("Plan\nbody\n"))
    }

    @Test(arguments: [
        ("#1a done", "\\#1a done"), ("see #2026-11.", "see \\#2026-11."), ("kept \\#3rd", "kept \\#3rd"),
        ("https://example.com/#3rd", "https://example.com/#3rd"), ("| #3rd | x |\n|---|---|\n", "| \\#3rd | x |\n|---|---|\n"),
        ("---\nk: v\n---\n#3rd\n", "---\nk: v\n---\n\\#3rd\n"), ("#4th\n\ntext #5th\n", "\\#4th\n\ntext \\#5th\n"),
    ])
    func numberedTagEdges(_ input: String, _ expected: String) {
        #expect(FileImporter.escapingNumberedTags(in: input) == expected)
    }
}
