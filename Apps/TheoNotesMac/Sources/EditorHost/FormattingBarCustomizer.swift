// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore

/// Choose which controls the formatting bar shows and in what order. A control that is off stays in More.
struct FormattingBarCustomizer: View {
    @AppStorage(FormattingBar.layoutKey) private var layoutJSON = ""
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric private var rowHeight: CGFloat = 28

    private var layout: ToolbarLayout { FormattingBar.layout(from: layoutJSON) }
    private var entries: [ToolbarLayout.Entry] { layout.entries(defaults: FormattingBar.defaultOrder) }

    private func control(_ id: String) -> FormattingBar.Control? { FormattingBar.controls.first { $0.id == id } }

    private func edit(_ change: (inout ToolbarLayout) -> Void) {
        var next = layout
        change(&next)
        layoutJSON = FormattingBar.json(for: next)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Customize Formatting Bar").font(.headline)
            Text("Drag to reorder. Controls that are off stay in the More menu.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if let control = control(entry.id) { row(control, entry: entry, index: index) }
                }
                .onMove { source, destination in
                    edit { $0.move(from: source, to: destination, defaults: FormattingBar.defaultOrder) }
                }
            }
            .frame(minHeight: 9 * rowHeight + 20)
            .accessibilityLabel("Formatting bar controls")
            HStack {
                Button("Restore Default") { edit { $0.reset() } }
                    .disabled(layout.isDefault(defaults: FormattingBar.defaultOrder))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 340)
    }

    private func row(_ control: FormattingBar.Control, entry: ToolbarLayout.Entry, index: Int) -> some View {
        let last = entries.count - 1
        return Toggle(isOn: Binding(
            get: { entry.isShown },
            set: { on in edit { $0.setShown(control.id, on, defaults: FormattingBar.defaultOrder) } }
        )) {
            HStack(spacing: 8) {
                Group {
                    if let symbol = control.symbol { Image(systemName: symbol) } else { Text("H").fontWeight(.semibold) }
                }
                .frame(width: 22).accessibilityHidden(true)
                Text(control.title)
            }
        }
        .toggleStyle(.checkbox)
        .frame(minHeight: rowHeight)
        // The same reorder without dragging, for VoiceOver and Switch Control.
        .accessibilityAction(named: "Move Up") {
            if index > 0 { edit { $0.move(from: IndexSet(integer: index), to: index - 1, defaults: FormattingBar.defaultOrder) } }
        }
        .accessibilityAction(named: "Move Down") {
            if index < last { edit { $0.move(from: IndexSet(integer: index), to: index + 2, defaults: FormattingBar.defaultOrder) } }
        }
    }
}

/// Settings ▸ Editor: a button that opens the same sheet.
struct FormattingBarSettingsRow: View {
    @State private var customizing = false
    var body: some View {
        Button(FormattingBar.customizeTitle) { customizing = true }
            .sheet(isPresented: $customizing) { FormattingBarCustomizer() }
    }
}
