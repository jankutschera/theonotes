// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

/// B3: rich text with pictures is an RTFD package: `TXT.rtf` and the picture files next to it.
@Suite @MainActor struct RichTextPackageTests {
    /// A 1 × 1 PNG.
    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    private func rtf(_ package: FileWrapper) throws -> String {
        String(decoding: try #require(package.fileWrappers?["TXT.rtf"]?.regularFileContents), as: UTF8.self)
    }

    @Test func thePackageHoldsThePictureAndTheTextReferencesIt() throws {
        let html = #"<!doctype html><meta charset="utf-8"><p>Caf&eacute; <b>bold</b></p><p><img src="pic:a&amp;b" alt="x"></p><p>After</p>"#
        var asked: [String] = []
        let package = try #require(try RichTextPackage.wrapper(html: html) { source in
            asked.append(source)
            return RichTextPackage.Picture(filename: "red square.png", data: png)
        })
        #expect(asked == ["pic:a&b"])
        #expect(package.isDirectory)
        #expect(package.fileWrappers?["red square.png"]?.regularFileContents == png)
        let text = try rtf(package)
        #expect(text.contains(#"\NeXTGraphic red square.png"#))
        #expect(text.contains("bold") && text.contains("After"))
        #expect(!text.contains("pic:") && !text.contains("TNPICTURE"))
    }

    @Test func twoPicturesWithOneNameStayTwoFiles() throws {
        let other = png + Data([0])
        let package = try #require(try RichTextPackage.wrapper(html: #"<p><img src="1"><img src="2"></p>"#) {
            RichTextPackage.Picture(filename: "a.png", data: $0 == "1" ? png : other)
        })
        let files = try #require(package.fileWrappers).filter { $0.key != "TXT.rtf" }
        #expect(Set(files.values.compactMap(\.regularFileContents)) == [png, other])
    }

    @Test func withoutAnyPictureThereIsNoPackageAndAnUnknownSourceLeavesItsName() throws {
        #expect(try RichTextPackage.wrapper(html: "<p>text</p>") { _ in nil } == nil)
        #expect(try RichTextPackage.wrapper(html: #"<p><img src="gone" alt="lost.png"></p>"#) { _ in nil } == nil)
        let package = try #require(try RichTextPackage.wrapper(html: #"<p><img src="gone" alt="lost.png"> <img src="ok"></p>"#) {
            $0 == "ok" ? RichTextPackage.Picture(filename: "ok.png", data: png) : nil
        })
        #expect(try rtf(package).contains("[lost.png]"))
    }
}
