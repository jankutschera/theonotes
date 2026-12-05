// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Testing
@testable import TheoNotesCore

@Suite struct TagOrderTests {
    private func node(_ path: String, _ count: Int, pinned: Bool = false, _ children: [TagNode] = []) -> TagNode {
        TagNode(
            id: path, path: path, name: String(path.split(separator: "/").last ?? ""), noteCount: count,
            isPinned: pinned, iconName: nil, children: children)
    }

    private var tree: [TagNode] {
        [node("alpha", 1, [node("alpha/a", 1), node("alpha/b", 5)]), node("beta", 9), node("gamma", 9), node("zed", 2, pinned: true)]
    }

    @Test func byNameKeepsTheQueryOrderWithPinnedRootsFirst() {
        #expect(TagSortOrder.name.sorted(tree).map(\.path) == ["zed", "alpha", "beta", "gamma"])
        #expect(TagSortOrder.name.sorted(tree)[1].children.map(\.path) == ["alpha/a", "alpha/b"])
    }

    @Test func byCountIsDescendingAtEveryLevelAndTiesKeepNameOrder() {
        let sorted = TagSortOrder.noteCount.sorted(tree)
        #expect(sorted.map(\.path) == ["zed", "beta", "gamma", "alpha"])
        #expect(sorted[3].children.map(\.path) == ["alpha/b", "alpha/a"])
    }

    @Test func parentPathsAreEveryTagWithChildren() {
        let nested = [node("a", 1, [node("a/b", 1, [node("a/b/c", 1)])]), node("d", 1)]
        #expect(TagSortOrder.parentIDs(in: nested) == ["a", "a/b"])
    }

    @Test func theSettingDefaultsToNameAndRoundTrips() throws {
        let database = try AppDatabase.inMemory()
        let settings = Settings(db: database)
        #expect(try settings.value(.tagSortOrder) == .name)
        try settings.set(.tagSortOrder, to: .noteCount)
        #expect(try settings.value(.tagSortOrder) == .noteCount)
    }
}
