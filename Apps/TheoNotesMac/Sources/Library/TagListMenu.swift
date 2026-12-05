// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore

/// The tag list's order and folding: View ▸ Tag List and the ⋯ menu of the sidebar's Tags header.
enum TagListMenu {
    static let submenu = "Tag List"
    static let expandAll = "Expand All Tags"
    static let collapseAll = "Collapse All Tags"

    static func title(_ order: TagSortOrder) -> String {
        switch order {
        case .name: "Sort Tags by Name"
        case .noteCount: "Sort Tags by Note Count"
        }
    }
}

struct TagListMenuItems: View {
    let settings: SettingsModel
    /// The window whose tag list folds; nil without a main window.
    let model: LibraryModel?

    var body: some View {
        ForEach(TagSortOrder.allCases) { order in
            Toggle(TagListMenu.title(order), isOn: Binding(
                get: { settings.tagSortOrder == order },
                set: { if $0 { settings.setTagSortOrder(order) } }
            ))
        }
        Divider()
        Button(TagListMenu.expandAll) { model?.expandAllTags() }
            .disabled(model?.canExpandTags != true)
        Button(TagListMenu.collapseAll) { model?.collapseAllTags() }
            .disabled(model?.canCollapseTags != true)
    }
}

/// One tag and, folded away, its child tags. `OutlineGroup` offers no way to open or close all of them.
struct TagBranch<Row: View>: View {
    let tag: TagNode
    @Bindable var model: LibraryModel
    let row: (TagNode) -> Row

    var body: some View {
        if tag.children.isEmpty {
            row(tag)
        } else {
            DisclosureGroup(isExpanded: Binding(
                get: { model.expandedTagIDs.contains(tag.id) },
                set: { if $0 { model.expandedTagIDs.insert(tag.id) } else { model.expandedTagIDs.remove(tag.id) } }
            )) {
                ForEach(tag.children) { TagBranch(tag: $0, model: model, row: row) }
            } label: {
                row(tag)
            }
        }
    }
}
