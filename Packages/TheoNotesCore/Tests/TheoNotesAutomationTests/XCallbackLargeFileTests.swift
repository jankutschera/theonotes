// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import TheoNotesCore
import Foundation
import Testing
@testable import TheoNotesAutomation

@Suite @MainActor struct XCallbackLargeFileTests {
    @Test(arguments: [1_000, 1_600, 4_096, 100_000, 2_000_000])
    func createWithAFileOfAnySizeStoresItByteForByte(size: Int) async throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try paths.createDirectories()
        let db = try AppDatabase(path: paths.database)
        defer { try? db.pool.close(); try? FileManager.default.removeItem(at: paths.root) }
        let store = NoteStore(db: db, notifier: nil, paths: paths)
        let dispatcher = MobileXCallbackDispatcher(database: db, paths: paths, store: store)
        let bytes = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 131) })
        var url = URLComponents(string: "theonotes://x-callback-url/create")!
        url.queryItems = [
            URLQueryItem(name: "title", value: "File"), URLQueryItem(name: "filename", value: "blob.bin"),
            URLQueryItem(name: "file", value: bytes.base64EncodedString()), URLQueryItem(name: "open_note", value: "no"),
        ]
        let result = try await dispatcher.execute(MobileXCallbackRequest(url.url!), token: nil)
        let id = try #require(result.values["identifier"])
        #expect(try Data(contentsOf: paths.attachments.appendingPathComponent(id).appendingPathComponent("blob.bin")) == bytes)
        #expect(try store.note(id: id)?.text.contains("blob.bin") == true)
    }
}
