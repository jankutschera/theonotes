// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

@Suite struct FolderSyncFormatTests {
    let id = "0193b1c2-0000-7000-8000-000000000001"
    let titles: Set<String> = [TitleKey.make("Plan"), TitleKey.make("C#"), TitleKey.make("Issue #12")]

    /// Note text → file → note text is the identity, whatever the text starts with.
    @Test(arguments: [
        "",
        "# Plan\nbody",
        "---\ntags: [a]\n---\n# With front matter",
        "---\n---\n# Empty front matter",
        "---\nnot closed\n# Title",
        "\u{FEFF}# BOM first",
        "---\ntheo-id: someone-else\n---\nbody",
        "# Pics\n![](photo.jpg)\n![](photo%202.jpg)<!-- {\"width\":\"320\"} -->\n![](<my photo.jpg>)\n[doc.pdf](doc.pdf)<!-- {\"embed\":\"true\"} -->",
        "# Links\n[[Plan/Goals]] and [[Plan/Goals|alias]] and [[Plan]] and [[Unknown/Heading]]",
        "# Hashes\n[[C#]] [[C#/Intro]] [[Issue #12]] [[Plan/a/b]] `[[Plan/Code]]`",
        "```\n![](code.jpg)\n[[Plan/Code]]\n```",
        "line\r\nwith CRLF",
    ])
    func noteTextRoundTrips(_ text: String) {
        let file = FolderSyncFormat.fileText(noteText: text, id: id, titles: titles)
        let split = FolderSyncFormat.split(file)
        #expect(split.id == id)
        #expect(FolderSyncFormat.noteText(body: split.body, id: id, titles: titles) == text)
    }

    @Test func fileCarriesTheIdAndObsidianSpellings() {
        let file = FolderSyncFormat.fileText(noteText: "# Plan\n![](photo.jpg)\n[[Plan/Goals]] [[C#/Intro]]", id: id, titles: titles)
        #expect(file == "---\ntheo-id: \(id)\n---\n# Plan\n![](Attachments/\(id)/photo.jpg)\n[[Plan#Goals]] [[C#/Intro]]")
        let withFrontMatter = FolderSyncFormat.fileText(noteText: "---\ntags: [a]\n---\nx", id: id, titles: [])
        #expect(withFrontMatter == "---\ntheo-id: \(id)\ntags: [a]\n---\nx")
    }

    @Test func readsAnIdObsidianMovedOrQuoted() {
        let split = FolderSyncFormat.split("---\ntags: [a]\ntheo-id: \"\(id)\"\n---\nbody")
        #expect(split.id == id)
        #expect(split.body == "---\ntags: [a]\n---\nbody")
        #expect(FolderSyncFormat.split("# No front matter").id == nil)
        #expect(FolderSyncFormat.split("---\ntitle: x\n---\nbody").id == nil)
    }

    @Test func obsidianHeadingLinksComeBackOnlyForKnownTitles() {
        let text = FolderSyncFormat.noteText(body: "[[Plan#Goals]] [[Issue #12]] [[Nobody#There]]", id: nil, titles: titles)
        #expect(text == "[[Plan/Goals]] [[Issue #12]] [[Nobody#There]]")
    }

    @Test func stampingKeepsTheRestOfTheFile() {
        let original = "---\naliases: [x]\n---\nWritten in Obsidian"
        let stamped = FolderSyncFormat.join(body: FolderSyncFormat.split(original).body, id: id)
        #expect(stamped == "---\ntheo-id: \(id)\naliases: [x]\n---\nWritten in Obsidian")
        #expect(FolderSyncFormat.split(stamped).body == original)
    }
}
