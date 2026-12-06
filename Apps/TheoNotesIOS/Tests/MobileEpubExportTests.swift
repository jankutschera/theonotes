// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import TheoNotesCore
import Foundation
import Testing
import UIKit
@testable import BaerchenIOS

/// C1: ePub on iPhone and iPad.
@Suite(.serialized) @MainActor struct MobileEpubExportTests {
    private func makeLibrary() throws -> MobileLibrary {
        try MobileLibrary(paths: AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("epub-export-" + UUID().uuidString)))
    }

    /// A book is a stored ZIP, so its files are readable in the bytes.
    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    /// `THEONOTES_EPUB_DIR` keeps the books, to run epubcheck over them.
    private func keep(_ data: Data, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["THEONOTES_EPUB_DIR"] else { return }
        try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }

    @Test func aNoteBecomesABookWithItsPictureMathAndDiagram() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        let note = try library.store.create(text: "# Trip\n\n## Plan\n\n$x^2$\n\n```mermaid\nflowchart LR\n  A --> B\n```\n")
        let png = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).pngData { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        let name = try library.addAttachment(data: png, filename: "photo.png", noteID: note.id)
        let current = try #require(try library.store.note(id: note.id))
        _ = try library.store.updateText(id: note.id, text: current.text + "\n![](\(name))\n", expectedRevision: current.revision)
        let access = try MobileExportAccess(library: library, ids: [note.id])
        let wrapper = try await access.document(format: .epub, preferences: MobilePreferences(), dark: true)
        let data = try #require(wrapper.regularFileContents)
        try keep(data, "ios-note.epub")
        #expect(data.subdata(in: 30..<58) == Data("mimetypeapplication/epub+zip".utf8))
        let xml = text(data)
        #expect(xml.contains("OEBPS/images/image-1.") && xml.contains("<svg") && xml.contains("chapter-1.xhtml#h-2"))
        #expect(MobileExportFormat.epub.fileExtension(for: wrapper) == "epub")
        #expect(MobileExportFormat.epub.contentType(for: wrapper) == .epub)
    }

    @Test func severalNotesBecomeOneBookInListOrderWithoutTheLockedOne() async throws {
        let library = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: library.paths.root) }
        let first = try library.store.create(text: "# Alpha\n\n[[Beta]]")
        let second = try library.store.create(text: "# Beta\n\nsecond words")
        let secret = try library.store.create(text: "# Secret\n\nhidden words")
        try await library.unlockNotes(password: "disposable-test-password", createPassword: true)
        try library.lockNote(secret.id)
        let access = try MobileExportAccess(library: library, chapters: [second.id, secret.id, first.id, second.id])
        #expect(access.notes.map(\.id) == [second.id, first.id])
        let file = try await access.book(preferences: MobilePreferences(), tag: "travel")
        #expect(file.name == "travel.epub" && file.type == .epub)
        let data = try #require(file.wrapper.regularFileContents)
        try keep(data, "ios-book.epub")
        let xml = text(data)
        #expect(xml.contains("href=\"chapter-1.xhtml\"") && xml.contains("<dc:title>travel</dc:title>") && !xml.contains("hidden words"))
        // A note locked after the book was made stops its publication.
        try library.lockNote(first.id)
        #expect(throws: Error.self) { try access.publish {} }
    }
}
