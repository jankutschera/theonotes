// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI

/// The line at the top of the main window when a newer version of the app wrote the library. It has
/// no close button: it goes away with the update.
struct NewerVersionNotice: View {
    static let message = "A newer version of Theo Notes has saved your notes. Update to keep everything working."

    /// Nil in a build without in-app updates (built from source): the line stands without a button.
    let updates: UpdatesController?

    @Environment(\.shellPalette) private var palette

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle")
                .foregroundStyle(palette.accent)
                .accessibilityHidden(true)
            Text(Self.message)
                .font(.callout)
                .foregroundStyle(palette.selectionText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let updates, updates.isAvailable {
                Button(UpdateCommands.title) { updates.checkForUpdates() }
                    .disabled(!updates.canCheckForUpdates)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background {
            // The banner colours of the note list: the selection tint over the background, opaque.
            ZStack {
                palette.background
                palette.selection
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(palette.separator).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// Stacked above the content, not laid over it: a top safe area inset does not move the columns
    /// of a split view, so the line covered the sidebar and the search field. `shown` is fixed for
    /// a launch, so the content keeps its identity.
    @ViewBuilder
    func newerVersionNotice(_ shown: Bool, updates: UpdatesController?) -> some View {
        if shown {
            VStack(spacing: 0) {
                NewerVersionNotice(updates: updates)
                self
            }
        } else {
            self
        }
    }
}
