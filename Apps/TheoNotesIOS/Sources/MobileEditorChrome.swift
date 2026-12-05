// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore

/// One formatting-bar cell: a symbol centred in an equal share of the bar's width. The cell is 44 points wide where
/// there is room and gives way below that (an iPad window under 360 points), so no cell is cut off.
struct MobileBarIcon: View {
    let name: String
    var active = false
    var body: some View {
        Image(systemName: name).font(.system(size: 20)).frame(minWidth: 0, maxWidth: 44, minHeight: 44, maxHeight: 44)
            .background(active ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
    }
}

/// The cover over a page that has not said it is ready. A first load can fail or never answer, and nothing else
/// starts it again while the note stays open, so after a while the cover offers to.
struct MobileOpeningNote: View {
    let editor: MobileEditor
    static let patience: Duration = .seconds(15)
    @State private var slow = false
    var body: some View {
        VStack(spacing: 12) {
            ProgressView("Opening note…")
            if slow && editor.canDrainUnreadyNativeSession {
                Button("Try Again") { slow = false; editor.retryOpening() }
                    .buttonStyle(.bordered).accessibilityIdentifier("opening-note-retry")
            }
        }
        // A retry replaces the page, which starts the wait over.
        .task(id: ObjectIdentifier(editor.webView)) {
            slow = false
            try? await Task.sleep(for: Self.patience)
            if !Task.isCancelled { slow = true }
        }
    }
}

/// The label of a filled accent button: white on the light accent, graphite on the pale dark one.
struct MobileProminentLabel: View {
    let title: String
    @Environment(\.isEnabled) private var enabled
    init(_ title: String) { self.title = title }
    var body: some View { Text(title).foregroundStyle(enabled ? AnyShapeStyle(Color("OnAccentColor")) : AnyShapeStyle(.secondary)) }
}

/// Dark mode in one warm graphite family around the default dark theme's editor (#252220). Every other theme
/// and light mode keep the system colours.
enum MobileSurface {
    case sidebar, list
    /// A fill that carries a white symbol (swipe actions), in both appearances.
    static let accentFill = Color(red: 0x2B / 255.0, green: 0x7A / 255.0, blue: 0x89 / 255.0)
    func color(themeID: String) -> Color? {
        guard themeID == ThemeCatalog.defaultDarkId else { return nil }
        return switch self {
        case .sidebar: Color(red: 0x19 / 255.0, green: 0x17 / 255.0, blue: 0x15 / 255.0)
        case .list: Color(red: 0x1F / 255.0, green: 0x1C / 255.0, blue: 0x1A / 255.0)
        }
    }
}

extension View {
    /// Escape inside a focused text field never reaches the sheet's Cancel button shortcut.
    func escapeCloses(_ close: @escaping () -> Void) -> some View {
        onKeyPress(.escape) { close(); return .handled }
    }
    /// No identity change between themes, so lists keep their scroll position.
    func mobileSurface(_ color: Color?) -> some View {
        scrollContentBackground(color == nil ? .automatic : .hidden).background { (color ?? .clear).ignoresSafeArea() }
    }
}
