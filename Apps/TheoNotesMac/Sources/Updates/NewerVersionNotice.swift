// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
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

extension NSWindow {
    static let newerVersionNoticeID = NSUserInterfaceItemIdentifier("newerVersionNotice")

    /// Shows the line as part of the title bar, under the toolbar, so AppKit moves every column of
    /// the split view down itself. Laid over or stacked on the split view it broke their layout.
    func showNewerVersionNotice(updates: UpdatesController?, appearance: AppearanceController) {
        guard !titlebarAccessoryViewControllers.contains(where: { $0.identifier == Self.newerVersionNoticeID }) else { return }
        let bar = NSTitlebarAccessoryViewController()
        bar.identifier = Self.newerVersionNoticeID
        bar.layoutAttribute = .bottom
        let line = NSHostingView(rootView: NewerVersionNotice(updates: updates).shellPalette(from: appearance))
        line.frame.size = line.fittingSize
        bar.view = line
        addTitlebarAccessoryViewController(bar)
    }
}
