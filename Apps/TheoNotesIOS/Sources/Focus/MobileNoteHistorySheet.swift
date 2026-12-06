// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore
import UIKit

/// Note Actions ▸ History: the earlier versions of this note recorded on this device, with a
/// preview and Restore. One page that swaps its content; a navigation stack in such a sheet hung
/// the iPad (see `MobileSheetChrome`).
struct MobileNoteHistorySheet: View {
    let library: MobileLibrary
    let noteID: String
    let navigation: MobileSceneNavigation
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [NoteSnapshot] = []
    @State private var shown: Shown?
    @State private var confirming = false
    @State private var restoring = false
    @State private var error: String?

    private struct Shown { let version: NoteSnapshot; let text: String }

    static var emptyText: String {
        "A version is saved when you leave a note and after a pause in typing. Versions stay on this \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")."
    }

    private static func date(_ version: NoteSnapshot) -> String { version.takenAt.formatted(date: .abbreviated, time: .shortened) }

    var body: some View {
        MobileSheetChrome(title: shown == nil ? "History" : "Version", leading: {
            if shown != nil {
                Button("Back", systemImage: "chevron.backward") { shown = nil; error = nil }.labelStyle(.iconOnly)
                    .accessibilityIdentifier("history-back")
            } else { Spacer() }
        }, trailing: {
            if shown != nil {
                Button { confirming = true } label: { MobileProminentLabel("Restore") }
                    .buttonStyle(.glassProminent).disabled(restoring || !library.canRestoreVersion(of: noteID))
                    .accessibilityIdentifier("restore-version")
            } else {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }) {
            if let shown { preview(shown) } else { list }
        }
        .confirmationDialog("Restore this version?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Restore Version") { restore() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The current text is kept in the history.")
        }
        .onAppear { reload() }
        // The vault closed: nothing of a locked note stays on screen.
        .onChange(of: library.privateAccess == nil) { _, _ in
            if (try? library.store.note(id: noteID))?.isLocked == true { shown = nil; versions = []; dismiss() }
        }
    }

    @ViewBuilder private var list: some View {
        if versions.isEmpty {
            ContentUnavailableView("No Earlier Versions", systemImage: "clock.arrow.circlepath", description: Text(error ?? Self.emptyText))
        } else {
            List {
                Section {
                    ForEach(versions, id: \.id) { version in
                        Button { open(version) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Self.date(version))
                                if let preview = version.preview, !preview.isEmpty {
                                    Text(preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.borderless).tint(.primary).accessibilityIdentifier("history-version")
                    }
                } footer: { Text(error ?? Self.emptyText) }
            }.privacySensitive()
        }
    }

    private func preview(_ shown: Shown) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(Self.date(shown.version)).font(.subheadline).foregroundStyle(.secondary)
                if let error { Text(error).font(.callout).foregroundStyle(.red) }
                Text(shown.text).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .accessibilityIdentifier("history-text")
            }.frame(maxWidth: .infinity, alignment: .leading).padding()
        }.privacySensitive()
    }

    private func reload() {
        do { versions = try library.history(of: noteID) }
        catch { self.error = "The history could not be read." }
    }

    private func open(_ version: NoteSnapshot) {
        do { shown = Shown(version: version, text: try library.historyText(version.id, of: noteID)); error = nil }
        catch { self.error = "That version could not be opened."; reload() }
    }

    private func restore() {
        guard let version = shown?.version else { return }
        restoring = true
        Task {
            do { try await library.restoreVersion(version.id, of: noteID, in: navigation); dismiss() }
            catch {
                self.error = "The note is still saving or changed meanwhile. Try again."
                restoring = false
            }
        }
    }
}
