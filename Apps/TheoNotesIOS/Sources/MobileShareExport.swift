// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import UIKit

/// An exported note written out for the share sheet. The copy is plain text on disk, so it lives
/// only while the sheet does.
struct MobileSharedExport: Identifiable {
    let id = UUID()
    let url: URL

    static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("TheoNotesShare", isDirectory: true) }

    init(wrapper: FileWrapper, name: String) throws {
        _ = Self.leftovers
        let directory = Self.root.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        url = directory.appendingPathComponent(name)
        try wrapper.write(to: url, options: .atomic, originalContentsURL: nil)
    }

    func remove() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    /// What an ended app left behind, cleared once, before this run's first share: later on another
    /// window's sheet may still be reading its own copy.
    private static let leftovers: Void = { try? FileManager.default.removeItem(at: root) }()
}

struct MobileShareSheet: UIViewControllerRepresentable {
    let export: MobileSharedExport
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [export.url], applicationActivities: nil)
        controller.completionWithItemsHandler = { [export] _, _, _, _ in export.remove() }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
