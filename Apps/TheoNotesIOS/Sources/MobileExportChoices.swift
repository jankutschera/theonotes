// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore

/// The choices of an export, shown at the end of every export menu. "Include Attachments" applies to Markdown,
/// TextBundle and Rich Text (pictures make an RTFD package), "Images Inside File" to Markdown and TextBundle; an HTML
/// export always carries its pictures. The PDF theme applies to PDF, JPG and Print. The list's export menu also shows
/// the note link switch here, and menus that export several notes the merge switch (B1).
struct MobileExportChoices: View {
    @Bindable var library: MobileLibrary
    var showsNoteLinks = false
    var showsMerge = false
    static let mergeKey = "export.mergeIntoOneFile"
    @AppStorage(Self.mergeKey) private var merge = false
    @AppStorage(MobilePDFTheme.key) private var pdfTheme = ""
    var body: some View {
        Divider()
        if showsNoteLinks {
            Toggle("Note Links in HTML", isOn: $library.preferences.relativeWikiLinksOnExport)
        }
        if showsMerge {
            Toggle("Merge into One File", isOn: $merge)
        }
        Toggle("Include Attachments", isOn: $library.preferences.exportIncludeAttachments)
        Toggle("Images Inside File", isOn: $library.preferences.exportEmbedImages)
            .disabled(!library.preferences.exportIncludeAttachments)
        Picker(selection: $pdfTheme) {
            Text("Same as App").tag("")
            Divider()
            ForEach(ThemeCatalog.themes(.light) + ThemeCatalog.themes(.dark)) { Text($0.name).tag($0.id) }
        } label: {
            Text("PDF and JPG Theme")
            Text(ThemeCatalog.theme(id: pdfTheme)?.name ?? "Same as App")
        }
        .pickerStyle(.menu)
    }
}
