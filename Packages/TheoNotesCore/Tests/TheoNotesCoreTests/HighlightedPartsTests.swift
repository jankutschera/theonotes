// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Testing
@testable import TheoNotesCore

@Suite struct HighlightedPartsTests {
    @Test func partsComeInReadingOrderWithoutMarkup() {
        let note = "# Title ==one==\n\ntext ==🟢two **bold**== and ==three==\n- [ ] ==[four](https://example.com)=="
        #expect(HighlightedParts.of(note) == ["one", "two bold", "three", "four"])
    }

    @Test func codeMathFrontMatterAndStraysAreSkipped() {
        let note = "---\nkey: ==a==\n---\n`==b==`\n```\n==c==\n```\n$$\n==d==\n$$\na == b == c\n=== e ===\n==open"
        #expect(HighlightedParts.of(note) == [])
        #expect(HighlightedParts.of("`x` ==y `==` z==") == ["y == z"])
    }
}
