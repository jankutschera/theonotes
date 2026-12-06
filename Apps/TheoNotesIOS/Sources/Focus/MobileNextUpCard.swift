// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore

/// The Next Up card at the top of the note list: the same pick the widgets show. Not Today hides
/// it until midnight.
struct MobileNextUpCard: View {
    let library: MobileLibrary
    let navigation: MobileSceneNavigation
    let candidate: FocusCandidate

    private var content: (symbol: String, title: String, detail: String?) {
        switch candidate {
        case .reminder(let reminder): ("bell", reminder.lineText ?? reminder.title, reminder.lineText == nil ? nil : reminder.title)
        case .todo(let todo): ("square", todo.lineText, todo.title)
        case .capture(let capture): ("tray", capture.title, "Captured, not opened yet")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Next Up").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Not Today", systemImage: "xmark") { library.perform { try library.nextUpNotToday() } }
                    .labelStyle(.iconOnly).foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 28, alignment: .trailing).contentShape(Rectangle())
                    .accessibilityIdentifier("next-up-not-today")
            }
            Button { library.perform { try library.openNextUp(in: navigation) } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: content.symbol).foregroundStyle(Color.accentColor).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(content.title).lineLimit(2)
                        if let detail = content.detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.tint(.primary).accessibilityIdentifier("next-up-open")
            HStack(spacing: 10) {
                if case .todo(let todo) = candidate, !todo.isReadOnly {
                    Button("Done") {
                        Task {
                            do { try await library.nextUpDone(in: navigation) }
                            catch { library.errorMessage = "The to-do could not be checked off. Try again." }
                        }
                    }.accessibilityIdentifier("next-up-done")
                }
                Button("Later") { library.perform { try library.nextUpLater() } }
                    .accessibilityIdentifier("next-up-later")
            }.buttonStyle(.bordered).controlSize(.regular)
        }
        // A list with a selection binding swallows plain row buttons on iPad; styled ones still fire.
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
        .privacySensitive()
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .selectionDisabled()
    }
}
