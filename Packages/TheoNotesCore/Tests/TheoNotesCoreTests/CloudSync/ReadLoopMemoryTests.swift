// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

/// Perf pass only: the footprint is the whole process's, so these run serially (`/testPerf`), never beside other suites.
/// A loop that reads a file chunk by chunk on a Swift concurrency thread must not keep the chunks alive: nothing drains the
/// autorelease pool there, so each loop needs its own. Without it a 251 MiB blob cost 252 MiB of memory while it was checked.
@Suite struct ReadLoopMemoryTests {
    private let size = 128 * blobMiB
    private let limit = Int64(48 * blobMiB)

    private func withFile(_ body: (AppPaths, String, String) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("readloop-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("SyncBlobs", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = UUID().uuidString + ".bch"
        let hash = try BlobFixtures.write(size: size, seed: 7, to: directory.appendingPathComponent(name))
        try await body(AppPaths(root: root), "SyncBlobs/" + name, hash)
    }

    @Test(.tags(.perf), PerfGate.onlyInPerfPass)
    func testPerfVerifyingASyncBlobDoesNotHoldItsChunks() async throws {
        try await withFile { paths, stored, hash in
            let sampler = FootprintSampler()
            _ = try SyncBlobLocation.verified(stored, paths: paths, hash: hash, size: Int64(size))
            let growth = sampler.stop()
            #expect(growth < limit, "grew by \(growth / Int64(blobMiB)) MiB")
        }
    }

    @Test(.tags(.perf), PerfGate.onlyInPerfPass)
    func testPerfHashingAnAttachmentFileDoesNotHoldItsChunks() async throws {
        try await withFile { paths, stored, hash in
            let sampler = FootprintSampler()
            let measured = try SyncAttachmentPreparer.hashFile(paths.root.appendingPathComponent(stored))
            let growth = sampler.stop()
            #expect(measured.size == Int64(size))
            #expect(growth < limit, "grew by \(growth / Int64(blobMiB)) MiB")
        }
    }
}
