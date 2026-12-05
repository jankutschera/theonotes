// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// How the tag list is ordered. Pinned root tags always come first.
public enum TagSortOrder: String, Codable, Sendable, CaseIterable, Identifiable {
    case name, noteCount

    public var id: Self { self }

    /// `nodes` comes from `LibraryQueries.tagTree`, already ordered by name at every level.
    public func sorted(_ nodes: [TagNode]) -> [TagNode] {
        let ordered = apply(nodes)
        return ordered.filter(\.isPinned) + ordered.filter { !$0.isPinned }
    }

    private func apply(_ nodes: [TagNode]) -> [TagNode] {
        let children = nodes.map { node in
            var node = node
            node.children = apply(node.children)
            return node
        }
        guard self == .noteCount else { return children }
        // The offset keeps equal counts in name order (`sort` makes no stability promise).
        return children.enumerated().sorted {
            $0.element.noteCount != $1.element.noteCount ? $0.element.noteCount > $1.element.noteCount : $0.offset < $1.offset
        }.map(\.element)
    }

    /// Every tag that has child tags: what Expand All opens.
    public static func parentIDs(in nodes: [TagNode]) -> Set<String> {
        nodes.reduce(into: []) { ids, node in
            guard !node.children.isEmpty else { return }
            ids.insert(node.id)
            ids.formUnion(parentIDs(in: node.children))
        }
    }
}

extension SettingKey where Value == TagSortOrder {
    /// The tag list's order. Not in `Settings.Snapshot`.
    public static var tagSortOrder: SettingKey<TagSortOrder> { .init("tagSortOrder", default: .name) }
}
