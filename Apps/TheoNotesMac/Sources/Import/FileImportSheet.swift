// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI

/// File ▸ Import Notes… after the open panel: the chosen items, options, progress and the report.
struct FileImportSheet: View {
    @Bindable var model: ImportModel
    let urls: [URL]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.fileImportMode.sheetTitle)
                .font(.headline)
            Text(itemsText)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .truncationMode(.middle)
            if let explanation = model.fileImportMode.explanation {
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle("Keep creation and modification dates", isOn: $model.fileOptions.keepDates)
                let mode = model.fileImportMode
                // The title switches exclude each other only where both are offered.
                let firstLineWins = mode == .files && model.fileOptions.titleFromFirstLine
                if mode.offersFirstLineTitle { Toggle("Use the first line as the title", isOn: $model.fileOptions.titleFromFirstLine) }
                if mode.offersFileNameTitle {
                    Toggle("Use the file name as the title", isOn: $model.fileOptions.titleFromFilename)
                        .disabled(firstLineWins)
                        .help(firstLineWins ? "The first line already sets the title." : "")
                }
                if mode.offersNumberedTags {
                    Toggle("Keep #3rd and #2026-11 as text, not tags", isOn: $model.fileOptions.keepHashNumbersAsText)
                    Text(verbatim: "Kept ones get a backslash in the note, like \\#3rd.").font(.caption).foregroundStyle(.secondary)
                }
                // The Apple Notes export importer has its own text pipeline: it only knows the file name.
                if mode == .appleNotesExport { Text("The first-line title and keeping #3rd as text do not apply to Apple Notes exports.").font(.caption).foregroundStyle(.secondary) }
            }
            .disabled(model.phase != .idle)

            ImportPhaseView(phase: model.phase)

            ImportSheetButtons(model: model, startTitle: "Import", canStart: !urls.isEmpty) {
                model.startFileImport()
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private var itemsText: String {
        let names = urls.prefix(3).map(\.lastPathComponent)
        let more = urls.count > 3 ? " and \(urls.count - 3) more" : ""
        return "From: " + names.joined(separator: ", ") + more
    }
}
