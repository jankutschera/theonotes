// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Writes a short title for a note's text. The only implementation that ships is the system's
/// on-device model; tests inject their own.
public protocol TitleGenerating: Sendable {
    /// False where the device cannot run the model (no Apple Intelligence, model not ready).
    var isAvailable: Bool { get }
    func title(for text: String) async throws -> String?
}

/// Which notes get a suggestion, and how one is written into the text.
public enum TitleSuggestion {
    /// Shorter notes are not worth a suggestion: the first line is the title already.
    public static let minimumWords = 30
    /// The most text the model reads.
    static let promptLimit = 2000

    /// An untitled note (its first body line is blank or markup-only) with enough words.
    public static func isEligible(_ text: String) -> Bool {
        guard NoteParser.metadata(for: text).title.isEmpty else { return false }
        return text.split(whereSeparator: \.isWhitespace).count >= minimumWords
    }

    /// One line, no markup or quotes, at most 80 characters; nil when nothing usable is left.
    public static func clean(_ raw: String) -> String? {
        var line = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: "#*_`\"'“”‘’ \t"))
        if line.count > 80, let cut = line.prefix(80).lastIndex(of: " ") { line = String(line[..<cut]) }
        return line.isEmpty ? nil : line
    }

    /// The change that makes `title` the note's heading: a `# title` line at the start of the body
    /// (after YAML front matter). UTF-16 offsets, as the editor counts.
    public static func insertion(of title: String, in text: String) -> (at: Int, text: String) {
        let line = NoteParser.bodyStartLine(in: text)
        var offset = 0
        var seen = 0
        for part in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if seen == line { break }
            offset += part.utf16.count + 1
            seen += 1
        }
        return (min(offset, text.utf16.count), "# \(title)\n")
    }

    /// The text the model sees: the body without front matter, cut to `promptLimit`.
    static func prompt(for text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let body = lines.dropFirst(NoteParser.bodyStartLine(in: text)).joined(separator: "\n")
        return String(body.prefix(promptLimit))
    }
}

/// Apple's on-device language model through the FoundationModels framework.
public struct SystemTitleGenerator: TitleGenerating {
    public init() {}

    public var isAvailable: Bool {
        #if canImport(FoundationModels)
        return SystemLanguageModel.default.availability == .available
        #else
        return false
        #endif
    }

    public func title(for text: String) async throws -> String? {
        #if canImport(FoundationModels)
        guard isAvailable else { return nil }
        let session = LanguageModelSession(instructions: """
            You write note titles. Answer with one title of at most eight words, in the language of the note. \
            No quotes, no markup, no trailing punctuation.
            """)
        let reply = try await session.respond(to: TitleSuggestion.prompt(for: text))
        return TitleSuggestion.clean(reply.content)
        #else
        return nil
        #endif
    }
}
