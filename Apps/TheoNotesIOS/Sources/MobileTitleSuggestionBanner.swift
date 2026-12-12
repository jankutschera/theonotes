// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore

/// One line above the editor offering a title for an untitled note. Nothing is written until
/// "Use"; it never appears where the device does not run the on-device language model.
struct MobileTitleSuggestionBanner: View {
    let model: TitleSuggestionModel

    var body: some View {
        if let shown = model.shown {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(shown.title).font(.callout).lineLimit(1).truncationMode(.tail)
                    .accessibilityLabel("Suggested title: \(shown.title)")
                Spacer(minLength: 8)
                Button("Use") { model.accept() }.buttonStyle(.bordered).controlSize(.small)
                Button { model.dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).accessibilityLabel("Dismiss suggested title")
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
    }
}
