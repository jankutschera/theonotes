// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI

extension WhatsNew {
    /// The What's New state of an iPhone or iPad launch of the app's own library, nil without notes for this version.
    /// `--whats-new-update` (debug UI tests) behaves like an update from an older version.
    static func forLaunch(isNewLibrary: Bool, defaults: UserDefaults = .standard, bundle: Bundle = .main,
                          arguments: [String] = ProcessInfo.processInfo.arguments) -> WhatsNew? {
        guard let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String else { return nil }
        var fresh = isNewLibrary
        #if DEBUG
        if arguments.contains("--whats-new-update") { defaults.set("0.0.1", forKey: lastVersionKey); fresh = false }
        #endif
        return WhatsNew(version: version, notes: ReleaseNotes.bundled(version: version, bundle: bundle), isNewLibrary: fresh, defaults: defaults)
    }
}

/// The notes of one version: a `## ` heading is a section, each `- ` line a row. Used by the sheet after an update and
/// by Settings ▸ What's New.
struct MobileWhatsNewList: View {
    let notes: ReleaseNotes

    /// The notes' Mac-only section means nothing on an iPhone or iPad.
    static func sections(of notes: ReleaseNotes) -> [ReleaseNotes.Section] { notes.sections.filter { $0.heading != "On Mac" } }

    var body: some View {
        List {
            ForEach(Array(Self.sections(of: notes).enumerated()), id: \.offset) { _, section in
                Section {
                    ForEach(Array(section.bullets.enumerated()), id: \.offset) { _, bullet in
                        Text(bullet).fixedSize(horizontal: false, vertical: true)
                    }
                } header: { if let heading = section.heading { Text(heading) } }
            }
        }
        .accessibilityIdentifier("whats-new-list")
    }
}

/// Shown once at the first launch after an update.
struct MobileWhatsNewSheet: View {
    let notes: ReleaseNotes
    let close: () -> Void

    var body: some View {
        NavigationStack {
            MobileWhatsNewList(notes: notes)
                .navigationTitle("What\u{2019}s New in \(notes.version)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button { close() } label: { MobileProminentLabel("Done") }
                            .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                            .accessibilityIdentifier("whats-new-done")
                    }
                }
        }
        .accessibilityIdentifier("whats-new-sheet")
    }
}
