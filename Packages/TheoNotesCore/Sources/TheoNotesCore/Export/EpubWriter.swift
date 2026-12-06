// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// EPUB 3 export, one writer for Mac, iPhone and iPad (spec 5.1): one XHTML file per note, a
/// table of contents from the note titles and their headings, one stylesheet, pictures as files,
/// zipped with `ZipArchive` (stored entries, "mimetype" first).
///
/// Not covered: covers, fonts, per-theme styling, EPUB 2.
public enum EpubWriter {
    /// What the export page's `xhtml` (`web/editor/src/export/page.ts`) returns for one note.
    public struct Page: Codable, Equatable, Sendable {
        /// The rendered note as one XML element, as `XMLSerializer` writes it.
        public var xhtml: String
        /// The stylesheet of the page.
        public var css: String
        public var headings: [RenderedHeading]

        public init(xhtml: String, css: String, headings: [RenderedHeading]) {
            self.xhtml = xhtml; self.css = css; self.headings = headings
        }
    }

    public struct Chapter: Sendable {
        public var title: String
        public var page: Page

        public init(title: String, page: Page) {
            self.title = title; self.page = page
        }
    }

    /// The file of the chapter at `index`: what a wiki link between two notes of a book points at.
    public static func chapterName(_ index: Int) -> String { "chapter-\(index + 1).xhtml" }

