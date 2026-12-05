// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import TheoNotesCore
import Foundation
import Testing
import UIKit
@testable import BaerchenIOS

/// B4 (Word), B2 (JPG) and B1 (merge into one file) on iPhone and iPad.
@Suite(.serialized) @MainActor struct MobileWordImageExportTests {
    private func makeLibrary() throws -> MobileLibrary {
        try MobileLibrary(paths: AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("word-export-" + UUID().uuidString)))
    }

    private func png() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).pngData { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
    }

    private func note(_ library: MobileLibrary, _ text: String, picture: Bool = false) throws -> Note {
        let note = try library.store.create(text: text)
        guard picture else { return note }
        let name = try library.addAttachment(data: png(), filename: "photo.png", noteID: note.id)
        let current = try #require(try library.store.note(id: note.id))
        return try library.store.updateText(id: note.id, text: text + "\n\n![](\(name))\n", expectedRevision: current.revision)
    }

    /// The entries of a ZIP, unpacked into a temporary folder.
    private func unzip(_ data: Data) throws -> FileWrapper {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("unzip-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("a.zip")
        try data.write(to: archive)
        try PortableZIP.extract(archive, to: root.appendingPathComponent("out"))
        return try FileWrapper(url: root.appendingPathComponent("out"), options: .immediate)
    }

    private func names(in wrapper: FileWrapper) -> [String] {
        (wrapper.fileWrappers ?? [:]).flatMap { name, child in child.isDirectory ? names(in: child) : [name] }.sorted()
    }

    private func file(_ name: String, in wrapper: FileWrapper) -> Data? {
        if let found = wrapper.fileWrappers?[name]?.regularFileContents { return found }
        return wrapper.fileWrappers?.values.lazy.filter(\.isDirectory).compactMap { file(name, in: $0) }.first
    }

    /// A Word file is a stored ZIP, so its XML is readable in the bytes.
    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    @Test func aNoteBecomesAWordFileWithHeadingsListsAndItsPicture() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        let note = try note(library, "# Trip\n\n- pack\n- **go**\n\n[site](https://example.com)", picture: true)
        let access = try MobileExportAccess(library: library, ids: [note.id])
        var preferences = MobilePreferences()
        let wrapper = try await access.document(format: .docx, preferences: preferences, dark: true)
        let data = try #require(wrapper.regularFileContents)
        let xml = text(data)
        #expect(xml.contains("word/media/") && xml.contains("Heading1") && xml.contains("<w:numPr>"))
        #expect(xml.contains("https://example.com") && xml.contains(">go<"))
        #expect(MobileExportFormat.docx.fileExtension(for: wrapper) == "docx")
        preferences.exportIncludeAttachments = false
        let without = try await access.document(format: .docx, preferences: preferences, dark: false)
        #expect(!text(try #require(without.regularFileContents)).contains("word/media/"))
    }

    @Test func aShortNoteBecomesOnePictureInTheChosenTheme() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        let note = try note(library, "# Trip\n\nHello", picture: true)
        let access = try MobileExportAccess(library: library, ids: [note.id])
        let defaults = UserDefaults.standard, before = defaults.string(forKey: MobilePDFTheme.key)
        defer { defaults.set(before, forKey: MobilePDFTheme.key) }
        var brightness: [CGFloat] = []
        for appearance in [ThemeAppearance.light, .dark] {
            defaults.set(try #require(ThemeCatalog.themes(appearance).first).id, forKey: MobilePDFTheme.key)
            let wrapper = try await access.document(format: .jpeg, preferences: MobilePreferences(), dark: false)
            let data = try #require(wrapper.regularFileContents)
            #expect(data.starts(with: [0xFF, 0xD8]))
            #expect(MobileExportFormat.jpeg.fileExtension(for: wrapper) == "jpg")
            let image = try #require(UIImage(data: data)?.cgImage)
            #expect(image.width >= 1000 && image.height > 100)
            brightness.append(try cornerBrightness(image))
            try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("ios-note-\(appearance).jpg"))
        }
        #expect(brightness[0] > 0.6 && brightness[1] < 0.4)
    }

    private func cornerBrightness(_ image: CGImage) throws -> CGFloat {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(try #require(image.cropping(to: CGRect(x: 2, y: 2, width: 1, height: 1))), in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (CGFloat(pixel[0]) + CGFloat(pixel[1]) + CGFloat(pixel[2])) / (3 * 255)
    }

    @Test func aVeryTallNoteBecomesAZipOfNumberedPictures() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        let note = try note(library, "# Long\n\n" + (1...300).map { "Line \($0)" }.joined(separator: "\n\n"))
        let access = try MobileExportAccess(library: library, ids: [note.id])
        let wrapper = try await access.document(format: .jpeg, preferences: MobilePreferences(), dark: false)
        #expect(MobileExportFormat.jpeg.fileExtension(for: wrapper) == "zip")
        #expect(MobileExportFormat.jpeg.contentType(for: wrapper) == .zip)
        let pictures = try unzip(try #require(wrapper.regularFileContents))
        let found = names(in: pictures)
        #expect(found.count > 1 && found.first == "Long 1.jpg")
        let jpegs = found.compactMap { file($0, in: pictures) }.filter { $0.starts(with: [0xFF, 0xD8]) }
        #expect(jpegs.count == found.count)
    }

    @Test func numberedPicturesInABatchLeaveAnotherNotesFileAlone() throws {
        let folder = FileWrapper(directoryWithFileWrappers: [:])
        let placeholder = folder.addRegularFile(withContents: Data(), preferredFilename: "Trip.jpg")
        folder.addRegularFile(withContents: Data("other".utf8), preferredFilename: "Trip 1.jpg")
        let tall = try #require(folder.fileWrappers?[placeholder])
        MobileRenderedExport.addJPEG([Data("one".utf8), Data("two".utf8)], replacing: tall, named: "Trip.jpg", in: folder)
        #expect(Set((folder.fileWrappers ?? [:]).keys) == ["Trip 1.jpg", "Trip (2) 1.jpg", "Trip (2) 2.jpg"])
        #expect(folder.fileWrappers?["Trip 1.jpg"]?.regularFileContents == Data("other".utf8))
    }

    @Test func mergedNotesBecomeOneFileInTheOrderGiven() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        let first = try note(library, "# Alpha\n\nfirst words", picture: true)
        let second = try note(library, "# Beta\n\nsecond words")
        let access = try MobileExportAccess(library: library, merging: [second.id, first.id])
        for format in MobileExportFormat.allCases {
            var preferences = MobilePreferences()
            preferences.exportIncludeAttachments = false
            let file = try await access.mergedFile(format: format, preferences: preferences, dark: false)
            #expect(file.name.hasPrefix("Beta."))
        }
        let markdown = try await access.mergedFile(format: .markdown, preferences: MobilePreferences(), dark: false, name: "travel")
        #expect(markdown.name == "travel.zip" && markdown.type == .zip)
        let unpacked = try unzip(try #require(markdown.wrapper.regularFileContents))
        let found = names(in: unpacked)
        let markdownName = try #require(found.first { $0.hasSuffix(".md") })
        let markdownBytes = try #require(file(markdownName, in: unpacked))
        let source = text(markdownBytes)
        let beta = try #require(source.range(of: "second words")), alpha = try #require(source.range(of: "first words"))
        #expect(beta.lowerBound < alpha.lowerBound)
        #expect(found.contains { $0.hasSuffix(".png") })
        let word = try await access.mergedFile(format: .docx, preferences: MobilePreferences(), dark: false)
        let xml = text(try #require(word.wrapper.regularFileContents))
        #expect(xml.contains("first words") && xml.contains("second words") && xml.contains("word/media/"))
        // The user's library is untouched, and a source locked meanwhile stops the export.
        #expect(try library.store.note(id: first.id)?.text == first.text)
        try await library.unlockNotes(password: "disposable-test-password", createPassword: true)
        try library.lockNote(first.id)
        #expect(throws: Error.self) { try access.publish {} }
    }
}
