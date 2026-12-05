// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import BaerchenIOS

@Suite(.serialized) @MainActor struct MobileAttachmentPictureTests {
    private var picture: UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 16, height: 12)).image { UIColor.red.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 16, height: 12)) }
    }
    private func file(_ name: String, _ data: Data) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    @Test(arguments: [("photo.png", UTType.png), ("photo.JPG", UTType.jpeg)])
    func copyImagePutsTheFilesOwnBytesOnThePasteboard(name: String, type: UTType) throws {
        let data = try #require(type == .png ? picture.pngData() : picture.jpegData(compressionQuality: 0.9))
        let url = try file(name, data)
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name); try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try MobileAttachmentPicture.copy(url, to: pasteboard)
        #expect(pasteboard.data(forPasteboardType: type.identifier) == data)
        #expect(pasteboard.hasImages)
    }

    @Test func copyRefusesAFileThatIsNoPicture() throws {
        let url = try file("notes.pdf", Data([1]))
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name); try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(throws: MobileAttachmentError.unavailable) { try MobileAttachmentPicture.copy(url, to: pasteboard) }
    }

    @Test func markupIsOfferedForStillBitmapsOnly() {
        for name in ["a.png", "a.jpg", "a.heic", "a.tiff"] { #expect(MobileAttachmentPicture.canMarkUp(name), "\(name)") }
        for name in ["a.gif", "a.svg", "a.pdf", "a.txt", "a"] { #expect(!MobileAttachmentPicture.canMarkUp(name), "\(name)") }
        #expect(MobileAttachmentPicture.isPicture("a.gif") && !MobileAttachmentPicture.isPicture("a.pdf"))
    }

    @Test func aMarkedUpPictureIsSavedAsPNGOrJPEG() throws {
        let png = try #require(picture.pngData()), jpeg = try #require(picture.jpegData(compressionQuality: 0.9))
        #expect(try MobileAttachmentPicture.savable(png) == png)
        #expect(try MobileAttachmentPicture.savable(jpeg) == jpeg)
        let gif = try #require(Data(base64Encoded: "R0lGODlhAQABAIAAAP///wAAACH5BAEAAAAALAAAAAABAAEAAAICRAEAOw=="))
        #expect(try MobileAttachmentPicture.savable(gif).starts(with: [137, 80, 78, 71]))
        #expect(throws: MobileAttachmentError.unavailable) { try MobileAttachmentPicture.savable(Data([1, 2, 3])) }
    }
}
