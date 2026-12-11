// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// One e-book of one or several notes (C1), a chapter per note in the order given. The app renders
/// each of `requests` with its export page and hands the pages to `data`.
public struct EpubExport: Sendable {
    public let notes: [Note]
    public let requests: [RenderRequest]
    private let store: NoteStore
    private let paths: AppPaths

    /// A tag export takes the tag's name, one note its title.
    public static func title(noteTitles: [String], tag: String?) -> String {
        if let tag { return tag }
        guard noteTitles.count == 1 else { return "Theo Notes export" }
        return noteTitles[0].isEmpty ? "Untitled" : noteTitles[0]
    }

    /// Throws `ExportError.noteLocked` for a locked note. The look is the app's default light theme
    /// and typography, whatever the app shows now.
    public init(notes: [Note], store: NoteStore, paths: AppPaths, keepTags: Bool) throws {
        self.notes = notes
        self.store = store
        self.paths = paths
        let builder = RenderRequestBuilder(store: store, paths: paths)
        let theme = ThemeCatalog.theme(id: ThemeCatalog.defaultLightId)?.editorVariables ?? [:]
        let chapters = Dictionary(notes.enumerated().map { ($0.element.id, EpubWriter.chapterName($0.offset)) },
                                  uniquingKeysWith: { first, _ in first })
        requests = try notes.map { note in
            try builder.request(
                for: note, mode: .document, theme: theme, appearance: .light, typography: EditorTypography(),
                attachments: .images, wikiLinks: .exported(chapters.filter { $0.key != note.id }), keepTags: keepTags)
        }
    }

    /// The book, and `"<noteId>/<filename>"` of each picture whose file could not be read.
    public func data(title: String, pages: [EpubWriter.Page]) throws -> (data: Data, missingAttachments: [String]) {
        var owners: [String: (noteID: String, name: String)] = [:]
        for request in requests {
            for (name, source) in request.attachmentSources { owners[source] = (request.noteId, name) }
        }
        let attachments = AttachmentStore(paths: paths, database: store.db)
        var missing: [String] = []
        let data = EpubWriter.data(
            title: title, chapters: zip(notes, pages).map { EpubWriter.Chapter(title: $0.title, page: $1) }
        ) { source in
            guard let owner = owners[source] else { return nil }
            guard let url = attachments.url(for: owner.name, noteId: owner.noteID), let bytes = try? Data(contentsOf: url) else {
                missing.append("\(owner.noteID)/\(owner.name)")
                return nil
            }
            return SketchTrim.trimmed(bytes, filename: owner.name)
        }
        return (data, missing)
    }
}
