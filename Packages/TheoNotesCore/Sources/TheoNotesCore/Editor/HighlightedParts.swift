// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

/// The highlighted (`==text==`) parts of a note, for Copy As ▸ Highlighted Parts Only: each part
/// without its markup and colour marker, in reading order. Code, math and front matter are skipped.
public enum HighlightedParts {
    // shortcut: a highlight that wraps over a line break is not found; pair across a paragraph's
    // lines when someone writes one.
    public static func of(_ markdown: String) -> [String] {
        let lines = NoteParser.splitLines(markdown)
        var parts: [String] = []
        var fence: NoteParser.Fence?
        var inMath = false
        for line in lines[(NoteParser.frontMatterEnd(lines) ?? 0)...] {
            if let open = fence {
                switch open.classify(line) {
                case .content: continue
                case .close: fence = nil; continue
                case .ended: fence = nil
                }
            }
            if NoteParser.isMathFence(line) { inMath.toggle(); continue }
            if inMath { continue }
            if let open = NoteParser.Fence.open(line) { fence = open; continue }
            parts += highlights(in: line)
        }
        return parts
    }

    private static func highlights(in s: [Unicode.Scalar]) -> [String] {
        let scan = InlineScanner.scan(s, startsInComment: false, commentMayContinue: false)
        let tags = TagScanner.find(in: s, mask: scan.mask, tableRow: false)
        // `==` runs of exactly two outside code, links' destinations and the like.
        func isDelimiter(_ i: Int) -> Bool {
            i + 1 < s.count && s[i] == "=" && s[i + 1] == "=" && !scan.mask[i] && !scan.mask[i + 1]
                && (i == 0 || s[i - 1] != "=") && (i + 2 >= s.count || s[i + 2] != "=")
        }
        var found: [String] = []
        var start: Int?
        var i = 0
        while i < s.count {
            guard isDelimiter(i) else { i += 1; continue }
            if let open = start, !Chars.isSpace(s[i - 1]) {
                var from = open
                if from < i, InlineStripper.highlightColors.contains(s[from].value) {
                    from += 1
                    if from < i, s[from] == "\u{FE0F}" { from += 1 }
                }
                let text = InlineStripper.strip(s, range: from..<i, scan: scan, tags: tags, tableRow: false, mode: .title)
                    .trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { found.append(text) }
                start = nil
            } else if i + 2 < s.count, !Chars.isSpace(s[i + 2]) {
                start = i + 2
            }
            i += 2
        }
        return found
    }
}
