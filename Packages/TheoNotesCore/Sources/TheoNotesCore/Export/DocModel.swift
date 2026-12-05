// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// A rendered note without a platform's text system: what the export page's `docModel`
/// (`web/editor/src/export/doc-model.ts`) returns and `DocxWriter` writes. Both sides are checked
/// against `Fixtures/export/doc-model.json`.
public struct DocModel: Codable, Equatable, Sendable {
    public struct Run: Codable, Equatable, Sendable {
        public var text: String?
        public var br: Bool?
        /// An image's `src` as the page has it; `DocxWriter` asks the host for its bytes.
        public var image: String?
        public var alt: String?
        /// The width the note gives the image, in points.
        public var width: Double?
        public var bold: Bool?
        public var italic: Bool?
        public var underline: Bool?
        public var strike: Bool?
        public var code: Bool?
        public var superscript: Bool?
        /// Background `#rrggbb`.
        public var highlight: String?
        public var href: String?

        public init(text: String? = nil, br: Bool? = nil, image: String? = nil, alt: String? = nil) {
            self.text = text; self.br = br; self.image = image; self.alt = alt
        }
    }

    public struct List: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case bullet, ordered, task }
        /// The same for the items of one list.
        public var id: Int
        public var level: Int
        public var kind: Kind
        public var start: Int?
        /// A further block of an item: indented, without a marker.
        public var continued: Bool?
    }

    public struct Cell: Codable, Equatable, Sendable {
        public enum Alignment: String, Codable, Sendable { case left, center, right }
        public var runs: [Run]
        public var header: Bool?
        public var align: Alignment?
        public var colSpan: Int?
        public var rowSpan: Int?

        public init(runs: [Run], colSpan: Int? = nil, rowSpan: Int? = nil) {
            self.runs = runs; self.colSpan = colSpan; self.rowSpan = rowSpan
        }
    }

    public struct Block: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case paragraph, code, table, rule }
        public var kind: Kind
        public var heading: Int?
        public var quote: Int?
        public var list: List?
        public var runs: [Run]?
        public var text: String?
        public var rows: [[Cell]]?

        public init(kind: Kind, runs: [Run]? = nil, rows: [[Cell]]? = nil) {
            self.kind = kind; self.runs = runs; self.rows = rows
        }
    }

    public var blocks: [Block]

    public init(blocks: [Block]) { self.blocks = blocks }
}
