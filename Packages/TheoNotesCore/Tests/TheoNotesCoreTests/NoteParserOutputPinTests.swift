// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation
import Testing
@testable import TheoNotesCore

/// Pins everything the parser derives from seeded random notes, so a speed change cannot alter
/// output. When the dialect changes on purpose, record the new digest from the failure message.
@Suite struct NoteParserOutputPinTests {
    private static let fragments = [
        "word", "don't", "well-known", "3.14", "-", "…", " ", " ", " ", "  ", "\t", "\u{0B}", "\u{1C}",
        "\u{A0}", "\u{2003}", "\u{3000}", "\u{85}", "\u{2028}", "\r", "\r\r", "café", "cafe\u{301}", "\u{301}",
        "日本語", "メモ", "한글", "Ελληνικά", "🎉", "👨‍👩‍👧", "🇫🇮", "½", "Ⅻ", "“q”", "。", "\u{0}", "\u{FEFF}",
        "#tag", "#a/b", "#two words#", "#Ünï", "#2026", "[[Note]]", "[[N/H|al]]", "[x](#a)", "![i](a%20b.png)",
        "[f](f.pdf)<!-- {\"embed\":\"true\"} -->", "<!--", "-->", "`code #no`", "``", "$x$", "$$", "\\*",
        "*b*", "_it_", "~~s~~", "==🟢hi==", "snake_case", "http://e.com/a_(b).", "<mailto:a@b.c>", "|",
        "# ", "## ", "- ", "- [ ] ", "- [x] ", "> ", "1. ", "```", "~~~", "---", "|---|---|",
    ]

    private static func note(_ rng: inout SplitMix64) -> String {
        func pick(_ n: Int) -> Int { Int(rng.next() % UInt64(n)) }
        var text = pick(10) == 0 ? "\u{FEFF}" : ""
        if pick(8) == 0 { text += "---\ncreated: x\r\r\ntags: [#fm]\n---\n" }
        for _ in 0..<pick(25) {
            for _ in 0..<pick(9) {
                text += fragments[pick(fragments.count)]
                if pick(2) == 0 { text += " " }
            }
            text += pick(12) == 0 ? "\r\n" : "\n"
        }
        return text
    }

    @Test func testParserOutputIsUnchanged() throws {
        var rng = SplitMix64(seed: 748)
        var hasher = SHA256()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for _ in 0..<4000 {
            let text = Self.note(&rng)
            hasher.update(data: try encoder.encode(NoteParser.metadata(for: text)))
            hasher.update(data: Data(NoteParser.searchBody(for: text).utf8))
            let stats = NoteStatistics.of(text)
            hasher.update(data: Data("\(stats.words) \(stats.characters) \(stats.paragraphs)\n".utf8))
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        #expect(digest == "12858776bce48ca387e7b6c6901281835b7ddb440277736ddce3e1d70774501a")
    }

    /// `Chars.isSpace` and the word counter must agree with Unicode `White_Space` for every scalar.
    @Test func testIsSpaceMatchesUnicodeWhiteSpace() {
        let different = (0...0x10FFFF).compactMap(Unicode.Scalar.init).filter {
            Chars.isSpace($0) != $0.properties.isWhitespace
        }
        #expect(different.isEmpty)
    }

    /// Import cost (`metadata`) and Info panel cost (`NoteStatistics`) over about 2 MB of notes.
    @Test(.tags(.perf), PerfGate.onlyInPerfPass) func testPerfParsingAndStatisticsOfTwoMegabytes() {
        var rng = SplitMix64(seed: 749)
        var notes: [String] = []
        var bytes = 0
        while bytes < 2_000_000 {
            let note = (0..<8).map { _ in Self.note(&rng) }.joined()
            bytes += note.utf8.count
            notes.append(note)
        }
        var sink = 0
        let clock = ContinuousClock()
        let parse = clock.measure { for note in notes { sink &+= NoteParser.metadata(for: note).tags.count } }
        let count = clock.measure { for note in notes { sink &+= NoteStatistics.of(note).words } }
        print("parser perf: \(notes.count) notes, \(bytes) bytes, metadata \(parse), statistics \(count)")
        #expect(sink > 0)
        #expect(parse < .seconds(20))
        #expect(count < .seconds(40))
    }
}
