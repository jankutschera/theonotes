// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

@Suite struct ToolbarLayoutTests {
    let defaults = ["a", "b", "c", "d"]

    @Test func emptyLayoutIsTheDefaultBar() {
        let layout = ToolbarLayout()
        #expect(layout.shown(defaults: defaults) == defaults)
        #expect(layout.isDefault(defaults: defaults))
    }

    @Test func moveAndHide() {
        var layout = ToolbarLayout()
        layout.move(from: IndexSet(integer: 3), to: 0, defaults: defaults)
        #expect(layout.shown(defaults: defaults) == ["d", "a", "b", "c"])
        layout.move(from: IndexSet(integer: 0), to: 4, defaults: defaults)
        #expect(layout.shown(defaults: defaults) == ["a", "b", "c", "d"])
        #expect(layout.isDefault(defaults: defaults) && layout == ToolbarLayout(), "back at the default clears the choice")
        layout.setShown("b", false, defaults: defaults)
        #expect(layout.shown(defaults: defaults) == ["a", "c", "d"])
        #expect(layout.entries(defaults: defaults).map(\.id) == defaults, "a hidden control keeps its place in the list")
        layout.setShown("b", true, defaults: defaults)
        #expect(layout == ToolbarLayout())
    }

    @Test func lockedControlStaysShown() {
        var layout = ToolbarLayout()
        layout.setShown("a", false, defaults: defaults, locked: ["a"])
        #expect(layout == ToolbarLayout())
    }

    @Test func catalogueChangesAreAbsorbed() {
        var layout = ToolbarLayout()
        layout.move(from: IndexSet(integer: 2), to: 0, defaults: defaults)
        layout.setShown("d", false, defaults: defaults)
        // A later version drops "a" and adds "e": the choice stays, the new control joins at the end.
        let next = ["b", "c", "d", "e"]
        #expect(layout.shown(defaults: next) == ["c", "b", "e"])
    }

    @Test func resetAndCoding() throws {
        var layout = ToolbarLayout()
        layout.setShown("c", false, defaults: defaults)
        let data = try JSONEncoder().encode(layout)
        #expect(try JSONDecoder().decode(ToolbarLayout.self, from: data) == layout)
        #expect(try JSONDecoder().decode(ToolbarLayout.self, from: Data("{}".utf8)) == ToolbarLayout())
        layout.reset()
        #expect(layout.shown(defaults: defaults) == defaults)
    }
}
