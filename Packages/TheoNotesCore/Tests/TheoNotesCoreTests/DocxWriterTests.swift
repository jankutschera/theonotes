// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ZIPFoundation
@testable import TheoNotesCore

/// B4: the one Word writer. `Fixtures/export/doc-model.json` is what the export page makes of a note
/// (`web/editor/e2e/doc-model.spec.ts`); `doc-model.document.xml` is the golden body written from it.
@Suite struct DocxWriterTests {
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("../../../../Fixtures/export").standardizedFileURL

    static func model() throws -> DocModel {
        try JSONDecoder().decode(DocModel.self, from: Data(contentsOf: fixtures.appendingPathComponent("doc-model.json")))
    }

    static func picture(_ type: UTType, width: Int = 2, height: Int = 1, orientation: Int = 1) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0.4, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil))
        let image = try #require(context.makeImage())
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return out as Data
    }

    static func parts(_ data: Data) throws -> [String: Data] {
        let archive = try Archive(data: data, accessMode: .read)
        var out: [String: Data] = [:]
        for entry in archive {
            var bytes = Data()
            _ = try archive.extract(entry) { bytes += $0 }
            out[entry.path] = bytes
        }
        return out
    }

    static func text(_ parts: [String: Data], _ name: String) -> String { String(decoding: parts[name] ?? Data(), as: UTF8.self) }

    static func fixtureDocx() throws -> Data {
        let png = try picture(.png, width: 200, height: 100)
        return DocxWriter.data(try model()) { $0.hasPrefix("data:image/png") ? png : nil }
    }

    @Test func theFixtureDocumentIsTheGoldenOne() throws {
        let document = Self.text(try Self.parts(Self.fixtureDocx()), "word/document.xml")
            .replacingOccurrences(of: "</w:p>", with: "</w:p>\n").replacingOccurrences(of: "</w:tr>", with: "</w:tr>\n")
        let golden = Self.fixtures.appendingPathComponent("doc-model.document.xml")
        if ProcessInfo.processInfo.environment["UPDATE_FIXTURES"] != nil {
            try Data(document.utf8).write(to: golden)
        }
        #expect(document == String(decoding: try Data(contentsOf: golden), as: UTF8.self))
    }

    @Test func everyPartIsWellFormedAndDeclared() throws {
        let parts = try Self.parts(Self.fixtureDocx())
        #expect(Set(parts.keys) == ["[Content_Types].xml", "_rels/.rels", "word/document.xml", "word/_rels/document.xml.rels",
                                    "word/styles.xml", "word/settings.xml", "word/numbering.xml", "word/media/image1.png"])
        #if os(macOS)
        for (name, data) in parts where name.hasSuffix(".xml") || name.hasSuffix(".rels") {
            #expect((try? XMLDocument(data: data)) != nil, "\(name) is not well-formed")
        }
        #endif
        #expect(Self.text(parts, "[Content_Types].xml").contains("<Default Extension=\"png\" ContentType=\"image/png\"/>"))
        #expect(Self.text(parts, "[Content_Types].xml").contains("/word/numbering.xml"))
        let rels = Self.text(parts, "word/_rels/document.xml.rels")
        #expect(rels.contains("Target=\"media/image1.png\""))
        #expect(rels.contains("Target=\"https://example.com/?a=1&amp;b=2\" TargetMode=\"External\""))
    }

    @Test func listsUseWordNumberingAndAnOrderedListKeepsItsStart() throws {
        let parts = try Self.parts(Self.fixtureDocx())
        let numbering = Self.text(parts, "word/numbering.xml"), document = Self.text(parts, "word/document.xml")
        // Bullets share numbering 1; "3." starts its own at three.
        #expect(document.contains("<w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"1\"/></w:numPr>"))
        #expect(document.contains("<w:numPr><w:ilvl w:val=\"1\"/><w:numId w:val=\"1\"/></w:numPr>"))
        #expect(numbering.contains("<w:num w:numId=\"2\"><w:abstractNumId w:val=\"1\"/><w:lvlOverride w:ilvl=\"0\"><w:startOverride w:val=\"3\"/>"))
        // A to-do keeps its box as text: no bullet next to it.
        #expect(document.contains("<w:pPr><w:ind w:left=\"360\"/></w:pPr><w:r><w:t xml:space=\"preserve\">☑ done</w:t>"))
        // Markers are Word's, never text.
        #expect(!document.contains(">3.</w:t>") && !document.contains("\u{2022}"))
    }

    @Test func aPictureKeepsItsWidthAndShape() throws {
        let document = Self.text(try Self.parts(Self.fixtureDocx()), "word/document.xml")
        // 120 pt wide in the note, 2:1 pixels.
        #expect(document.contains("<wp:extent cx=\"1143000\" cy=\"571500\"/>"))
        #expect(document.contains("descr=\"p.png\""))
    }

    @Test func picturesAreCappedConvertedTurnedOrNamed() throws {
        let wide = try Self.picture(.png, width: 4000, height: 1000)
        let tiff = try Self.picture(.tiff)
        let sideways = try Self.picture(.jpeg, width: 40, height: 20, orientation: 6)
        let sources = ["wide": wide, "tiff": tiff, "side": sideways, "junk": Data("nope".utf8)]
        let model = DocModel(blocks: [.init(kind: .paragraph, runs: ["wide", "tiff", "side", "junk", "gone", "wide"].map {
            .init(image: $0, alt: $0 + ".x")
        })])
        let parts = try Self.parts(DocxWriter.data(model) { sources[$0] })
        #expect(parts.keys.filter { $0.hasPrefix("word/media/") }.sorted() == ["word/media/image1.png", "word/media/image2.png", "word/media/image3.jpg"])
        let document = Self.text(parts, "word/document.xml")
        #expect(document.contains("cx=\"5394960\" cy=\"1348740\""), "a wide picture is capped at the page")
        #expect(document.contains("cx=\"190500\" cy=\"381000\""), "a sideways photo is turned")
        #expect(document.contains(">[junk.x]</w:t>") && document.contains(">[gone.x]</w:t>"))
        #expect(document.components(separatedBy: "<w:drawing>").count == 5, "the repeated picture is placed twice")
    }

    @Test func spansAndControlCharactersStayValid() throws {
        let cell = { (text: String, columns: Int?, rows: Int?) in DocModel.Cell(runs: [.init(text: text)], colSpan: columns, rowSpan: rows) }
        let model = DocModel(blocks: [
            .init(kind: .table, rows: [[cell("wide", 2, nil)], [cell("tall", nil, 2), cell("x", nil, nil)], [cell("y", nil, nil)]]),
            .init(kind: .table, rows: [[cell("next", nil, nil)]]),
            .init(kind: .paragraph, runs: [.init(text: "a\u{1}b <&>\"")]),
        ])
        let document = Self.text(try Self.parts(DocxWriter.data(model)), "word/document.xml")
        #if os(macOS)
        #expect((try? XMLDocument(xmlString: document)) != nil)
        #endif
        #expect(document.contains("<w:gridSpan w:val=\"2\"/>") && document.contains("<w:vMerge w:val=\"restart\"/>") && document.contains("<w:vMerge/>"))
        #expect(document.contains("</w:tbl><w:p/><w:tbl>"), "two tables stay two")
        #expect(document.contains(">ab &lt;&amp;&gt;&quot;</w:t>"))
    }

    @Test func aParagraphAfterATableHasSpaceAboveIt() throws {
        let model = DocModel(blocks: [
            .init(kind: .table, rows: [[.init(runs: [.init(text: "cell")])]]),
            .init(kind: .paragraph, runs: [.init(text: "after")]),
            .init(kind: .paragraph, runs: [.init(text: "later")]),
        ])
        let document = Self.text(try Self.parts(DocxWriter.data(model)), "word/document.xml")
        #expect(document.contains("</w:tbl><w:p><w:pPr><w:spacing w:before=\"120\"/></w:pPr>"))
        #expect(document.components(separatedBy: "w:before=\"120\"").count == 2, "only the paragraph that follows the table")
    }

    /// Numbers a note or a page chose (a picture width in a comment, a table span) never trap.
    @Test func absurdSizesAreClamped() throws {
        let png = try Self.picture(.png)
        let runs = [1e16, 1e300, -5, .infinity, .nan].map { width in
            var run = DocModel.Run(image: "p", alt: "p")
            run.width = width
            return run
        }
        let huge = DocModel.Cell(runs: [.init(text: "x")], colSpan: .max, rowSpan: .max)
        let model = DocModel(blocks: [.init(kind: .paragraph, runs: runs), .init(kind: .table, rows: [[huge], [huge]])])
        let document = Self.text(try Self.parts(DocxWriter.data(model) { _ in png }), "word/document.xml")
        #expect(document.components(separatedBy: "<w:drawing>").count == 6)
        #expect(document.contains("cx=\"5394960\"") && !document.contains("cx=\"-"))
        #expect(document.contains("<w:gridSpan w:val=\"63\"/>"))
    }

    #if os(macOS)
    /// Headless parse check: the system's own Word reader opens what we write.
    @Test func textutilOpensTheFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("docx-\(UUID().uuidString).docx")
        try Self.fixtureDocx().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        process.arguments = ["-convert", "txt", "-stdout", url.path]
        process.standardOutput = pipe
        try process.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        for word in ["Heading one", "marked", "second line", "fruit", "apples", "☑ done", "four", "quoted", "Tea", "let x  = 1", "foot"] {
            #expect(text.contains(word), "\(word)")
        }
    }
    #endif
}
