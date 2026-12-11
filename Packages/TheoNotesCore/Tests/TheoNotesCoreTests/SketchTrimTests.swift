// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import TheoNotesCore

final class SketchTrimTests: XCTestCase {
    func testKeepsInkRowsPlusMargin() {
        let ink = (0..<1024).map { [100, 150, 200].contains($0) }
        XCTAssertEqual(SketchTrim.rows(inkRows: ink, margin: 12), 88..<213)
        XCTAssertEqual(SketchTrim.rows(inkRows: (0..<1024).map { [3, 20].contains($0) }, margin: 12), 0..<33)
        XCTAssertNil(SketchTrim.rows(inkRows: Array(repeating: false, count: 50)))
        XCTAssertNil(SketchTrim.rows(inkRows: (0..<100).map { [2, 97].contains($0) }, margin: 12))
    }

    func testOnlyAppNamedSketchesAreTrimmed() {
        XCTAssertTrue(SketchTrim.isSketchName("Sketch 2.png"))
        XCTAssertFalse(SketchTrim.isSketchName("photo.png"))
        let data = Data([1, 2, 3])
        XCTAssertEqual(SketchTrim.trimmed(data, filename: "photo.png"), data)
        XCTAssertEqual(SketchTrim.trimmed(data, filename: "Sketch.png"), data) // not an image: unchanged
    }

    func testTrimsATallTransparentPNG() throws {
        let width = 40, height = 400
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 5, y: 300, width: 20, height: 10)) // rows 90..<100 from the top
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let trimmed = SketchTrim.trimmed(out as Data, filename: "Sketch.png")
        let image = try XCTUnwrap(CGImageSourceCreateWithData(trimmed as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        XCTAssertEqual(image.width, width)
        XCTAssertEqual(image.height, 10 + 24)
    }
}