    /// `picture` returns the bytes behind an image's `src` (a `data:` URI is read here). PNG, JPEG,
    /// GIF and SVG become files of the book; anything else, and nil, leaves the image's name in the
    /// text. The stylesheet is the first chapter's.
    public static func data(
        title: String, language: String = Locale.current.language.minimalIdentifier,
        identifier: UUID = UUID(), modified: Date = .now, chapters: [Chapter],
        picture: (String) -> Data? = { _ in nil }
    ) -> Data {
        var images = Images()
        var bodies = chapters.map { images.rewrite(clean($0.page.xhtml), picture: picture) }
        let names = chapters.indices.map(chapterName)
        let ids = Dictionary(uniqueKeysWithValues: zip(names, bodies.map(identifiers)))
        bodies = zip(names, bodies).map { name, body in checkingLinks(body, in: name, ids: ids) }

        let titles = chapters.map { escape($0.title.isEmpty ? "Untitled" : $0.title) }
        let bookTitle = escape(title.isEmpty ? "Untitled" : title)
        let language = escape(language.isEmpty ? "en" : language)
        func xhtml(_ title: String, head: String = "", body: String) -> Data {
            Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <!DOCTYPE html>
                <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="\(language)" xml:lang="\(language)">
                <head><meta charset="utf-8" /><title>\(title)</title>\(head)</head>
                <body>
                \(body)
                </body>
                </html>

                """.utf8)
        }
        let stylesheet = "<link rel=\"stylesheet\" type=\"text/css\" href=\"style.css\" />"

        let contents = zip(chapters, zip(names, titles)).map { chapter, entry in
            "<li><a href=\"\(entry.0)\">\(entry.1)</a>\(outline(of: chapter, file: entry.0))</li>"
        }.joined(separator: "\n")
        let nav = xhtml(bookTitle, head: stylesheet,
                        body: "<nav epub:type=\"toc\" id=\"toc\"><h1>Contents</h1><ol>\n\(contents)\n</ol></nav>")

        var manifest = [
            "<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\" />",
            "<item id=\"style\" href=\"style.css\" media-type=\"text/css\" />",
        ]
        for (index, name) in names.enumerated() {
            let svg = bodies[index].contains("<svg") ? " properties=\"svg\"" : ""
            manifest.append("<item id=\"chapter-\(index + 1)\" href=\"\(name)\" media-type=\"application/xhtml+xml\"\(svg) />")
        }
        for (index, image) in images.files.enumerated() {
            manifest.append("<item id=\"image-\(index + 1)\" href=\"\(image.name)\" media-type=\"\(image.type)\" />")
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let opf = """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
            <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="id">urn:uuid:\(identifier.uuidString.lowercased())</dc:identifier>
            <dc:title>\(bookTitle)</dc:title>
            <dc:language>\(language)</dc:language>
            <meta property="dcterms:modified">\(formatter.string(from: modified))</meta>
            </metadata>
            <manifest>
            \(manifest.joined(separator: "\n"))
            </manifest>
            <spine>
            \(chapters.indices.map { "<itemref idref=\"chapter-\($0 + 1)\" />" }.joined(separator: "\n"))
            </spine>
            </package>

            """
        let container = """
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
            <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml" /></rootfiles>
            </container>

            """

        var entries: [(name: String, data: Data)] = [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(container.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/nav.xhtml", nav),
            ("OEBPS/style.css", Data((chapters.first?.page.css ?? "").utf8)),
        ]
        for (index, name) in names.enumerated() {
            entries.append(("OEBPS/" + name, xhtml(titles[index], head: stylesheet, body: bodies[index])))
        }
        entries += images.files.map { ("OEBPS/" + $0.name, $0.data) }
        return ZipArchive.data(entries: entries)
    }

    // MARK: - Contents

    /// The headings of a chapter as nested lists. A first heading that repeats the note's title is
    /// the chapter's own entry.
    private static func outline(of chapter: Chapter, file: String) -> String {
        var headings = chapter.page.headings.filter { !$0.text.isEmpty }
        if let first = headings.first, first.level == 1, first.text == chapter.title { headings.removeFirst() }
        var xml = ""
        var levels: [Int] = []
        for heading in headings {
            if let last = levels.last, heading.level > last {
                xml += "<ol>"
                levels.append(heading.level)
            } else {
                while levels.count > 1, heading.level <= levels[levels.count - 2] {
                    xml += "</li></ol>"
                    levels.removeLast()
                }
                if levels.isEmpty {
                    xml += "<ol>"
                } else {
                    xml += "</li>"
                    levels.removeLast()
                }
                levels.append(heading.level)
            }
            xml += "<li><a href=\"\(file)#\(escape(heading.anchor))\">\(escape(clean(heading.text)))</a>"
        }
        return xml + String(repeating: "</li></ol>", count: levels.count)
    }

    // MARK: - XML
    // The page is `XMLSerializer` output: `<` and `>` appear only around tags, so edits that stay
    // inside a tag never touch note text.

    private static var tag: Regex<Substring> { /<[^<>]+>/ }

    private static func identifiers(in body: String) -> Set<String> {
        Set(body.matches(of: tag).compactMap { value(of: "id", in: String($0.output)).map(unescape) })
    }

    /// A link to an id that is not there would make the book invalid: it points at the file instead.
    private static func checkingLinks(_ body: String, in file: String, ids: [String: Set<String>]) -> String {
        body.replacing(tag) { match -> String in
            let element = String(match.output)
            guard element.hasPrefix("<a "), let href = value(of: "href", in: element),
                  let hash = href.firstIndex(of: "#") else { return element }
            let target = href[..<hash].isEmpty ? file : String(href[..<hash])
            guard let known = ids[target] else { return element }
            let fragment = unescape(String(href[href.index(after: hash)...]))
            if known.contains(fragment) || known.contains(fragment.removingPercentEncoding ?? fragment) { return element }
            return element.replacingOccurrences(of: " href=\"\(href)\"", with: " href=\"\(target)\"")
        }
    }

    private static func value(of attribute: String, in element: String) -> String? {
        guard let start = element.range(of: " \(attribute)=\""),
              let end = element[start.upperBound...].firstIndex(of: "\"") else { return nil }
        return String(element[start.upperBound..<end])
    }

    private struct Images {
        var files: [(name: String, type: String, data: Data)] = []
        private var names: [Data: String] = [:]

        /// Pictures become files of the book, and a file card is not drawn as missing: leaving
        /// other files out is what an e-book does.
        mutating func rewrite(_ body: String, picture: (String) -> Data?) -> String {
            var out = ""
            var done = body.startIndex
            for match in body.matches(of: EpubWriter.tag) {
                var element = String(match.output)
                if element.hasPrefix("<a class=\"bc-file") {
                    element = element.replacingOccurrences(of: " bc-missing\"", with: "\"")
                } else if element.hasPrefix("<img "), let source = EpubWriter.value(of: "src", in: element) {
                    let decoded = EpubWriter.unescape(source)
                    let bytes = decoded.hasPrefix("data:") ? EpubWriter.dataURI(decoded) : picture(decoded)
                    if let bytes, let name = add(bytes) {
                        element = element.replacingOccurrences(of: " src=\"\(source)\"", with: " src=\"\(name)\"")
                    } else {
                        element = "<span class=\"bc-missing-image\">\(EpubWriter.value(of: "alt", in: element) ?? "")</span>"
                    }
                }
                out += body[done..<match.range.lowerBound] + element
                done = match.range.upperBound
            }
            return out + body[done...]
        }

        private mutating func add(_ data: Data) -> String? {
            if let name = names[data] { return name }
            let kind: (String, String)
            if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
                kind = ("png", "image/png")
            } else if data.starts(with: [0xFF, 0xD8, 0xFF]) {
                kind = ("jpg", "image/jpeg")
            } else if data.starts(with: Array("GIF8".utf8)) {
                kind = ("gif", "image/gif")
            } else if String(decoding: data.prefix(1024), as: UTF8.self).contains("<svg") {
                kind = ("svg", "image/svg+xml")
            } else {
                return nil
            }
            let name = "images/image-\(files.count + 1).\(kind.0)"
            files.append((name, kind.1, data))
            names[data] = name
            return name
        }
    }

    private static func dataURI(_ uri: String) -> Data? {
        guard let comma = uri.firstIndex(of: ",") else { return nil }
        let payload = String(uri[uri.index(after: comma)...])
        if uri[..<comma].hasSuffix(";base64") { return Data(base64Encoded: payload) }
        return payload.removingPercentEncoding.map { Data($0.utf8) }
    }

    /// Drops the control characters XML 1.0 does not allow.
    private static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0.value == 9 || $0.value == 10 || $0.value == 13 || ($0.value >= 32 && $0.value != 0xFFFE && $0.value != 0xFFFF)
        }))
    }

    private static func escape(_ text: String) -> String {
        clean(text).replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func unescape(_ value: String) -> String {
        value.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
