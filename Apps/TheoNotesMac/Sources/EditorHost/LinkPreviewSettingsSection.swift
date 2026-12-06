// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore

/// Settings ▸ General: the link preview switch (off until turned on) and clearing the cache.
struct LinkPreviewSettingsSection: View {
    private let settings: TheoNotesCore.Settings
    private let previews: LinkPreviews
    @State private var enabled: Bool
    @State private var status: String?

    init(database: AppDatabase) {
        settings = TheoNotesCore.Settings(db: database)
        previews = LinkPreviews(db: database)
        _enabled = State(initialValue: TheoNotesCore.Settings(db: database).loadLinkPreviews)
    }

    var body: some View {
        Section("Link Previews") {
            Toggle(isOn: $enabled) {
                Text(LinkPreviews.toggleTitle)
                Text(LinkPreviews.caption)
            }
            .onChange(of: enabled) { _, on in settings.loadLinkPreviews = on }
            LabeledContent {
                Button(LinkPreviews.clearTitle) { clear() }
            } label: {
                if let status { Text(status).foregroundStyle(.secondary) }
            }
        }
    }

    private func clear() {
        do {
            try previews.clear()
            status = "Link previews cleared."
        } catch {
            status = "Link previews could not be cleared. Try again."
        }
    }
}
