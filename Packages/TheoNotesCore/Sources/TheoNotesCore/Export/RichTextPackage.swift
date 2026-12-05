// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Rich text that keeps its pictures: an RTFD package (`TXT.rtf` plus the picture files), written by the system.
public enum RichTextPackage {
    public struct Picture: Sendable {
        public var filename: String
        public var data: Data

        public init(filename: String, data: Data) {
            self.filename = filename
            self.data = data
        }
    }

    /// `html` with every `<img>` replaced by what `picture` returns for its (unescaped) `src`; an
    /// image it returns nil for stays as `[alt]`. nil when no image has a picture: plain RTF will do.
    ///
    /// The images are taken out before AppKit's or UIKit's HTML importer runs, so it fetches nothing.
    /// That importer is main thread only.
    @MainActor
    public static func wrapper(html: String, picture: (String) throws -> Picture?) throws -> FileWrapper? {
        let tags = try NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: [.caseInsensitive])
        let prepared = NSMutableString(string: html)
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var pictures: [(token: String, picture: Picture)] = []
        let source = html as NSString
        for (index, match) in tags.matches(in: html, range: NSRange(location: 0, length: source.length)).enumerated().reversed() {
            let tag = source.substring(with: match.range)
            if let src = attribute("src", in: tag), let found = try picture(src) {
                let token = "TNPICTURE\(nonce)N\(index)END"
                pictures.append((token, found))
                prepared.replaceCharacters(in: match.range, with: token)
            } else {
                prepared.replaceCharacters(in: match.range, with: "[" + escape(attribute("alt", in: tag) ?? "") + "]")
            }
        }
        guard !pictures.isEmpty else { return nil }
        let text = try NSMutableAttributedString(
            data: Data((prepared as String).utf8),
            options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue],
            documentAttributes: nil)
        for entry in pictures {
            let range = (text.string as NSString).range(of: entry.token)
            guard range.location != NSNotFound else { throw CocoaError(.fileWriteUnknown) }
            let file = FileWrapper(regularFileWithContents: entry.picture.data)
            file.preferredFilename = entry.picture.filename
            var attributes = text.attributes(at: range.location, effectiveRange: nil)
            let attachment = NSTextAttachment()  // UIKit has no `init(fileWrapper:)`
            attachment.fileWrapper = file
            attributes[.attachment] = attachment
            text.replaceCharacters(in: range, with: NSAttributedString(string: "\u{FFFC}", attributes: attributes))
        }
        return try text.fileWrapper(
            from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: "\\s\(name)\\s*=\\s*[\"']([^\"']*)[\"']", options: [.caseInsensitive]),
              let match = expression.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
              let range = Range(match.range(at: 1), in: tag) else { return nil }
        return unescape(String(tag[range]))
    }

    static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
    }
}
