// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

/// Share sheet options: add to the top of a note, and default tags on new notes.
@Suite struct CaptureShareOptionsTests {
    let library: PrivacyTestLibrary
    let inbox: CaptureInbox
    let attachments: AttachmentStore

    init() throws {
        library = try PrivacyTestLibrary()
        inbox = CaptureInbox(directory: library.paths.root.appendingPathComponent("CaptureInbox", isDirectory: true))
        attachments = AttachmentStore(paths: library.paths, database: library.db)
    }

    private func drain(_ mode: CaptureRequest.Mode, target: String? = nil, text: String, tags: [String]? = nil) throws -> String {
        let request = CaptureRequest(itemId: UUIDv7.make(), mode: mode, targetNoteId: target, text: text, tags: tags)
        try inbox.enqueue(request, files: [])
        let id = try #require(try inbox.drain(into: library.store, attachments: attachments).first)
        return try #require(try library.store.note(id: id)).text
    }

    @Test(arguments: [
        ("", "Shared"),
        ("# Title", "# Title\n\nShared"),
        ("# Title\n", "# Title\n\nShared\n"),
        ("# Title\nbody", "# Title\n\nShared\n\nbody"),
        ("# Title\n#work\n\nbody\n", "# Title\n#work\n\nShared\n\nbody\n"),
    ])
    func addToTopGoesBelowTitleAndTagLines(before: String, after: String) throws {
        defer { library.cleanup() }
        let note = try library.store.create(text: before)
        #expect(try drain(.prepend, target: note.id, text: "Shared") == after)
    }

    @Test func addToTopWaitsForAHeldNote() throws {
        defer { library.cleanup() }
        let note = try library.store.create(text: "# Title")
        try inbox.enqueue(CaptureRequest(itemId: UUIDv7.make(), mode: .prepend, targetNoteId: note.id, text: "x"), files: [])
        #expect(inbox.appendTargets() == [note.id])
        #expect(try inbox.drain(into: library.store, attachments: attachments, holdingAppendsTo: [note.id]).isEmpty)
    }

    @Test func tagsGoOnNewNotesOnceAndUnusableOnesAreSkipped() throws {
        defer { library.cleanup() }
        #expect(try drain(.save, text: "Title #work", tags: ["work", "reading list", "", "ideas/later"])
                == "Title #work\n#reading list# #ideas/later")
        Settings(db: library.db).tagPosition = .top
        #expect(try drain(.save, text: "Title\nbody", tags: ["a"]) == "Title\n#a\nbody")
        #expect(try drain(.save, text: "", tags: ["a"]) == "#a")
    }

    @Test func tagsApplyWhenTheTargetCannotTakeTextButNotToAnAppend() throws {
        defer { library.cleanup() }
        let note = try library.store.create(text: "# Title")
        #expect(try drain(.append, target: note.id, text: "x", tags: ["a"]) == "# Title\n\nx")
        try library.store.trash([note.id])
        #expect(try drain(.prepend, target: note.id, text: "x", tags: ["a"]) == "x\n#a")
    }

    @Test func tooManyTagsReject() throws {
        defer { library.cleanup() }
        let request = CaptureRequest(itemId: UUIDv7.make(), mode: .save, text: "x", tags: Array(repeating: "a", count: 21))
        #expect(throws: CaptureInboxError.self) { try inbox.enqueue(request, files: []) }
    }
}
