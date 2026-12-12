// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

/// Copy Wiki Link: the link must resolve to the note it was copied from.
@Suite struct NoteWikiLinkTests {
    let tmp: TempPaths
    let store: NoteStore
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let t1 = Date(timeIntervalSince1970: 1_800_000_100)

    init() throws {
        tmp = try TempPaths()
        store = NoteStore(db: try AppDatabase.inMemory(), notifier: nil, paths: tmp.paths)
    }

    private func link(_ id: String, heading: HeadingRef? = nil) throws -> String? {
        if case .success(let text) = try store.wikiLink(noteId: id, heading: heading) { return text }
        return nil
    }

    @Test func testNoteLinkResolvesBackToTheNote() throws {
        let note = try store.create(text: "# Trip / Plan 2027\nbody", now: t0)
        let text = try #require(try link(note.id))
        #expect(text == "[[Trip \\/ Plan 2027]]")
        // Pasted into another note, the parsed link resolves here.
        let other = try store.create(text: "# Other\n\(text)", now: t1)
        let ref = try #require(NoteParser.metadata(for: "\(text)").wikiLinks.first)
        #expect(try store.resolveWikiLink(ref, from: other.id)?.noteId == note.id)
    }

    @Test func testHeadingLinkResolvesToTheHeading() throws {
        let note = try store.create(text: "# Plan\n## Goals\nx\n## Risks\ny", now: t0)
        let headings = NoteParser.metadata(for: note.text).headings
        let risks = try #require(headings.first { $0.text == "Risks" })
        let text = try #require(try link(note.id, heading: risks))
        #expect(text == "[[Plan/Risks]]")
        let ref = try #require(NoteParser.metadata(for: text).wikiLinks.first)
        let target = try #require(try store.resolveWikiLink(ref, from: "elsewhere"))
        #expect(target.noteId == note.id)
        #expect(target.headingOrdinal == headings.firstIndex(of: risks))
    }

    @Test func testFailures() throws {
        let first = try store.create(text: "Same", now: t0)
        let second = try store.create(text: "Same", now: t1)
        #expect(try store.wikiLink(noteId: first.id) == .failure(.shadowed))
        #expect(try link(second.id) == "[[Same]]")
        #expect(try store.wikiLink(noteId: "missing") == .failure(.unavailable))
        try store.trash([second.id])
        #expect(try store.wikiLink(noteId: second.id) == .failure(.unavailable))
        let bracket = try store.create(text: "# [WIP] Plan", now: t1)
        #expect(try store.wikiLink(noteId: bracket.id) == .failure(.unspellable))
        let blank = try store.create(text: "", now: t1)
        #expect(try store.wikiLink(noteId: blank.id) == .failure(.untitled))
    }
}
