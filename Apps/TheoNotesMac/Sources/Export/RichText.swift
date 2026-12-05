// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import Foundation

/// Rich text for RTF export: the renderer's `richText` fragment (inline styles, no
/// classes, images as `[filename]`, or as `<img>` for `RichTextPackage`) becomes an attributed
/// string and then RTF data.
///
/// AppKit's HTML importer is WebKit-backed and documented as main thread only
/// (`NSAttributedString.init(data:options:documentAttributes:)`), hence `@MainActor`. A fragment
/// reaching it here has no `<img>`, so the importer has nothing to fetch.
enum RichText {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case notHTML
        case rtfFailed

        var description: String {
            switch self {
            case .notHTML: "the note could not be converted to rich text"
            case .rtfFailed: "the rich text could not be written as RTF"
            }
        }
    }

    static func document(_ fragment: String) -> String {
        "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>\(fragment)</body></html>"
    }

    @MainActor
    static func attributed(fromFragment html: String) throws -> NSAttributedString {
        let document = Self.document(html)
        do {
            return try NSAttributedString(
                data: Data(document.utf8),
                options: [
                    .documentType: NSAttributedString.DocumentType.html,
                    .characterEncoding: String.Encoding.utf8.rawValue,
                ],
                documentAttributes: nil)
        } catch {
            throw Failure.notHTML
        }
    }

    @MainActor
    static func rtfData(fromFragment html: String) throws -> Data {
        let text = try attributed(fromFragment: html)
        do {
            return try text.data(
                from: NSRange(location: 0, length: text.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        } catch {
            throw Failure.rtfFailed
        }
    }

    /// Word (DOCX) from the same attributed string, through our own writer.
    @MainActor
    static func docxData(fromFragment html: String) throws -> Data {
        DocxWriter.data(from: try attributed(fromFragment: html))
    }
}
