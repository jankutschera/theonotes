// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import TheoNotesCore
import Foundation
import PDFKit
import Testing
import UIKit
@testable import BaerchenIOS

/// B3 (rich text keeps pictures) and B12 (PDF outline and theme) on iPhone and iPad.
@Suite(.serialized) @MainActor struct MobileRichExportTests {
    private func makeLibrary() throws -> MobileLibrary {
        try MobileLibrary(paths: AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("rich-export-" + UUID().uuidString)))
    }

    private func redPNG() throws -> Data {
        try #require(UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }.pngData())
    }

    private func noteWithPicture(_ library: MobileLibrary) throws -> (Note, String, Data) {
        let note = try library.store.create(text: "# Trip\n\nHello")
        let png = try redPNG()
        let name = try library.addAttachment(data: png, filename: "photo.png", noteID: note.id)
        let current = try #require(try library.store.note(id: note.id))
        let saved = try library.store.updateText(id: note.id, text: "# Trip\n\nHello\n\n![](\(name))\n", expectedRevision: current.revision)
        return (saved, name, png)
    }

    @Test func richTextWithAPictureIsAPackageThatHoldsIt() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        let (note, name, png) = try noteWithPicture(library)
        let access = try MobileExportAccess(library: library, ids: [note.id])
        var preferences = MobilePreferences()
        let package = try await access.document(format: .rtf, preferences: preferences, dark: false, packages: true)
        #expect(package.isDirectory)
        #expect(package.fileWrappers?[name]?.regularFileContents == png)
        let rtf = String(decoding: try #require(package.fileWrappers?["TXT.rtf"]?.regularFileContents), as: UTF8.self)
        #expect(rtf.contains("\\NeXTGraphic \(name)") && rtf.contains("Hello"))
        #expect(MobileExportFormat.rtf.fileExtension(for: package) == "rtfd")
        #expect(MobileExportFormat.rtf.contentType(for: package) == .rtfd)
        // Copy As and every caller that does not ask for packages keeps one file.
        let single = try await access.document(format: .rtf, preferences: preferences, dark: false)
        #expect(single.isRegularFile)
        #expect(MobileExportFormat.rtf.fileExtension(for: single) == "rtf" && MobileExportFormat.rtf.contentType(for: single) == .rtf)
        preferences.exportIncludeAttachments = false
        let without = try await access.document(format: .rtf, preferences: preferences, dark: false, packages: true)
        #expect(without.isRegularFile)
        // The package survives the document the file exporter writes.
        let document = try MobileExportDocument(wrapper: package)
        #expect(document.fileSnapshot.fileWrappers?[name]?.regularFileContents == png)
    }

    @Test func aNoteWithoutAPictureStaysOneRTFFile() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        let note = try library.store.create(text: "# Plain\n\n$a+b$")
        let access = try MobileExportAccess(library: library, ids: [note.id])
        let wrapper = try await access.document(format: .rtf, preferences: MobilePreferences(), dark: false, packages: true)
        #expect(wrapper.isRegularFile)
        #expect(try await MobileRenderedExport.rtfd("<p>no picture</p>", images: [:]) == nil)
    }

    @Test func aBatchPageBecomesAPackageUnderTheOriginalNames() async throws {
        let png = try redPNG()
        let source = "data:image/png;base64," + png.base64EncodedString()
        let package = try #require(try await MobileRenderedExport.rtfd(
            "<p>x</p><img src=\"\(source)\" alt=\"\">", images: ["Trip.assets/photo.png": source]))
        #expect(package.fileWrappers?["photo.png"]?.regularFileContents == png)
    }

    @Test func thePDFHasAHeadingOutline() async throws {
        let filler = (0..<80).map { "<p>Filler paragraph \($0).</p>" }.joined()
        let html = MobileRenderedExport.document(
            body: "<h1 id=\"h-line-1\">Alpha</h1><p>a</p><h2>Beta &amp; <em>more</em></h2>\(filler)<h1>Omega</h1><p>end</p>",
            title: "Outline", preferences: MobilePreferences(), dark: false)
        let renderer = MobileRenderedExport()
        try await renderer.load(html)
        let document = try #require(PDFDocument(data: try renderer.pdf(title: "Outline")))
        let root = try #require(document.outlineRoot)
        #expect((0..<root.numberOfChildren).compactMap { root.child(at: $0)?.label } == ["Alpha", "Omega"])
        #expect(root.child(at: 0)?.child(at: 0)?.label == "Beta & more")
        let last = try #require(root.child(at: 1)?.destination?.page)
        #expect(document.index(for: last) > 0)
        #expect(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Outline")
    }

    @Test func aChosenPDFThemeWinsOverTheAppAppearanceForPDFOnly() throws {
        let defaults = try #require(UserDefaults(suiteName: "pdf-theme-" + UUID().uuidString))
        let preferences = MobilePreferences()
        let follow = MobileRenderedExport.appearance(format: .pdf, preferences: preferences, dark: false, themed: true, defaults: defaults)
        #expect(!follow.dark && follow.preferences == preferences)
        defaults.set(ThemeCatalog.defaultDarkId, forKey: MobilePDFTheme.key)
        // A caller that does not pass the returned preferences on gets the app's look, never half a theme.
        let unthemed = MobileRenderedExport.appearance(format: .pdf, preferences: preferences, dark: false, defaults: defaults)
        #expect(!unthemed.dark && unthemed.preferences == preferences)
        let chosen = MobileRenderedExport.appearance(format: .pdf, preferences: preferences, dark: false, themed: true, defaults: defaults)
        let theme = try #require(ThemeCatalog.theme(id: ThemeCatalog.defaultDarkId))
        #expect(chosen.dark)
        #expect(chosen.preferences.theme(dark: chosen.dark).id == theme.id)
        #expect(chosen.foreground == theme.editor["color-text"])
        let html = MobileRenderedExport.appearance(format: .html, preferences: preferences, dark: false, themed: true, defaults: defaults)
        #expect(!html.dark && html.preferences == preferences)
        // A theme that no longer exists falls back to the app's look.
        defaults.set("gone", forKey: MobilePDFTheme.key)
        #expect(!MobileRenderedExport.appearance(format: .pdf, preferences: preferences, dark: false, themed: true, defaults: defaults).dark)
    }
}
