// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore

/// The controls the formatting bar can hold, in today's order. The keyboard-dismiss key is not one of them: it always ends the bar.
enum MobileToolbar: String, CaseIterable, Identifiable {
    case format, attach, camera, todo, bullet, link, code
    var id: String { rawValue }

    static let defaultOrder = allCases.map(\.rawValue)
    /// The Formatting menu holds Edit Toolbar and every style, so it cannot be turned off.
    static let locked: Set<String> = [MobileToolbar.format.rawValue]
    static let editTitle = "Edit Toolbar"

    var title: String {
        switch self {
        case .format: "Formatting"
        case .attach: "Attach"
        case .camera: "Take Photo"
        case .todo: "To Do"
        case .bullet: "Bullet List"
        case .link: "Link"
        case .code: "Code Block"
        }
    }

    var symbol: String {
        switch self {
        case .format: "textformat"
        case .attach: "plus.circle"
        case .camera: "camera"
        case .todo: "checklist"
        case .bullet: "list.bullet"
        case .link: "link"
        case .code: "chevron.left.forwardslash.chevron.right"
        }
    }

    /// The controls to draw for a stored layout.
    static func shown(_ layout: ToolbarLayout) -> [MobileToolbar] {
        layout.shown(defaults: defaultOrder, locked: locked).compactMap(MobileToolbar.init(rawValue:))
    }
}

/// Edit Toolbar: choose which controls the formatting bar shows and in what order.
struct MobileToolbarEditor: View {
    @Bindable var library: MobileLibrary
    @Environment(\.dismiss) private var dismiss

    private var entries: [ToolbarLayout.Entry] {
        library.preferences.toolbar.entries(defaults: MobileToolbar.defaultOrder, locked: MobileToolbar.locked)
    }

    private func edit(_ change: (inout ToolbarLayout) -> Void) {
        var next = library.preferences.toolbar
        change(&next)
        library.preferences.toolbar = next
        library.perform { try library.savePreferences() }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(entries) { entry in
                        if let control = MobileToolbar(rawValue: entry.id) { row(control, shown: entry.isShown) }
                    }
                    .onMove { source, destination in
                        edit { $0.move(from: source, to: destination, defaults: MobileToolbar.defaultOrder) }
                    }
                } footer: {
                    Text("Drag to reorder. Turn a control off to hide it from the bar. The keyboard key always stays last.")
                }
                Section {
                    Button("Reset to Default", role: .destructive) { edit { $0.reset() } }
                        .disabled(library.preferences.toolbar.isDefault(defaults: MobileToolbar.defaultOrder))
                        .accessibilityIdentifier("toolbar-reset")
                }
            }
            // The handles stay on: this screen only exists to reorder.
            .environment(\.editMode, .constant(.active))
            .navigationTitle(MobileToolbar.editTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .accessibilityIdentifier("toolbar-editor")
    }

    private func row(_ control: MobileToolbar, shown: Bool) -> some View {
        let locked = MobileToolbar.locked.contains(control.id)
        return Toggle(isOn: Binding(
            get: { shown },
            set: { on in edit { $0.setShown(control.id, on, defaults: MobileToolbar.defaultOrder, locked: MobileToolbar.locked) } }
        )) {
            Label(control.title, systemImage: control.symbol)
        }
        .disabled(locked)
        .accessibilityHint(locked ? "Always shown" : "")
        .accessibilityIdentifier("toolbar-editor-" + control.id)
    }
}
