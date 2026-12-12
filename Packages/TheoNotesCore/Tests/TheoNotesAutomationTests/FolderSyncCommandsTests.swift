// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesAutomation
@testable import TheoNotesCore

@Suite struct FolderSyncCommandsTests {
    private func vault() throws -> URL { try TestLibrary.emptyFolder() }

    @Test func runRefusesWhileTheFeatureIsOff() throws {
        let lib = try TestLibrary.make([TestNote(text: "# One\nbody")])
        let result = cli(lib, "sync-folder", "run")
        #expect(result.exit != 0)
        #expect(result.err.contains("Folder sync is off"))
    }

    @Test func statusPreviewsAndRunWritesFiles() throws {
        let lib = try TestLibrary.make([TestNote(text: "# One\nbody"), TestNote(text: "# Two\nbody")])
        let folder = try vault()
        try FolderSyncConfig(enabled: true, folder: folder.path).save(lib.paths)

        let status = try cli(lib, "sync-folder", "status", "--format", "json").json()
        #expect(status["filesCreated"]?.intValue == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }.isEmpty)

        let run = cli(lib, "sync-folder", "run", "--format", "json")
        #expect(run.exit == 0, "\(run.err)")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }
        #expect(Set(files) == ["One.md", "Two.md"])

        let again = try cli(lib, "sync-folder", "status", "--format", "json").json()
        #expect(again["filesCreated"]?.intValue == 0)
    }
}
