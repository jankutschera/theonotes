// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import TheoNotesCore

@Suite struct PDFOutlineTests {
    /// A one-page PDF with `lines` drawn from the top, with Core Text only (no window, both platforms).
    private func textPDF(_ lines: [String]) throws -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        for (n, line) in lines.enumerated() {
            let string = NSAttributedString(string: line, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            context.textPosition = CGPoint(x: 72, y: 700 - CGFloat(n) * 40)
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
        }
        context.endPDFPage()
        context.closePDF()
        return try #require(PDFDocument(data: data as Data))
    }

    @Test func headingsNestByLevelAndMissingOnesAreSkipped() throws {
        let document = try textPDF(["Intro", "Alpha", "Body", "Beta", "Alpha"])
        PDFOutline.add([
            RenderedHeading(level: 1, text: "Alpha", anchor: "h-1"),
            RenderedHeading(level: 2, text: "Beta", anchor: "h-2"),
            RenderedHeading(level: 2, text: "Nowhere in the text", anchor: "h-3"),
            RenderedHeading(level: 1, text: "Alpha", anchor: "h-4"),
        ], to: document)
        let root = try #require(document.outlineRoot)
        #expect(root.numberOfChildren == 2)
        let first = try #require(root.child(at: 0)), second = try #require(root.child(at: 1))
        #expect(first.label == "Alpha" && first.numberOfChildren == 1 && first.child(at: 0)?.label == "Beta")
        // The second "Alpha" points at the second match, lower on the page.
        #expect(try #require(first.destination).point.y > (try #require(second.destination)).point.y)
    }

    @Test func noHeadingsMeansNoOutline() throws {
        let document = try textPDF(["Only text"])
        PDFOutline.add([], to: document)
        #expect(document.outlineRoot == nil)
    }

    @Test func aRebuiltDocumentKeepsItsOutlineWhenWritten() throws {
        let document = PDFDocument.rebuilt(try textPDF(["Alpha"]))
        PDFOutline.add([RenderedHeading(level: 1, text: "Alpha", anchor: "h-1")], to: document)
        let data = try #require(document.dataRepresentation())
        let written = try #require(PDFDocument(data: data))
        #expect(written.outlineRoot?.child(at: 0)?.label == "Alpha")
    }
}
