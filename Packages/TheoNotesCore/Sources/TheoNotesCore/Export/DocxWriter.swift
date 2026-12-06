// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Word (DOCX) export, one writer for Mac, iPhone and iPad: a `DocModel` becomes WordprocessingML
/// with heading styles, Word's own list numbering, external hyperlinks, tables (with spans and
/// column alignment) and the pictures as `word/media/*`, zipped with `ZipArchive`.
///
/// Not covered: Word footnotes (the page's superscript label and numbered list), page layout
/// (Word's defaults), formulas and diagrams as pictures (their source, as in rich text).
public enum DocxWriter {
    /// `picture` returns the bytes behind an image's `src`; nil (or bytes no image decoder reads)
    /// leaves `[alt]` in the text.
    public static func data(_ model: DocModel, picture: (String) throws -> Data? = { _ in nil }) rethrows -> Data {
        var body = Body()
        try body.add(model.blocks, picture: picture)
        return body.package()
    }

    private struct Media {
        var name: String
        var data: Data
    }

    private struct Relationship {
        var type: String
        var target: String
        var external: Bool
    }

    private struct Picture {
        var data: Data
        var fileExtension: String
        var width: Int
        var height: Int
    }

    private static let relNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let wordNS = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\""
    private static let header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    private static let codeFont = "<w:rFonts w:ascii=\"Courier New\" w:hAnsi=\"Courier New\" w:cs=\"Courier New\"/>"
    /// styles, settings and numbering take the first ids.
    private static let fixedRelationships = 3
    /// The widest a picture is placed: 5.9 inches, inside the margins of A4 and Letter (EMU).
    private static let maxPictureWidth = 5_394_960
    private static let emuPerPixel = 9525

    /// Word tables have at most 63 columns.
    private static func columnSpan(_ cell: DocModel.Cell) -> Int { min(max(cell.colSpan ?? 1, 1), 63) }
    private static func rowSpan(_ cell: DocModel.Cell, most: Int) -> Int { min(max(cell.rowSpan ?? 1, 1), most) }

    private struct Body {
        var xml = ""
        var relationships: [Relationship] = []
        var media: [Media] = []
        var headings = Set<Int>()
        var usesHyperlinkStyle = false
        var usesCodeStyle = false
        /// One Word numbering instance per ordered list, so each counts from its own start.
        var numbers: [(list: Int, level: Int, start: Int)] = []
        var drawings = 0
        private var pictureRelationships: [String: (id: Int, picture: Picture)?] = [:]
        private var linkRelationships: [String: Int] = [:]

        mutating func add(_ blocks: [DocModel.Block], picture: (String) throws -> Data?) rethrows {
            var lastWasTable = false
            for block in blocks {
                let isTable = block.kind == .table
                // Word joins two tables that touch.
                if isTable, lastWasTable { xml += "<w:p/>" }
                // A table has no space of its own below it; headings and code bring their own above.
                let afterTable = lastWasTable && block.kind == .paragraph && block.heading == nil
                lastWasTable = isTable
                switch block.kind {
                case .paragraph:
                    try paragraph(block.runs ?? [], properties: properties(of: block, spaceBefore: afterTable), heading: block.heading, picture: picture)
                case .code:
                    usesCodeStyle = true
                    var runs: [DocModel.Run] = []
                    for (index, line) in (block.text ?? "").split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                        if index > 0 { runs.append(.init(br: true)) }
                        runs.append(.init(text: String(line)))
                    }
                    try paragraph(runs, properties: properties(of: block, style: "Code"), heading: nil, picture: picture)
                case .rule:
                    xml += "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"A0A0A0\"/></w:pBdr></w:pPr></w:p>"
                case .table:
                    try table(block.rows ?? [], picture: picture)
                }
            }
            if lastWasTable { xml += "<w:p/>" }
        }

