// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI

/// The export formats as menu rows in three groups (text, documents, picture), so nine rows read as three short lists.
struct MobileExportFormatButtons: View {
    static let groups: [[MobileExportFormat]] = [[.markdown, .textBundle, .plainText], [.html, .pdf, .rtf, .docx, .epub], [.jpeg]]
    let action: (MobileExportFormat) -> Void

    var body: some View {
        ForEach(Self.groups.indices, id: \.self) { index in
            if index > 0 { Divider() }
            ForEach(Self.groups[index], id: \.self) { format in
                Button(format.title) { action(format) }
            }
        }
    }
}
