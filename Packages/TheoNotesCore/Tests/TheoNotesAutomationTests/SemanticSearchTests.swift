// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesAutomation
@testable import TheoNotesCore

private struct TopicEmbedder: SemanticEmbedder {
    let identifier = "topic/1"
    let topics = ["cat", "invoice"]
    func embed(_ text: String, language: String?) -> SemanticVector? {
        let lower = text.lowercased()
        let values: [Float] = topics.map { (lower.contains($0) || ($0 == "cat" && lower.contains("feline"))) ? 1 : 0.05 }
        return SemanticMath.normalized(values).map { SemanticVector(language: "en", values: $0) }
    }
}

/// `search --semantic` and the MCP `semantic` argument: exact matches first and unchanged, related
/// notes after them, from the app's index; never locked notes, never an index the tool builds.
@Suite(.serialized) struct SemanticSearchTests {
    private let notes = [
        TestNote(text: "# Whiskers\nthe cat sleeps"),  // exact match for "cat"
        TestNote(text: "# Tabby\na feline friend"),  // related to "cat" by meaning only
        TestNote(text: "# Bill\ninvoice for March"),
        TestNote(text: "# Hidden\nsecret", locked: true),
    ]

    private func library() async throws -> TestLibrary {
        SemanticSearch.embedder = TopicEmbedder()
        let lib = try TestLibrary.make(notes)
        let index = try SemanticIndex(url: lib.paths.semanticIndex)
        try await index.sync(with: lib.library.database, embedder: TopicEmbedder())
        return lib
    }

    private func cli(_ lib: TestLibrary, _ args: [String]) -> CLIResult {
        runCLI(["theonotes", "--data-dir", lib.paths.root.path] + args)
    }

    @Test func semanticAppendsRelatedNotesAfterTheExactOnesAndNeverReplacesThem() async throws {
        let lib = try await library()
        let plain = try cli(lib, ["search", "cat", "--fields", "title", "--format", "json"]).json().array?.compactMap { $0["title"]?.string }
        #expect(plain == ["Whiskers"], "\(String(describing: plain))")
        let semantic = cli(lib, ["search", "cat", "--semantic", "--fields", "title", "--format", "json"])
        #expect(semantic.exit == 0, "\(semantic.err)")
        let titles = try semantic.json().array?.compactMap { $0["title"]?.string } ?? []
        #expect(titles == ["Whiskers", "Tabby"], "\(titles) \(semantic.err)")
    }

    @Test func relatedNotesFillOnlyTheRoomLeftByTheLimit() async throws {
        let lib = try await library()
        let one = cli(lib, ["search", "Whiskers", "--semantic", "--limit", "1", "--fields", "title"])
        #expect(one.exit == 0)
        #expect(one.out.contains("Whiskers") && !one.out.contains("Tabby"))
    }

    @Test func withoutAnIndexTheFlagFailsWithAClearMessageAndBuildsNothing() throws {
        SemanticSearch.embedder = TopicEmbedder()
        let lib = try TestLibrary.make(notes)
        let result = cli(lib, ["search", "cat", "--semantic"])
        #expect(result.exit == 64 && result.err.contains("No semantic index"), "\(result.exit) [\(result.err)] [\(result.out)]")
        #expect(!FileManager.default.fileExists(atPath: lib.paths.semanticIndex.path))
    }

    @Test func mcpSemanticFollowsTheExactResults() async throws {
        let lib = try await library()
        let tools = MCPTools(
            libraryProvider: LibraryProvider { () throws(AutomationError) -> AutomationLibrary in lib.library },
            context: .fixed(TestLibrary.epoch), scope: .unrestricted)
        let result = await tools.call("search_notes", arguments: .object([("query", .string("cat")), ("semantic", .bool(true))]))
        guard case .success(let value) = result else { Issue.record("failed"); return }
        let titles = value["results"]?.array?.compactMap { $0["metadata"]?["title"]?.string } ?? []
        #expect(Set(titles) == ["Whiskers", "Tabby"], "\(value)")
        let plain = await tools.call("search_notes", arguments: .object([("query", .string("cat"))]))
        guard case .success(let plainValue) = plain else { Issue.record("failed"); return }
        #expect((plainValue["results"]?.array?.count ?? 0) == 1)
    }

    @Test func aScopedServerNeverReturnsRelatedNotesOutsideItsScope() async throws {
        let lib = try await library()
        let scope = NoteScope(onlyTags: ["nothing"], excludeTags: [])
        let tools = MCPTools(
            libraryProvider: LibraryProvider { () throws(AutomationError) -> AutomationLibrary in lib.library },
            context: .fixed(TestLibrary.epoch), scope: scope)
        let result = await tools.call("search_notes", arguments: .object([("query", .string("cat")), ("semantic", .bool(true))]))
        guard case .success(let value) = result else { Issue.record("failed"); return }
        #expect((value["results"]?.array ?? []).isEmpty)
    }
}
