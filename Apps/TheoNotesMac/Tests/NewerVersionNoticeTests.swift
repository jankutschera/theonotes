// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import GRDB
import SwiftUI
import TheoNotesCore
import Testing
@testable import TheoNotes

/// A library written by a newer version opens in the app, which says so in one line.
@MainActor
@Suite struct NewerVersionNoticeTests {
    @Test func theAppOpensANewerLibraryAndKnowsIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("theo-newer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try AppEnvironment(paths: AppPaths(root: root))
        #expect(!first.database.isFromNewerVersion)
        try first.database.pool.write { try $0.execute(sql: "INSERT INTO grdb_migrations VALUES ('v999-from-later')") }

        #expect(try AppEnvironment(paths: AppPaths(root: root)).database.isFromNewerVersion)
    }

    @Test func theWindowGetsOneLineUnderItsToolbar() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("theo-newer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let environment = try AppEnvironment(paths: AppPaths(root: root))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        window.showNewerVersionNotice(updates: nil, appearance: environment.appearance)
        window.showNewerVersionNotice(updates: nil, appearance: environment.appearance)

        let bars = window.titlebarAccessoryViewControllers
        #expect(bars.count == 1)
        #expect(bars.first?.layoutAttribute == .bottom)
        #expect((bars.first?.view.frame.height ?? 0) > 20)
    }

    /// The words are for a person who knows nothing of databases.
    @Test func theLineUsesNoTechnicalWords() {
        for word in ["library", "database", "migrat", "schema", "version number"] {
            #expect(!NewerVersionNotice.message.lowercased().contains(word))
        }
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theLineRenders(_ appearance: NSAppearance.Name) async throws {
        try await UISnapshot.write(
            NewerVersionNotice(updates: UpdatesController(available: false)),
            size: CGSize(width: 760, height: 48), name: "newer-version-\(appearance == .aqua ? "light" : "dark")",
            appearance: appearance)
    }
}
