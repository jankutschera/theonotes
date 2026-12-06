// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
import ZIPFoundation
@testable import TheoNotesCore

/// C1: the EPUB package. CI also runs epubcheck over books made from the real export page
/// (`EpubExportTests` in the Mac app tests).
@Suite struct EpubWriterTests {
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhWpf7wAAAABJRU5ErkJggg==")!

    private func page(_ body: String, headings: [RenderedHeading] = []) -> EpubWriter.Page {
        EpubWriter.Page(xhtml: "<main xmlns=\"http://www.w3.org/1999/xhtml\" class=\"bc-export\">\(body)</main>",
                        css: ".bc-export { color: black }", headings: headings)
    }

    private func files(_ data: Data) throws -> (names: [String], text: (String) throws -> String) {
        let archive = try Archive(data: data, accessMode: .read)
        return (archive.map(\.path), { name in
            var bytes = Data()
            _ = try archive.extract(try #require(archive[name])) { bytes += $0 }
            return String(decoding: bytes, as: UTF8.self)
        })
    }

    private func wellFormed(_ xml: String) -> Bool { XMLParser(data: Data(xml.utf8)).parse() }

    @Test func thePackageStartsWithAStoredMimetypeAndListsEveryFile() throws {
        let data = EpubWriter.data(
            title: "Trip <& notes>", language: "de",
            identifier: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, modified: Date(timeIntervalSince1970: 0),
            chapters: [.init(title: "One", page: page("<p>a<img src=\"pic\" alt=\"p.png\" width=\"120\" /></p>")),
                       .init(title: "Two", page: page("<p>b</p><div><svg xmlns=\"http://www.w3.org/2000/svg\"></svg></div>"))],
            picture: { $0 == "pic" ? Self.png : nil })

        // OCF: "mimetype" first, stored, no extra field, so a reader finds it at fixed offsets.
        #expect(data.subdata(in: 30..<38) == Data("mimetype".utf8))
        #expect(data.subdata(in: 38..<58) == Data("application/epub+zip".utf8))
        let (names, text) = try files(data)
        #expect(names == ["mimetype", "META-INF/container.xml", "OEBPS/content.opf", "OEBPS/nav.xhtml", "OEBPS/style.css",
                          "OEBPS/chapter-1.xhtml", "OEBPS/chapter-2.xhtml", "OEBPS/images/image-1.png"])
        #expect(try text("META-INF/container.xml").contains("full-path=\"OEBPS/content.opf\""))
        let opf = try text("OEBPS/content.opf")
        for name in names.filter({ $0.hasPrefix("OEBPS/") && $0 != "OEBPS/content.opf" }) {
            #expect(opf.contains("href=\"\(name.dropFirst("OEBPS/".count))\""), "\(name) is not in the manifest")
        }
        #expect(opf.contains("<dc:identifier id=\"id\">urn:uuid:11111111-2222-3333-4444-555555555555</dc:identifier>"))
        #expect(opf.contains("<dc:title>Trip &lt;&amp; notes&gt;</dc:title>"))
        #expect(opf.contains("<dc:language>de</dc:language>"))
        #expect(opf.contains("<meta property=\"dcterms:modified\">1970-01-01T00:00:00Z</meta>"))
        #expect(opf.contains("href=\"chapter-2.xhtml\" media-type=\"application/xhtml+xml\" properties=\"svg\""))
        #expect(!opf.contains("href=\"chapter-1.xhtml\" media-type=\"application/xhtml+xml\" properties"))
        #expect(!opf.contains("dc:creator"))
        #expect(try text("OEBPS/chapter-1.xhtml").contains("<img src=\"images/image-1.png\" alt=\"p.png\" width=\"120\" />"))
        #expect(try text("OEBPS/chapter-1.xhtml").contains("href=\"style.css\""))
        for name in names where name.hasSuffix("xml") || name.hasSuffix(".opf") {
            #expect(wellFormed(try text(name)), "\(name) is not well-formed")
        }
    }

    @Test func theContentsListsEveryChapterWithItsHeadingsNested() throws {
        let headings = [RenderedHeading(level: 1, text: "One", anchor: "h-1"), RenderedHeading(level: 2, text: "A & B", anchor: "h-2"),
                        RenderedHeading(level: 3, text: "Deep", anchor: "h-3"), RenderedHeading(level: 2, text: "C", anchor: "h-4")]
        let data = EpubWriter.data(title: "Book", chapters: [.init(title: "One", page: page("<p/>", headings: headings)),
                                                             .init(title: "", page: page("<p/>"))])
        let nav = try files(data).text("OEBPS/nav.xhtml")
        #expect(wellFormed(nav))
        // The note's title heading is the chapter's own entry, not a second one below it.
        #expect(nav.contains("<li><a href=\"chapter-1.xhtml\">One</a><ol>"
            + "<li><a href=\"chapter-1.xhtml#h-2\">A &amp; B</a><ol><li><a href=\"chapter-1.xhtml#h-3\">Deep</a></li></ol></li>"
            + "<li><a href=\"chapter-1.xhtml#h-4\">C</a></li></ol></li>"))
        #expect(nav.contains("<li><a href=\"chapter-2.xhtml\">Untitled</a></li>"))
    }

    @Test func picturesAReaderCannotShowBecomeTheirNameAndDataImagesBecomeFiles() throws {
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>"
        let encoded = svg.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let body = "<img src=\"gone\" alt=\"gone.png\" /><img src=\"heic\" alt=\"a &amp; b.heic\" />"
            + "<img alt=\"\" src=\"data:image/svg+xml;charset=utf-8,\(encoded)\" />"
            + "<img src=\"data:image/png;base64,\(Self.png.base64EncodedString())\" alt=\"x\" /><img src=\"same\" alt=\"y\" />"
        let data = EpubWriter.data(title: "T", chapters: [.init(title: "T", page: page(body))], picture: { source in
            source == "heic" ? Data("\0\0\0 ftypheic".utf8) : source == "same" ? Self.png : nil
        })
        let (names, text) = try files(data)
        #expect(names.filter { $0.hasPrefix("OEBPS/images/") } == ["OEBPS/images/image-1.svg", "OEBPS/images/image-2.png"])
        #expect(try text("OEBPS/images/image-1.svg") == svg)
        let chapter = try text("OEBPS/chapter-1.xhtml")
        #expect(chapter.contains("<span class=\"bc-missing-image\">gone.png</span><span class=\"bc-missing-image\">a &amp; b.heic</span>"))
        #expect(chapter.contains("<img alt=\"\" src=\"images/image-1.svg\" /><img src=\"images/image-2.png\" alt=\"x\" /><img src=\"images/image-2.png\" alt=\"y\" />"))
        #expect(!chapter.contains("data:"))
        #expect(wellFormed(chapter))
    }

    @Test func fileCardsAreNotShownAsMissingAndControlCharactersAreDropped() throws {
        let data = EpubWriter.data(title: "A\u{1}B", chapters: [
            .init(title: "N\u{B}", page: page("<a class=\"bc-file bc-missing\"><span class=\"bc-file-name\">a.zip</span></a><p>x\u{0}y\u{C}\tz</p>")),
        ])
        let (_, text) = try files(data)
        let chapter = try text("OEBPS/chapter-1.xhtml")
        #expect(chapter.contains("<a class=\"bc-file\">"))
        #expect(chapter.contains("<p>xy\tz</p>"))
        #expect(try text("OEBPS/content.opf").contains("<dc:title>AB</dc:title>"))
        #expect(wellFormed(chapter))
    }

    /// A link to a heading that is not on its page (tags left out can empty a heading) points at
    /// the page instead.
    @Test func aLinkToAHeadingThatIsNotThereDropsTheFragment() throws {
        let data = EpubWriter.data(title: "T", chapters: [
            .init(title: "A", page: page("<a class=\"bc-wikilink\" href=\"chapter-2.xhtml#h-1\">ok</a><a href=\"chapter-2.xhtml#h-9\">gone</a><a href=\"#h-7\">self</a>")),
            .init(title: "B", page: page("<h1 id=\"h-1\">B</h1>")),
        ])
        let chapter = try files(data).text("OEBPS/chapter-1.xhtml")
        #expect(chapter.contains("href=\"chapter-2.xhtml#h-1\">ok</a><a href=\"chapter-2.xhtml\">gone</a><a href=\"chapter-1.xhtml\">self</a>"))
    }
}

