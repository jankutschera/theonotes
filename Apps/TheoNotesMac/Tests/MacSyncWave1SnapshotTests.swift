// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import TheoNotesCore
import GRDB
import SwiftUI
import Testing
@testable import TheoNotes

/// Offscreen pictures of the sync and import screens changed in 1.3, for the design pass.
@MainActor @Suite(.serialized) struct MacSyncWave1SnapshotTests {
    private func device() async throws -> CloudMacDevice {
        let device = try CloudMacDevice()
        try await device.environment.database.pool.write { try $0.execute(sql: "UPDATE sync_control SET accountId='server-account', enabled=1 WHERE id=1") }
        return device
    }

    @Test func theLibraryAfterAMoveWithoutFilesRenders() async throws {
        let d = try await device()
        defer { d.cleanup() }
        _ = try d.note("# Lost\n" + AttachmentMarkdown.link(for: "gone.txt"))
        try await d.environment.database.pool.write { try $0.execute(sql: "DELETE FROM sync_dirty WHERE entityType != 'attachment'") }
        let environment = d.environment
        d.controller.leavePrivateServer = { _ in
            try await PrivateServerMove.run(database: environment.database, paths: environment.paths, finalSync: {},
                                            makeBackup: { try await MacCloudSyncLibrary(environment: environment).makeBackup() }, withoutMissingFiles: true)
        }
        await d.controller.start()
        await d.controller.moveToICloud()
        #expect(d.controller.filesNotInICloud == 1)
        for (name, appearance) in [("sync-not-in-icloud-light", NSAppearance.Name.aqua), ("sync-not-in-icloud-dark", .darkAqua)] {
            try await UISnapshot.write(CloudSyncSettingsView(controller: d.controller), size: CGSize(width: 500, height: 820), name: name, appearance: appearance)
        }
        await d.controller.shutdown()
    }

    @Test func aRefusedMoveShowsItsProblemLine() async throws {
        let d = try await device()
        defer { d.cleanup() }
        d.controller.leavePrivateServer = { _ in throw PrivateServerMoveRefusal.unsentChanges(3) }
        await d.controller.start()
        await d.controller.moveToICloud()
        #expect(d.controller.problem == CloudSyncStrings.moveUnsent(3))
        try await UISnapshot.write(CloudSyncSettingsView(controller: d.controller), size: CGSize(width: 500, height: 330), name: "sync-move-problem")
        await d.controller.shutdown()
    }

    @Test(arguments: [FileImportMode.files, .appleNotesExport, .obsidian, .drafts, .dayOne]) func theImportOptionsRender(mode: FileImportMode) async throws {
        let model = ImportModel(service: FakeImportService(), bearCLIPath: { "/x/bearcli" }, prepare: {}, didImport: {})
        let urls = [URL(fileURLWithPath: "/tmp/Meeting notes.md")]
        model.showFileImport(urls, mode: mode)
        try await UISnapshot.write(FileImportSheet(model: model, urls: urls), size: CGSize(width: 460, height: 460), name: "import-options-\(mode)")
    }
}
