// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore

/// The actions of one table cell, grouped: too many for a dialog, which scrolled them off an iPhone.
struct MobileTableCellSheet: View {
    let request: TableMenuRequest
    let editable: Bool
    let copyable: Bool
    let command: (EditorCommandName, [String: String]) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Align Column") {
                    HStack {
                        ForEach(TableAlignment.allCases, id: \.self) { alignment in
                            // Choosing the marked one removes the alignment.
                            let current = request.alignment == alignment
                            Button { command(.tableAlignColumn, ["alignment": alignment.rawValue]) } label: {
                                Image(systemName: "text.align\(alignment.rawValue)")
                                    .frame(maxWidth: .infinity, minHeight: 32)
                                    .foregroundStyle(current ? Color(uiColor: .systemBackground) : Color.accentColor)
                                    .background(current ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Align Column " + alignment.rawValue.capitalized)
                            .accessibilityAddTraits(current ? .isSelected : [])
                        }
                    }.disabled(!editable)
                }
                Section("Row") {
                    entry("Add Row Above", .tableAddRow, ["position": "before"], enabled: request.row > 0)
                    entry("Add Row Below", .tableAddRow)
                    entry("Move Row Up", .tableMoveRow, ["direction": "up"], enabled: request.row > 0)
                    entry("Move Row Down", .tableMoveRow, ["direction": "down"], enabled: request.row + 1 < request.rows)
                    entry("Delete Row", .tableDeleteRow, role: .destructive)
                }
                Section("Column") {
                    entry("Add Column Before", .tableAddColumn, ["position": "before"])
                    entry("Add Column After", .tableAddColumn)
                    entry("Move Column Left", .tableMoveColumn, ["direction": "left"], enabled: request.column > 0)
                    entry("Move Column Right", .tableMoveColumn, ["direction": "right"], enabled: request.column + 1 < request.columns)
                    entry("Delete Column", .tableDeleteColumn, role: .destructive)
                }
                Section {
                    ForEach(MobileLibraryView.tableCopyFormats, id: \.format) { copy in
                        Button(copy.label) { command(.copyTable, ["format": copy.format]) }.disabled(!copyable)
                    }
                }
            }
            .navigationTitle("Table Cell")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) } }
        }
    }

    private func entry(_ title: String, _ name: EditorCommandName, _ extra: [String: String] = [:],
                       enabled: Bool = true, role: ButtonRole? = nil) -> some View {
        Button(title, role: role) { command(name, extra) }.disabled(!editable || !enabled)
    }
}