        /// `w:pPr` children, in the order the schema wants them.
        private mutating func properties(of block: DocModel.Block, style: String? = nil, spaceBefore: Bool = false) -> String {
            var style = style
            if let level = block.heading.map({ min(max($0, 1), 6) }) { headings.insert(level); style = "Heading\(level)" }
            var out = style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? ""
            let quote = block.quote ?? 0
            var indent = 360 * quote
            var hanging = 0
            if let list = block.list {
                let level = min(max(list.level, 0), 8)
                indent += 360 * (level + 1)
                if list.continued != true, list.kind != .task {
                    out += "<w:numPr><w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"\(numberID(list, level: level))\"/></w:numPr>"
                    hanging = 360
                }
            }
            if quote > 0 { out += "<w:pBdr><w:left w:val=\"single\" w:sz=\"18\" w:space=\"8\" w:color=\"A0A0A0\"/></w:pBdr>" }
            if spaceBefore { out += "<w:spacing w:before=\"120\"/>" }
            if indent > 0 { out += "<w:ind w:left=\"\(indent)\"" + (hanging > 0 ? " w:hanging=\"\(hanging)\"" : "") + "/>" }
            return out
        }

        /// Bullets share numbering 1; every ordered list has its own, from 2.
        private mutating func numberID(_ list: DocModel.List, level: Int) -> Int {
            guard list.kind == .ordered else { return 1 }
            if let index = numbers.firstIndex(where: { $0.list == list.id }) { return index + 2 }
            numbers.append((list.id, level, list.start ?? 1))
            return numbers.count + 1
        }

