// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore

/// One line above the editor offering a title for an untitled note. Nothing is written until
/// "Use Title"; the model only exists where the device runs the on-device language model.
struct TitleSuggestionBanner: View {
    let model: TitleSuggestionModel
    @Environment(\.shellPalette) private var palette

    var body: some View {
        if let shown = model.shown {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(palette.secondaryText).accessibilityHidden(true)
                Text("Suggested title: \(shown.title)").lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                Button("Use Title") { model.accept() }
                Button("Dismiss") { model.dismiss() }.buttonStyle(.borderless)
            }
            .font(.callout)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(palette.background)
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityElement(children: .contain)
        }
    }
}
