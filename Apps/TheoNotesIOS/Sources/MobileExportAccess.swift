// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import TheoNotesCore
import Foundation
import UIKit
import UniformTypeIdentifiers

/// Captures only persistently unprotected notes. Authentication never grants export access.
/// Keep the capture through all suspension points and revalidate immediately at publication.
@MainActor
final class MobileExportAccess {
    private let library: MobileLibrary
    let notes: [Note]
    private(set) var plainText = ""
    /// Observable only within the module: true across the actual renderer suspension.
    private(set) var isRendering = false

    /// "Merge into one file": `notes` is then the one joined note of a throwaway library.
    private let merged: MergedExport?

    init(library: MobileLibrary, ids: [String]) throws {
        merged = nil
        self.library = library
        guard !library.appLocked else { throw CocoaError(.fileReadNoPermission) }
        notes = try Set(ids).sorted().compactMap { id in
            guard let note = try library.store.note(id: id), !note.isLocked else { return nil }
            return note
        }
    }

    /// The notes `ids`, in that order, as the chapters of one e-book (C1). Locked notes are left out.
    init(library: MobileLibrary, chapters ids: [String]) throws {
        merged = nil
        self.library = library
        guard !library.appLocked else { throw CocoaError(.fileReadNoPermission) }
        var seen = Set<String>()
        notes = try ids.filter { seen.insert($0).inserted }.compactMap { id in
            guard let note = try library.store.note(id: id), !note.isLocked else { return nil }
            return note
        }
    }

    /// The e-book of `notes`, a chapter each, named after the tag, else after the one note.
    func book(preferences: MobilePreferences, tag: String? = nil) async throws -> (wrapper: FileWrapper, name: String, type: UTType) {
        let title = EpubExport.title(noteTitles: notes.map(\.title), tag: tag)
        let data = try await bookData(title: title, preferences: preferences)
        return (FileWrapper(regularFileWithContents: data), NoteExport.filename(title: title) + ".epub", .epub)
    }

    private func bookData(title: String, preferences: MobilePreferences) async throws -> Data {
        try validate()
        guard !notes.isEmpty else { throw CocoaError(.fileReadNoPermission) }
        let export = try EpubExport(notes: notes, store: merged?.store ?? library.store, paths: merged?.paths ?? library.paths,
                                    keepTags: preferences.keepTagsOnExport)
        defer { isRendering = false }
        isRendering = true
        let data = try await MobileBatchRenderer.book(export, title: title) { try validate() }
        try validate()
        return data
    }

    /// The notes `ids`, in that order, as one note. Locked notes are left out.
    init(library: MobileLibrary, merging ids: [String]) throws {
        self.library = library
        guard !library.appLocked, let merged = try MergedExport(ids: ids, from: library.store) else {
            throw CocoaError(.fileReadNoPermission)
        }
        self.merged = merged
        notes = [merged.note]
    }

    deinit { merged?.discard() }

    func validate() throws {
        try Task.checkCancellation()
        guard !library.appLocked, !notes.isEmpty,
              try (merged?.sourceIDs ?? notes.map(\.id)).allSatisfy({ try library.store.note(id: $0).map { !$0.isLocked } == true }) else {
            throw CocoaError(.fileReadNoPermission)
        }
    }

    @discardableResult
    func publish<T>(_ action: () throws -> T) throws -> T {
        try validate()
        return try action()
    }

    private func attachmentURL(_ filename: String, noteID: String) throws -> URL? {
        guard let merged else { return try library.attachmentURL(filename, noteID: noteID) }
        return AttachmentStore(paths: merged.paths, database: merged.database).url(for: filename, noteId: noteID)
    }

    /// The one file of a merged export, named `name` (a tag) or after the first note.
    func mergedFile(format: MobileExportFormat, preferences: MobilePreferences, dark: Bool,
                    name: String? = nil) async throws -> (wrapper: FileWrapper, name: String, type: UTType) {
        try validate()
        guard let note = notes.first else { throw CocoaError(.fileReadUnknown) }
        let stem = NoteExport.filename(title: name ?? note.title)
        // Markdown with files beside it is a ZIP, as for one note.
        if format == .markdown {
            var paths: [String: String] = [:]
            let folder = try NoteExport.batch(notes: notes, format: .markdown, tagRoot: nil, fileExtension: "md",
                options: ExportOptions(includeAttachments: preferences.exportIncludeAttachments, embedImages: preferences.exportEmbedImages),
                paths: &paths) { id, file in try attachmentURL(file, noteID: id) }
            if folder.fileWrappers?.count == 1, let file = folder.fileWrappers?.values.first, file.isRegularFile {
                return (file, stem + ".md", .plainText)
            }
            return (try MobileRenderedExport.zipped(folder, name: stem), stem + ".zip", .zip)
        }
        let wrapper = try await document(format: format, preferences: preferences, dark: dark, packages: true)
        return (wrapper, stem + "." + format.fileExtension(for: wrapper), format.contentType(for: wrapper))
    }