        private mutating func table(_ rows: [[DocModel.Cell]], picture: (String) throws -> Data?) rethrows {
            // Where each cell starts, past the columns a cell above still covers.
            var grid: [[Int: DocModel.Cell]] = []
            var covered: [[Int: Int]] = Array(repeating: [:], count: rows.count)  // column -> span
            var columns = 1
            for (row, cells) in rows.enumerated() {
                var column = 0
                var placed: [Int: DocModel.Cell] = [:]
                for cell in cells {
                    while let span = covered[row][column] { column += span }
                    let colSpan = DocxWriter.columnSpan(cell)
                    placed[column] = cell
                    for below in (row + 1)..<(row + DocxWriter.rowSpan(cell, most: rows.count - row)) {
                        covered[below][column] = colSpan
                    }
                    column += colSpan
                }
                while let span = covered[row][column] { column += span }
                columns = max(columns, column)
                grid.append(placed)
            }
            xml += "<w:tbl><w:tblPr><w:tblW w:w=\"0\" w:type=\"auto\"/><w:tblBorders>"
            for side in ["top", "left", "bottom", "right", "insideH", "insideV"] {
                xml += "<w:\(side) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"A0A0A0\"/>"
            }
            xml += "</w:tblBorders><w:tblCellMar><w:top w:w=\"40\" w:type=\"dxa\"/><w:left w:w=\"100\" w:type=\"dxa\"/>"
                + "<w:bottom w:w=\"40\" w:type=\"dxa\"/><w:right w:w=\"100\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr><w:tblGrid>"
                + String(repeating: "<w:gridCol w:w=\"2000\"/>", count: columns) + "</w:tblGrid>"
            for row in grid.indices {
                xml += "<w:tr>"
                var column = 0
                while column < columns {
                    if let span = covered[row][column] {
                        xml += "<w:tc><w:tcPr>\(span > 1 ? "<w:gridSpan w:val=\"\(span)\"/>" : "")<w:vMerge/></w:tcPr><w:p/></w:tc>"
                        column += span
                    } else if let cell = grid[row][column] {
                        let colSpan = DocxWriter.columnSpan(cell), rowSpan = DocxWriter.rowSpan(cell, most: grid.count - row)
                        let merge = (colSpan > 1 ? "<w:gridSpan w:val=\"\(colSpan)\"/>" : "")
                            + (rowSpan > 1 ? "<w:vMerge w:val=\"restart\"/>" : "")
                        xml += "<w:tc>" + (merge.isEmpty ? "" : "<w:tcPr>\(merge)</w:tcPr>")
                        let alignment = cell.align.map { "<w:jc w:val=\"\($0.rawValue)\"/>" } ?? ""
                        try paragraph(cell.runs, properties: "<w:spacing w:after=\"0\"/>" + alignment, heading: nil,
                                      bold: cell.header == true, picture: picture)
                        xml += "</w:tc>"
                        column += colSpan
                    } else {
                        xml += "<w:tc><w:p/></w:tc>"
                        column += 1
                    }
                }
                xml += "</w:tr>"
            }
            xml += "</w:tbl>"
        }

        private mutating func paragraph(
            _ runs: [DocModel.Run], properties: String, heading: Int?, bold: Bool = false,
            picture: (String) throws -> Data?
        ) rethrows {
            xml += "<w:p>" + (properties.isEmpty ? "" : "<w:pPr>\(properties)</w:pPr>")
            for run in runs {
                var content: String
                if run.br == true {
                    content = "<w:r><w:br/></w:r>"
                } else if let source = run.image {
                    if let drawing = try drawing(source, alt: run.alt ?? "", width: run.width, picture: picture) {
                        content = drawing
                    } else {
                        content = textRun("[\(run.alt ?? "")]", run, heading: heading, bold: bold)
                    }
                } else {
                    content = textRun(run.text ?? "", run, heading: heading, bold: bold)
                }
                if let target = run.href, !content.isEmpty {
                    xml += "<w:hyperlink r:id=\"rId\(linkID(target))\">\(content)</w:hyperlink>"
                } else {
                    xml += content
                }
            }
            xml += "</w:p>"
        }

        private mutating func textRun(_ text: String, _ run: DocModel.Run, heading: Int?, bold: Bool) -> String {
            if text.isEmpty { return "" }
            var properties = ""
            if run.href != nil { usesHyperlinkStyle = true; properties += "<w:rStyle w:val=\"Hyperlink\"/>" }
            if run.code == true { properties += DocxWriter.codeFont }
            // A heading's weight comes from its style.
            if heading == nil, bold || run.bold == true { properties += "<w:b/>" }
            if run.italic == true { properties += "<w:i/>" }
            if run.strike == true { properties += "<w:strike/>" }
            if run.underline == true, run.href == nil { properties += "<w:u w:val=\"single\"/>" }
            if let fill = run.highlight.flatMap(DocxWriter.hex) {
                properties += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(fill)\"/>"
            }
            if run.superscript == true { properties += "<w:vertAlign w:val=\"superscript\"/>" }
            var content = "", current = ""
            func flush() {
                if !current.isEmpty { content += "<w:t xml:space=\"preserve\">\(DocxWriter.escape(current))</w:t>"; current = "" }
            }
            for character in text.unicodeScalars {
                switch character {
                case "\t": flush(); content += "<w:tab/>"
                case "\n", "\r": break
                default: if DocxWriter.isXMLChar(character) { current.unicodeScalars.append(character) }
                }
            }
            flush()
            return "<w:r>" + (properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>") + content + "</w:r>"
        }

        private mutating func linkID(_ target: String) -> Int {
            if let id = linkRelationships[target] { return id }
            relationships.append(.init(type: "hyperlink", target: target, external: true))
            let id = relationships.count + DocxWriter.fixedRelationships
            linkRelationships[target] = id
            return id
        }

        private mutating func drawing(
            _ source: String, alt: String, width: Double?, picture: (String) throws -> Data?
        ) rethrows -> String? {
            if pictureRelationships.index(forKey: source) == nil {
                var entry: (id: Int, picture: Picture)?
                if let bytes = try picture(source), let decoded = DocxWriter.decode(bytes) {
                    let name = "image\(media.count + 1).\(decoded.fileExtension)"
                    media.append(.init(name: name, data: decoded.data))
                    relationships.append(.init(type: "image", target: "media/" + name, external: false))
                    entry = (relationships.count + DocxWriter.fixedRelationships, decoded)
                }
                pictureRelationships.updateValue(entry, forKey: source)
            }
            guard let found = pictureRelationships[source], let (id, image) = found else { return nil }
            // The width is whatever the note says: bounded as a Double, before any integer can overflow.
            let wanted = width.flatMap { $0.isFinite ? $0.rounded() : nil } ?? Double(image.width)
            let cx = Int(min(max(wanted, 1) * Double(DocxWriter.emuPerPixel), Double(DocxWriter.maxPictureWidth)))
            let cy = max(Int((Double(cx) * Double(image.height) / Double(image.width)).rounded()), 1)
            drawings += 1
            let number = drawings, description = DocxWriter.escape(alt)
            return "<w:r><w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent cx=\"\(cx)\" cy=\"\(cy)\"/>"
                + "<wp:docPr id=\"\(number)\" name=\"Picture \(number)\" descr=\"\(description)\"/>"
                + "<a:graphic xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\">"
                + "<a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\">"
                + "<pic:pic xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\">"
                + "<pic:nvPicPr><pic:cNvPr id=\"\(number)\" name=\"Picture \(number)\"/><pic:cNvPicPr/></pic:nvPicPr>"
                + "<pic:blipFill><a:blip r:embed=\"rId\(id)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>"
                + "<pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"\(cx)\" cy=\"\(cy)\"/></a:xfrm>"
                + "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>"
        }

        // MARK: Package

        func package() -> Data {
            let types = "application/vnd.openxmlformats-officedocument.wordprocessingml"
            var contentTypes = DocxWriter.header + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
                + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
                + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            for ext in Set(media.map { ($0.name as NSString).pathExtension }).sorted() {
                contentTypes += "<Default Extension=\"\(ext)\" ContentType=\"image/\(ext == "jpg" ? "jpeg" : ext)\"/>"
            }
            for (part, type) in [("document", "document.main"), ("styles", "styles"), ("settings", "settings"), ("numbering", "numbering")] {
                contentTypes += "<Override PartName=\"/word/\(part).xml\" ContentType=\"\(types).\(type)+xml\"/>"
            }
            contentTypes += "</Types>"

            let rootRels = DocxWriter.header + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
                + "<Relationship Id=\"rId1\" Type=\"\(DocxWriter.relNS)/officeDocument\" Target=\"word/document.xml\"/></Relationships>"
            var documentRels = DocxWriter.header + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            for (index, part) in ["styles", "settings", "numbering"].enumerated() {
                documentRels += "<Relationship Id=\"rId\(index + 1)\" Type=\"\(DocxWriter.relNS)/\(part)\" Target=\"\(part).xml\"/>"
            }
            for (index, relationship) in relationships.enumerated() {
                documentRels += "<Relationship Id=\"rId\(index + DocxWriter.fixedRelationships + 1)\" Type=\"\(DocxWriter.relNS)/\(relationship.type)\""
                    + " Target=\"\(DocxWriter.escape(relationship.target))\"" + (relationship.external ? " TargetMode=\"External\"" : "") + "/>"
            }
            documentRels += "</Relationships>"
            let document = DocxWriter.header + "<w:document \(DocxWriter.wordNS) xmlns:r=\"\(DocxWriter.relNS)\""
                + " xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\"><w:body>\(xml)</w:body></w:document>"

            // Mode 15 is Word 2013 and later; without it Word opens the file in Compatibility Mode.
            let settings = DocxWriter.header + "<w:settings \(DocxWriter.wordNS)><w:compat><w:compatSetting w:name=\"compatibilityMode\" "
                + "w:uri=\"http://schemas.microsoft.com/office/word\" w:val=\"15\"/></w:compat></w:settings>"

            var entries: [(name: String, data: Data)] = [
                ("[Content_Types].xml", Data(contentTypes.utf8)),
                ("_rels/.rels", Data(rootRels.utf8)),
                ("word/document.xml", Data(document.utf8)),
                ("word/_rels/document.xml.rels", Data(documentRels.utf8)),
                ("word/styles.xml", Data(styles().utf8)),
                ("word/settings.xml", Data(settings.utf8)),
                ("word/numbering.xml", Data(numbering().utf8)),
            ]
            entries += media.map { ("word/media/" + $0.name, $0.data) }
            return ZipArchive.data(entries: entries)
        }

        private func styles() -> String {
            let sizes = [1: 40, 2: 34, 3: 30, 4: 28, 5: 26, 6: 24]
            let arial = "<w:rFonts w:ascii=\"Arial\" w:hAnsi=\"Arial\" w:cs=\"Arial\"/>"
            var styles = DocxWriter.header + "<w:styles \(DocxWriter.wordNS)><w:docDefaults><w:rPrDefault><w:rPr>\(arial)<w:sz w:val=\"22\"/></w:rPr></w:rPrDefault></w:docDefaults>"
                + "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:pPr><w:spacing w:after=\"120\" w:line=\"264\" w:lineRule=\"auto\"/></w:pPr>"
                + "<w:rPr>\(arial)<w:sz w:val=\"22\"/></w:rPr></w:style>"
            for level in headings.sorted() {
                styles += "<w:style w:type=\"paragraph\" w:styleId=\"Heading\(level)\"><w:name w:val=\"heading \(level)\"/><w:basedOn w:val=\"Normal\"/>"
                    + "<w:next w:val=\"Normal\"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before=\"240\" w:after=\"80\"/><w:outlineLvl w:val=\"\(level - 1)\"/></w:pPr>"
                    + "<w:rPr><w:b/><w:sz w:val=\"\(sizes[level] ?? 24)\"/></w:rPr></w:style>"
            }
            if usesCodeStyle {
                styles += "<w:style w:type=\"paragraph\" w:styleId=\"Code\"><w:name w:val=\"Code\"/><w:basedOn w:val=\"Normal\"/><w:qFormat/>"
                    + "<w:pPr><w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F2F2F2\"/><w:spacing w:before=\"120\" w:line=\"240\" w:lineRule=\"auto\"/></w:pPr>"
                    + "<w:rPr>\(DocxWriter.codeFont)<w:sz w:val=\"20\"/></w:rPr></w:style>"
            }
            if usesHyperlinkStyle {
                styles += "<w:style w:type=\"character\" w:styleId=\"Hyperlink\"><w:name w:val=\"Hyperlink\"/>"
                    + "<w:rPr><w:color w:val=\"0563C1\"/><w:u w:val=\"single\"/></w:rPr></w:style>"
            }
            return styles + "</w:styles>"
        }

        private func numbering() -> String {
            var out = DocxWriter.header + "<w:numbering \(DocxWriter.wordNS)>"
            for (id, ordered) in [(0, false), (1, true)] {
                out += "<w:abstractNum w:abstractNumId=\"\(id)\">"
                for level in 0..<9 {
                    let format = ordered ? ["decimal", "lowerLetter", "lowerRoman"][level % 3] : "bullet"
                    let marker = ordered ? "%\(level + 1)." : ["\u{2022}", "\u{25E6}", "\u{25AA}"][level % 3]
                    out += "<w:lvl w:ilvl=\"\(level)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"\(format)\"/><w:lvlText w:val=\"\(marker)\"/>"
                        + "<w:lvlJc w:val=\"left\"/><w:pPr><w:ind w:left=\"\(360 * (level + 1))\" w:hanging=\"360\"/></w:pPr></w:lvl>"
                }
                out += "</w:abstractNum>"
            }
            out += "<w:num w:numId=\"1\"><w:abstractNumId w:val=\"0\"/></w:num>"
            for (index, number) in numbers.enumerated() {
                out += "<w:num w:numId=\"\(index + 2)\"><w:abstractNumId w:val=\"1\"/><w:lvlOverride w:ilvl=\"\(number.level)\">"
                    + "<w:startOverride w:val=\"\(number.start)\"/></w:lvlOverride></w:num>"
            }
            return out + "</w:numbering>"
        }
    }

    // MARK: - Pictures

    /// PNG, JPEG and GIF go in as they are; anything else ImageIO reads (WebP, HEIC, TIFF) as PNG.
    /// A photo stored sideways (EXIF orientation) is turned first: not every reader honours the tag.
    private static func decode(_ data: Data) -> Picture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let kept: [String: String] = [UTType.png.identifier: "png", UTType.jpeg.identifier: "jpg", UTType.gif.identifier: "gif"]
        let upright = (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1
        if upright, let ext = kept[type as String] { return Picture(data: data, fileExtension: ext, width: width, height: height) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ]
        let jpeg = type as String == UTType.jpeg.identifier
        let out = NSMutableData()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithData(out, (jpeg ? UTType.jpeg : .png).identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Picture(data: out as Data, fileExtension: jpeg ? "jpg" : "png", width: image.width, height: image.height)
    }

    // MARK: - XML

    private static func hex(_ color: String) -> String? {
        let digits = color.dropFirst()
        return color.hasPrefix("#") && digits.count == 6 && digits.allSatisfy(\.isHexDigit) ? digits.uppercased() : nil
    }

    static func escape(_ s: String) -> String {
        var out = ""
        for ch in s.unicodeScalars {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: if isXMLChar(ch) { out.unicodeScalars.append(ch) }
            }
        }
        return out
    }

    /// XML 1.0 `Char` (tab, newline and carriage return are handled by the callers).
    private static func isXMLChar(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x9, 0xA, 0xD, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: true
        default: false
        }
    }
}
