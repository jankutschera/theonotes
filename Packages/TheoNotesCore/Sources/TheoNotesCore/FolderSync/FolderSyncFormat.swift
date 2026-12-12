// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation

/// The text of a synced file and back (docs/roadmap/obsidian-folder-sync.md). For a fixed title set,
/// `noteText(split(fileText(t, id)).body, id)` is `t` byte for byte; the only exception is a
/// `[[Title#Heading]]` typed in Theo Notes, which comes back as `[[Title/Heading]]`.
public enum FolderSyncFormat {
    static let idKey = "theo-id"
    /// Top-level folder of the copied attachments, `Attachments/<note id>/<file>`.
    public static let attachmentsFolder = "Attachments"

    /// The file for a note: its id in front matter, attachment links into `Attachments/<id>/`, heading
    /// links as Obsidian writes them. `titles` holds `TitleKey`s of the synced notes.
    static func fileText(noteText: String, id: String, titles: Set<String>) -> String {
        join(body: obsidianLinks(attachmentsOut(noteText, id: id), titles: titles), id: id)
    }

    /// The note text of a file's body (`split`), for the note `id` (nil: a new note).
    static func noteText(body: String, id: String?, titles: Set<String>) -> String {
        let text = theoLinks(body, titles: titles)
        guard let id else { return text }
        return text
            .replacingOccurrences(of: "](<" + attachmentsFolder + "/" + id + "/", with: "](<")
            .replacingOccurrences(of: "](" + attachmentsFolder + "/" + id + "/", with: "](")
    }

    // MARK: Front matter

    /// Puts `theo-id` first in the text's front matter, or in a block of its own when the text has
    /// none (or an empty one, which `split` could not tell apart from ours).
    static func join(body: String, id: String) -> String {
        var lines = body.components(separatedBy: "\n")
        if let end = frontMatterEnd(lines), end > 2 {
            lines.insert(idKey + ": " + id, at: 1)
            return lines.joined(separator: "\n")
        }
        return "---\n" + idKey + ": " + id + "\n---\n" + body
    }

    /// The id in a file's front matter and the file without it: the `theo-id` line goes, and the
    /// block too when nothing else is left in it.
    static func split(_ file: String) -> (id: String?, body: String) {
        var lines = file.components(separatedBy: "\n")
        guard let end = frontMatterEnd(lines),
              let index = (1..<(end - 1)).first(where: { idValue(lines[$0]) != nil })
        else { return (nil, file) }
        let id = idValue(lines[index])
        lines.remove(at: index)
        if end - 1 == 2 { lines.removeFirst(2) }
        return (id, lines.joined(separator: "\n"))
    }

    /// The line index after the closing `---`, as `NoteParser.frontMatterEnd` reads it.
    private static func frontMatterEnd(_ lines: [String]) -> Int? {
        guard lines.first.map(isFence) == true else { return nil }
        return lines.indices.dropFirst().first { isFence(lines[$0]) }.map { $0 + 1 }
    }

    private static func isFence(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespacesAndNewlines) == "---" }

    private static func idValue(_ line: String) -> String? {
        guard line.hasPrefix(idKey + ":") else { return nil }
        let value = line.dropFirst(idKey.count + 1).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(["\"", "'"]))
        return value.isEmpty ? nil : value
    }

    // MARK: Links

    /// `![](photo.jpg)` → `![](Attachments/<id>/photo.jpg)`, for every link the indexer counts as an
    /// attachment (never in code).
    private static func attachmentsOut(_ text: String, id: String) -> String {
        let occurrences = NoteParser.attachmentOccurrences(in: text)
        guard !occurrences.isEmpty else { return text }
        let prefix = Array((attachmentsFolder + "/" + id + "/").unicodeScalars)
        return editingLines(text) { lines in
            for occurrence in occurrences.sorted(by: { ($0.line, $0.range.lowerBound) > ($1.line, $1.range.lowerBound) }) {
                let at = occurrence.range.lowerBound + bom(lines, occurrence.line)
                lines[occurrence.line].insert(contentsOf: prefix, at: at)
            }
        }
    }

    /// `[[Title/Heading]]` → `[[Title#Heading]]` where the way back (`theoLinks`) restores it.
    private static func obsidianLinks(_ text: String, titles: Set<String>) -> String {
        let edits = NoteParser.wikiLinkOccurrences(in: text).compactMap { occurrence -> (line: Int, at: Int)? in
            guard let heading = occurrence.link.headingRange, let name = occurrence.link.ref.heading,
                  isHeadingLink(target: occurrence.link.ref.target, heading: name, titles: titles)
            else { return nil }
            return (occurrence.line, heading.lowerBound - 1)
        }
        return replacing(edits, in: text, from: "/", to: "#")
    }

    /// `[[Title#Heading]]` → `[[Title/Heading]]` when `Title` is a note and `Title#Heading` is not.
    private static func theoLinks(_ text: String, titles: Set<String>) -> String {
        let lines = text.components(separatedBy: "\n").map { Array($0.unicodeScalars) }
        let edits = NoteParser.wikiLinkOccurrences(in: text).compactMap { occurrence -> (line: Int, at: Int)? in
            let link = occurrence.link
            guard link.headingRange == nil, let hash = link.ref.target.firstIndex(of: "#") else { return nil }
            let target = String(link.ref.target[..<hash]), heading = String(link.ref.target[link.ref.target.index(after: hash)...])
            guard isHeadingLink(target: target, heading: heading, titles: titles) else { return nil }
            let offset = bom(lines, occurrence.line)
            let line = lines[occurrence.line]
            guard let at = link.targetRange.first(where: { $0 + offset < line.count && line[$0 + offset] == "#" }) else { return nil }
            return (occurrence.line, at)
        }
        return replacing(edits, in: text, from: "#", to: "/")
    }

    private static func isHeadingLink(target: String, heading: String, titles: Set<String>) -> Bool {
        !target.isEmpty && !heading.isEmpty && !target.contains("#") && !heading.contains("/")
            && titles.contains(TitleKey.make(target)) && !titles.contains(TitleKey.make(target + "#" + heading))
    }

    private static func replacing(_ edits: [(line: Int, at: Int)], in text: String, from: Unicode.Scalar, to: Unicode.Scalar) -> String {
        guard !edits.isEmpty else { return text }
        return editingLines(text) { lines in
            for edit in edits {
                let at = edit.at + bom(lines, edit.line)
                if at < lines[edit.line].count, lines[edit.line][at] == from { lines[edit.line][at] = to }
            }
        }
    }

    /// Parser offsets on line 0 do not count a leading BOM.
    private static func bom(_ lines: [[Unicode.Scalar]], _ line: Int) -> Int {
        line == 0 && lines[0].first == "\u{FEFF}" ? 1 : 0
    }

    private static func editingLines(_ text: String, _ edit: (inout [[Unicode.Scalar]]) -> Void) -> String {
        var lines = text.components(separatedBy: "\n").map { Array($0.unicodeScalars) }
        edit(&lines)
        return lines.map { String(String.UnicodeScalarView($0)) }.joined(separator: "\n")
    }

    // MARK: Hashes

    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func hash(_ text: String) -> String { hash(Data(text.utf8)) }
}