/// C1: which notes become which chapters, and what a chapter's page is asked to render.
@Suite struct EpubExportTests {
    let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("epub-\(UUID().uuidString)"))

    private func library() throws -> (AppDatabase, NoteStore) {
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        let database = try AppDatabase.inMemory()
        return (database, NoteStore(db: database, notifier: nil, paths: paths))
    }

    @Test func linksBetweenTheNotesBecomeChapterLinksAndOthersStayText() throws {
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let (_, store) = try library()
        let first = try store.create(text: "# First\n\n[[Second]] [[Second/Part]] [[Outside]] [[First/First]]")
        let second = try store.create(text: "# Second\n\n## Part\n")
        _ = try store.create(text: "# Outside")
        let book = try EpubExport(notes: [first, second], store: store, paths: paths, keepTags: true)
        #expect(book.requests.map(\.mode) == [.document, .document])
        #expect(book.requests.map(\.appearance) == [.light, .light])
        #expect(book.requests[0].wikiLinks == [RenderWikiLink(href: "chapter-2.xhtml"), RenderWikiLink(href: "chapter-2.xhtml#h-2"),
                                               nil, RenderWikiLink(href: "#h-1")])
        #expect(!book.requests[0].theme.isEmpty)
    }

    @Test func attachedPicturesGoIntoTheBookAndAMissingOneIsReported() throws {
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let (database, store) = try library()
        let note = try store.create(text: "# N\n\n![](p.png) ![](lost.png) [f](f.pdf)")
        let files = AttachmentStore(paths: paths, database: database)
        _ = try files.add(data: Data([0x89, 0x50, 0x4E, 0x47]), filename: "p.png", to: note.id)
        _ = try files.add(data: Data([0x89, 0x50, 0x4E, 0x47, 1]), filename: "lost.png", to: note.id)
        _ = try files.add(data: Data([1]), filename: "f.pdf", to: note.id)
        let book = try EpubExport(notes: [try #require(try store.note(id: note.id))], store: store, paths: paths, keepTags: true)
        let sources = book.requests[0].attachmentSources
        #expect(Set(sources.keys) == ["p.png", "lost.png"])
        try FileManager.default.removeItem(at: try #require(files.url(for: "lost.png", noteId: note.id)))
        let body = "<main xmlns=\"http://www.w3.org/1999/xhtml\"><img src=\"\(sources["p.png"]!)\" alt=\"p.png\" /><img src=\"\(sources["lost.png"]!)\" alt=\"lost.png\" /></main>"
        let made = try book.data(title: "N", pages: [.init(xhtml: body, css: "", headings: [])])
        let archive = try Archive(data: made.data, accessMode: .read)
        #expect(archive.map(\.path).filter { $0.hasPrefix("OEBPS/images/") } == ["OEBPS/images/image-1.png"])
        #expect(made.missingAttachments == ["\(note.id)/lost.png"])
    }

    @Test func theBookIsNamedAfterTheTagTheOneNoteOrTheExport() {
        #expect(EpubExport.title(noteTitles: ["A", "B"], tag: "trips") == "trips")
        #expect(EpubExport.title(noteTitles: ["Packing"], tag: nil) == "Packing")
        #expect(EpubExport.title(noteTitles: ["A", "B"], tag: nil) == "Theo Notes export")
        #expect(EpubExport.title(noteTitles: [""], tag: nil) == "Untitled")
    }

    @Test func aLockedNoteIsRefused() throws {
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let (database, store) = try library()
        let note = try store.create(text: "Secret")
        try database.pool.write { try $0.execute(sql: "UPDATE note SET isLocked = 1, text = '', encryptedPayload = x'0102' WHERE id = ?", arguments: [note.id]) }
        let locked = try #require(try store.note(id: note.id))
        #expect(throws: ExportError.noteLocked(id: note.id)) { try EpubExport(notes: [locked], store: store, paths: paths, keepTags: true) }
    }
}
