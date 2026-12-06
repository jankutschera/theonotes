// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI

struct WhatsNewSheet: View {
    let notes: ReleaseNotes
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
                Text("What\u{2019}s New in \(notes.version)")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(notes.sections.enumerated()), id: \.offset) { _, section in
                        if let heading = section.heading {
                            Text(heading)
                                .font(.headline)
                                .padding(.top, 6)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(Array(section.bullets.enumerated()), id: \.offset) { _, bullet in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\u{2022}").foregroundStyle(.secondary).accessibilityHidden(true)
                                Text(bullet).fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 420)
            HStack {
                Spacer()
                Button("Continue", action: close)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(width: 440)
        .onExitCommand(perform: close)
    }
}

/// Help ▸ What's New.
struct WhatsNewCommands: Commands {
    let app: AppModel?

    var body: some Commands {
        CommandGroup(after: .help) {
            Button(WhatsNew.menuTitle) { app?.showWhatsNew() }
                .disabled(app?.whatsNew?.notes == nil || app?.isLocked == true)
        }
    }
}

extension AppModel {
    /// Opens the sheet again on the frontmost main window, making one when none is open.
    func showWhatsNew() {
        guard !isLocked, let notes = whatsNew?.notes else { return }
        // Not showMainWindow(): with no window it asks for one, and withMainWindow asks again.
        withMainWindow {
            $0.window?.makeKeyAndOrderFront(nil)
            $0.whatsNew = notes
        }
    }
}
