// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI

/// Title row and buttons for a single-page sheet that opens over the editor. It replaces a
/// `NavigationStack` with plain views: a nested stack in such a sheet caused an AttributeGraph
/// hang on the iPad (device session 2026-11-08, `4906bb8f`; docs/decisions.md).
struct MobileSheetChrome<Leading: View, Trailing: View, Content: View>: View {
    let title: String
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        content.safeAreaInset(edge: .top, spacing: 0) {
            // Equal side columns keep the title centred. When the buttons leave it no room (large Dynamic Type), the
            // title takes its own line under them instead of shrinking to "…".
            // No band of its own; the sheet's background shows through, the buttons are glass
            // capsules as in a navigation bar (a call site gives its confirming button `.glassProminent`).
            ViewThatFits(in: .horizontal) {
                HStack {
                    leading.fixedSize().frame(maxWidth: .infinity, alignment: .leading)
                    titleText.fixedSize()
                    trailing.fixedSize().frame(maxWidth: .infinity, alignment: .trailing)
                }
                VStack(spacing: 8) {
                    HStack {
                        leading.fixedSize()
                        Spacer(minLength: 8)
                        trailing.fixedSize()
                    }
                    titleText.lineLimit(2).multilineTextAlignment(.center)
                }
            }
            .buttonStyle(.glass)
            .padding()
        }
    }

    private var titleText: some View { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
}

/// A sheet's search field in the system look (magnifier, rounded fill), not a flat band.
struct MobileSearchFieldLook: ViewModifier {
    func body(content: Content) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            content
        }
        .padding(.vertical, 9).padding(.horizontal, 12)
        .background(Color(.tertiarySystemFill), in: Capsule())
        .padding(.horizontal).padding(.bottom, 8)
    }
}
