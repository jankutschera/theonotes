// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

/// The command line and the MCP server have no bundle id, so a Debug build of them counts as
/// production. It must still not open the real library by itself. "Real" is a temporary Application
/// Support folder here: no test touches the real one.
#if os(macOS)
@Suite struct AppPathsDebugBuildTests {
    private let support: URL
    private let production: AppPaths

    init() throws {
        support = URL(fileURLWithPath: "/tmp/theo-debug-\(UUID().uuidString.prefix(8))", isDirectory: true)
        production = AppPaths.production(applicationSupport: support, identity: .production)
        try FileManager.default.createDirectory(at: production.root, withIntermediateDirectories: true)
    }

    private func resolve(_ environment: [String: String] = [:], debugBuild: Bool) throws -> AppPaths {
        try AppPaths.resolve(
            arguments: ["theonotes"], environment: environment, production: production,
            identity: .production, underTest: { false }, realApplicationSupport: support, debugBuild: debugBuild)
    }

    @Test func aDebugBuildRefusesTheRealLibraryAndSaysWhatToDo() {
        defer { try? FileManager.default.removeItem(at: support) }
        let refusal = AppPaths.DataDirectoryError.debugBuildMayNotUseRealLibrary(production.root.path)
        #expect(throws: refusal) { try resolve(debugBuild: true) }
        #expect(throws: refusal) { try resolve(["THEONOTES_ALLOW_REAL_LIBRARY": "0"], debugBuild: true) }
        #expect(refusal.description.contains("--data-dir"))
        #expect(refusal.description.contains("THEONOTES_ALLOW_REAL_LIBRARY=1"))
    }

    @Test func aDebugBuildOpensItWhenToldExplicitly() throws {
        defer { try? FileManager.default.removeItem(at: support) }
        #expect(try resolve(["THEONOTES_ALLOW_REAL_LIBRARY": "1"], debugBuild: true).root.path == production.root.path)
    }

    @Test func aReleaseBuildOpensItAsBefore() throws {
        defer { try? FileManager.default.removeItem(at: support) }
        #expect(try resolve(debugBuild: false).root.path == production.root.path)
    }

    @Test func aDebugBuildOpensACopy() throws {
        defer { try? FileManager.default.removeItem(at: support) }
        let copy = support.appendingPathComponent("Copy", isDirectory: true)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        #expect(try resolve(["THEONOTES_DATA_DIR": copy.path], debugBuild: true).root.path == copy.path)
    }

    #if DEBUG
    /// The default of `debugBuild` follows the build configuration.
    @Test func thisBuildKnowsItIsADebugBuild() {
        defer { try? FileManager.default.removeItem(at: support) }
        #expect(AppPaths.isDebugBuild)
    }
    #endif
}
#endif
