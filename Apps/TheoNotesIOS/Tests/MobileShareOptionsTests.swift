// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
import TheoNotesCore
@testable import BaerchenIOS

@MainActor @Suite struct MobileShareOptionsTests {
    @Test func activationAddsToTheTopAndTagsNewNotes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let container = root.appendingPathComponent("group")
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let library = try MobileLibrary(paths: AppPaths(root: root.appendingPathComponent("library")), shareContainer: container)
        defer { try? library.close() }
        let note = try library.store.create(text: "# Target\nbody")
        let inbox = try #require(library.shareInbox)
        let fresh = UUID().uuidString.lowercased()
        try inbox.enqueue(CaptureRequest(itemId: fresh, mode: .save, text: "New", tags: ["work"]), files: [])
        try inbox.enqueue(CaptureRequest(itemId: UUID().uuidString.lowercased(), mode: .prepend,
                                         targetNoteId: note.id, text: "First", tags: ["work"]), files: [])
        _ = try await library.drainShareInbox()
        #expect(try library.store.note(id: note.id)?.text == "# Target\n\nFirst\n\nbody")
        #expect(try library.store.note(id: fresh)?.text == "New\n#work")
    }
}
