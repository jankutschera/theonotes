// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

@Suite(.serialized) @MainActor struct TitleSuggestionTests {
    static let words = Array(repeating: "word", count: 40).joined(separator: " ")

    struct Fake: TitleGenerating {
        var isAvailable = true
        var result: String? = "Garden plans"
        func title(for text: String) async throws -> String? { result }
    }

    @Test func eligibleOnlyWhenUntitledAndLongEnough() {
        #expect(TitleSuggestion.isEligible("\n" + Self.words))
        #expect(!TitleSuggestion.isEligible("# Has a title\n" + Self.words))
        #expect(!TitleSuggestion.isEligible("\nshort"))
        #expect(!TitleSuggestion.isEligible("First line is a title\n" + Self.words))
    }

    @Test func insertionGoesAfterFrontMatter() {
        let plain = TitleSuggestion.insertion(of: "Hi", in: "\nbody")
        #expect(plain.at == 0 && plain.text == "# Hi\n")
        let text = "---\na: 1\n---\n\nbody"
        let withFront = TitleSuggestion.insertion(of: "Hi", in: text)
        #expect(withFront.at == 13)
        let result = String(text.prefix(withFront.at)) + withFront.text + String(text.dropFirst(withFront.at))
        #expect(NoteParser.metadata(for: result).title == "Hi")
    }

    @Test func cleanTrimsMarkupQuotesAndLength() {
        #expect(TitleSuggestion.clean("# \"Garden plans\"\nmore") == "Garden plans")
        #expect(TitleSuggestion.clean("  ** ") == nil)
        #expect((TitleSuggestion.clean(String(repeating: "word ", count: 40)) ?? "").count <= 80)
    }

    @Test func suggestsThenAcceptWritesOnce() async throws {
        var text = "\n" + Self.words
        var applied: [(Int, String)] = []
        let model = TitleSuggestionModel(
            generator: Fake(), idle: .milliseconds(20),
            snapshot: { .init(noteId: "n", text: text) },
            apply: { _, at, insert in applied.append((at, insert)) })
        model.setEnabled(true)
        for _ in 0..<100 where model.shown == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.shown?.title == "Garden plans")
        #expect(applied.isEmpty)
        model.accept()
        #expect(applied.count == 1 && applied[0].1 == "# Garden plans\n")
        #expect(model.shown == nil)
        model.setEnabled(false)
        text = ""
    }

    @Test func dismissKeepsItAwayAndUnavailableDoesNothing() async throws {
        let model = TitleSuggestionModel(
            generator: Fake(), idle: .milliseconds(20),
            snapshot: { .init(noteId: "n", text: "\n" + Self.words) }, apply: { _, _, _ in })
        model.setEnabled(true)
        for _ in 0..<100 where model.shown == nil { try await Task.sleep(for: .milliseconds(20)) }
        model.dismiss()
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.shown == nil)
        model.setEnabled(false)

        let off = TitleSuggestionModel(
            generator: Fake(isAvailable: false), idle: .milliseconds(20),
            snapshot: { .init(noteId: "n", text: "\n" + Self.words) }, apply: { _, _, _ in })
        off.setEnabled(true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(off.shown == nil)
    }
}
