// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import TheoNotesCore

/// B2: how a note's page is cut into pictures.
@Suite struct NoteImageTests {
    @Test func aShortNoteIsOnePartAndATallOneIsCutAfterABlock() {
        let short = NoteImage.Layout(width: 800, height: 900, breaks: [100, 500])
        #expect(short.tiles(limit: 1000) == [CGRect(x: 0, y: 0, width: 800, height: 900)])
        let tall = NoteImage.Layout(width: 800, height: 2500, breaks: [200, 600, 900, 950, 1400, 1930, 2400])
        #expect(tall.tiles(limit: 1000).map(\.minY) == [0, 950, 1930])
        #expect(tall.tiles(limit: 1000).map(\.height) == [950, 980, 570])
    }

    @Test func aBlockTallerThanAPartIsCutAtTheLimit() {
        let layout = NoteImage.Layout(width: 400, height: 2300, breaks: [100, 2200])
        // No block ends in the lower half of the first two parts.
        #expect(layout.tiles(limit: 1000).map(\.height) == [1000, 1000, 300])
        #expect(layout.tiles(limit: 1000).map(\.height).reduce(0, +) == 2300)
    }

    @Test func severalPartsAreNumbered() {
        #expect(NoteImage.fileNames(stem: "Trip", count: 1) == ["Trip.jpg"])
        #expect(NoteImage.fileNames(stem: "Trip", count: 3) == ["Trip 1.jpg", "Trip 2.jpg", "Trip 3.jpg"])
    }

    @Test func numberedPartsNeverTakeAnotherNotesName() {
        let taken: Set = [AttachmentFiles.fileSystemKey("trip 1.jpg"), AttachmentFiles.fileSystemKey("Trip (2) 2.jpg")]
        #expect(NoteImage.fileNames(stem: "Trip", count: 2, taken: taken) == ["Trip (3) 1.jpg", "Trip (3) 2.jpg"])
        #expect(NoteImage.fileNames(stem: "Walk", count: 2, taken: taken) == ["Walk 1.jpg", "Walk 2.jpg"])
    }

    @Test func aMeasuredPageIsReadAndAnEmptyAnswerRefused() throws {
        let layout = try NoteImage.Layout(measured: ["width": 816.0, "height": 1200.0, "breaks": [10.0, 20.0]])
        #expect(layout == NoteImage.Layout(width: 816, height: 1200, breaks: [10, 20]))
        #expect(throws: CocoaError.self) { try NoteImage.Layout(measured: nil) }
    }

    @Test func aPDFPartBecomesAJPGAtTwiceTheSize() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 100, height: 50)
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 50, height: 50))
        context.endPDFPage()
        context.closePDF()
        let jpeg = try NoteImage.jpeg(fromPDF: data as Data)
        #expect(Array(jpeg.prefix(2)) == [0xFF, 0xD8])
        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 200 && image.height == 100)
    }
}