    /// `selection` replaces the note's text as the source (Copy As of selected text). `copy` applies "Keep Tags" to Markdown too:
    /// exports keep Markdown tags as written, Copy As follows the setting (A10).
    /// `packages`: the caller can save a folder, so rich text of a note with pictures comes as RTFD.
    func document(format: MobileExportFormat, preferences: MobilePreferences, dark: Bool,
                  selection: String? = nil, copy: Bool = false, packages: Bool = false) async throws -> FileWrapper {
        try validate()
        guard notes.count == 1, let note = notes.first else { throw CocoaError(.fileReadUnknown) }
        let source = selection ?? note.text
        plainText = source
        let wrapper: FileWrapper
        switch format {
        case .markdown:
            plainText = copy && !preferences.keepTagsOnExport ? ExportText.removingTags(source) : source
            wrapper = FileWrapper(regularFileWithContents: Data(plainText.utf8))
        case .textBundle:
            wrapper = try NoteExport.textBundle(note: note, includeAttachments: preferences.exportIncludeAttachments,
                                                attachmentURL: { try attachmentURL($0, noteID: note.id) })
        case .epub:
            wrapper = FileWrapper(regularFileWithContents: try await bookData(
                title: EpubExport.title(noteTitles: [note.title], tag: nil), preferences: preferences))
        case .docx:
            defer { isRendering = false }
            isRendering = true
            wrapper = FileWrapper(regularFileWithContents: try await MobileBatchRenderer.word(note: note, source: source,
                keepTags: preferences.keepTagsOnExport, images: preferences.exportIncludeAttachments ? try exportImages(note) : [:]))
        default:
            let appearance = MobileRenderedExport.appearance(format: format, preferences: preferences, dark: dark, themed: true)
            let renderer = MobileBatchRenderer()
            defer { renderer.cancel(); isRendering = false }
            isRendering = true
            let images = format == .plainText ? [:] : try exportImages(note)
            let rendered = try await renderer.render(source: source,
                attachments: images, keepTags: preferences.keepTagsOnExport,
                wikiLinks: [:], foreground: appearance.foreground)
            try validate()
            plainText = rendered.text
            let html = MobileRenderedExport.document(body: rendered.html, title: note.title, preferences: appearance.preferences, dark: appearance.dark)
            if format == .rtf, packages, preferences.exportIncludeAttachments, !images.isEmpty,
               let package = try await MobileRenderedExport.rtfd(html, images: images) {
                try validate()
                return package
            }
            if format == .jpeg {
                let page = MobileRenderedExport()
                try await page.load(html)
                try validate()
                let parts = try await page.jpegParts()
                try validate()
                return try MobileRenderedExport.jpegFile(parts, stem: NoteExport.filename(title: note.title))
            }
            let data: Data
            switch format {
            case .plainText: data = Data(rendered.text.utf8)
            case .html: data = Data(html.utf8)
            case .rtf: data = try await MobileRenderedExport.rtf(html)
            case .pdf:
                let document = MobileRenderedExport()
                try await document.load(html)
                try validate()
                data = try document.pdf(title: note.title)
            default: throw CocoaError(.fileWriteUnsupportedScheme)
            }
            wrapper = FileWrapper(regularFileWithContents: data)
        }
        try validate()
        return wrapper
    }

    func exportImages(_ note: Note) throws -> [String: String] {
        try validate()
        guard notes.contains(where: { $0.id == note.id }), !note.isLocked else { throw CocoaError(.fileReadNoPermission) }
        var images: [String: String] = [:], total = 0
        for attachment in NoteParser.metadata(for: note.text).attachments where attachment.isImage && images[attachment.filename] == nil {
            guard let url = try attachmentURL(attachment.filename, noteID: note.id) else {
                throw CocoaError(.fileReadNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "An image is missing: " + attachment.filename])
            }
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 64 * 1024 * 1024 - total else {
                throw CocoaError(.fileReadTooLarge, userInfo: [NSLocalizedDescriptionKey: "These images are too large for a rendered export. Export a TextBundle to keep the original files."])
            }
            var bytes = SketchTrim.trimmed(try Data(contentsOf: url), filename: attachment.filename)
            var mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? ""
            if !["image/png", "image/jpeg", "image/gif", "image/webp"].contains(mime) {
                guard let converted = UIImage(data: bytes)?.pngData() else { throw CocoaError(.fileReadCorruptFile) }
                bytes = converted; mime = "image/png"
            }
            total += bytes.count
            guard total <= 64 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
            images[attachment.filename] = "data:" + mime + ";base64," + bytes.base64EncodedString()
        }
        return images
    }

}
