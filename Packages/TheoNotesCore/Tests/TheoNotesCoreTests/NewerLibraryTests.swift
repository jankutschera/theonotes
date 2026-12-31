// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import Testing
@testable import TheoNotesCore

/// The app opens a library that a newer version has migrated, and knows that it did.
@Suite struct NewerLibraryTests {
    private let path: URL

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("theo-newer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        path = folder.appendingPathComponent("Baerchen.sqlite")
    }

    @Test func aLibraryFromANewerVersionStillOpensAndSaysSo() throws {
        defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
        let first = try AppDatabase(path: path)
        #expect(!first.isFromNewerVersion)
        try first.pool.write { try $0.execute(sql: "INSERT INTO grdb_migrations VALUES ('v999-from-later')") }
        try first.pool.close()

        let reopened = try AppDatabase(path: path)
        #expect(reopened.isFromNewerVersion)
        try reopened.pool.close()
    }
}
