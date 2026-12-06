// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import Testing

@testable import TheoNotesAutomation
@testable import TheoNotesCore

@Suite struct IntentLibraryTests {
    private func make() throws -> (TestLibrary, IntentLibrary, [String: String]) {
        let test = try TestLibrary.make([
            TestNote(text: "# Open\nbody #work/deep"),
            TestNote(text: "# Frozen", readOnly: true),
            TestNote(text: "# Old", location: .archive),
            TestNote(text: "# Gone", location: .trash),
            TestNote(text: "# Secret", locked: true),
        ])
        let all = try test.library.database.pool.read { try Note.fetchAll($0) }
        let ids = Dictionary(uniqueKeysWithValues: all.map { ($0.title, $0.id) })
        // A locked note keeps no title.
        let locked = try #require(all.first { $0.isLocked }).id
        return (test, IntentLibrary(library: test.library), ids.merging(["Secret": locked]) { $1 })
    }

    @Test func lockedAndTrashedNotesAreInvisible() throws {
        let (test, intents, ids) = try make()
        defer { _ = test }
        for name in ["Gone", "Secret"] {
            #expect(throws: IntentLibrary.Failure.noteUnavailable) { try intents.note(id: ids[name]!) }
            #expect(throws: IntentLibrary.Failure.noteUnavailable) { try intents.append(text: "x", to: ids[name]!) }
            #expect(throws: IntentLibrary.Failure.noteUnavailable) { try intents.trash(id: ids[name]!) }
        }
        #expect(Set(try intents.find(query: "").map(\.title)) == ["Open", "Frozen", "Old"])
        #expect(try intents.find(query: "body").map(\.title) == ["Open"])
    }

    @Test func writesChangeOnlyEditableNotes() throws {
        let (test, intents, ids) = try make()
        defer { _ = test }
        let open = ids["Open"]!
        for name in ["Frozen", "Old"] {
            #expect(throws: IntentLibrary.Failure.readOnly) { try intents.append(text: "x", to: ids[name]!) }
        }
        #expect(try intents.append(text: " more", to: open).text == "# Open\nbody #work/deep more")
        let withFile = try intents.appendFile(data: Data("a".utf8), filename: "a.txt", to: open)
        #expect(withFile.text.hasSuffix("more\n" + AttachmentMarkdown.link(for: "a.txt")))
        #expect(try intents.addTags(["#home"], to: open).text.contains("#home"))
        #expect(throws: IntentLibrary.Failure.noTags) { try intents.addTags([" "], to: open) }
        #expect(try intents.setPinned(true, id: open).isPinnedGlobal)
        #expect(try !intents.setPinned(false, id: open).isPinnedGlobal)
        #expect(try intents.archive(id: open).location == .archive)
        #expect(try intents.trash(id: open).location == .trash)
        #expect(throws: IntentLibrary.Failure.noteUnavailable) { try intents.note(id: open) }
    }

    @Test func createAndTags() throws {
        let (test, intents, _) = try make()
        defer { _ = test }
        #expect(try intents.create(text: "words", title: "Made").text == "# Made\nwords")
        #expect(try intents.tagPath("#Work/Deep") == "work/deep")
        #expect(throws: IntentLibrary.Failure.noSuchTag) { try intents.tagPath("nothing") }
        #expect(throws: IntentLibrary.Failure.noRecentNote) { try intents.lastViewedNote() }
    }
}
