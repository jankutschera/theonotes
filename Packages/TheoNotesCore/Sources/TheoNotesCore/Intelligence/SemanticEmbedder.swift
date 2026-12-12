// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import NaturalLanguage

/// A unit-length embedding of a text and the language it was made for. Vectors of different
/// languages are never compared.
public struct SemanticVector: Sendable, Equatable {
    public var language: String
    public var values: [Float]

    public init(language: String, values: [Float]) {
        self.language = language
        self.values = values
    }
}

/// Turns text into a `SemanticVector` on the device. The only production implementation is
/// `NLSentenceEmbedder`; tests inject a deterministic one.
public protocol SemanticEmbedder: Sendable {
    /// Changes when vectors made earlier are no longer comparable with new ones (an OS update with a
    /// new model). A different id makes the index rebuild.
    var identifier: String { get }
    /// `language` is a language code to embed in, or nil to detect it from the text.
    func embed(_ text: String, language: String?) -> SemanticVector?
}

/// Apple's on-device sentence embeddings (`NaturalLanguage`). Nothing leaves the device.
public struct NLSentenceEmbedder: SemanticEmbedder {
    public init() {}

    public var identifier: String { "NLSentence/\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)" }

    public func embed(_ text: String, language: String?) -> SemanticVector? {
        let chunks = Self.chunks(of: text)
        guard !chunks.isEmpty else { return nil }
        let code = language ?? Self.detectLanguage(of: chunks.joined(separator: " "))
        guard let embedding = NLEmbedding.sentenceEmbedding(for: NLLanguage(rawValue: code)) else { return nil }
        var sum = [Float](repeating: 0, count: embedding.dimension)
        var used = 0
        for chunk in chunks {
            guard let vector = embedding.vector(for: chunk), vector.count == sum.count else { continue }
            for i in sum.indices { sum[i] += Float(vector[i]) }
            used += 1
        }
        guard used > 0, let unit = SemanticMath.normalized(sum) else { return nil }
        return SemanticVector(language: code, values: unit)
    }

    /// The dominant language of `text`, English when it cannot tell.
    static func detectLanguage(of text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(1000)))
        return (recognizer.dominantLanguage ?? .english).rawValue
    }

    /// Up to six chunks of at most 500 characters from the first 3,000 characters, split at line
    /// ends, so a long note is represented by its start without embedding all of it.
    static func chunks(of text: String, limit: Int = 3000, size: Int = 500, count: Int = 6) -> [String] {
        var result: [String] = []
        var current = ""
        for line in text.prefix(limit).split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if !current.isEmpty, current.count + trimmed.count + 1 > size {
                result.append(current)
                current = ""
            }
            current += (current.isEmpty ? "" : " ") + String(trimmed.prefix(size))
        }
        if !current.isEmpty { result.append(current) }
        return Array(result.prefix(count))
    }
}

enum SemanticMath {
    static func normalized(_ values: [Float]) -> [Float]? {
        let norm = values.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0, norm.isFinite else { return nil }
        return values.map { $0 / norm }
    }
}
