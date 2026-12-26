// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// Names of the AI access labels. One source: `ProtocolLabels`.
enum AIAccessLabels {
    static let copy = ProtocolLabels.aiCopy
    static let auth = ProtocolLabels.aiAuth
    static let request = ProtocolLabels.aiRequest
    static let version = ProtocolLabels.aiVersion
    static let inbox = ProtocolLabels.aiInbox
}

/// One note as it is sealed into the AI copy. Dates are ISO 8601 UTC strings, kept as text so the
/// bytes of the payload (and so its version) never depend on a date formatter.
public struct AIAccessNote: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var text: String
    public var tags: [String]
    public var created: String
    public var modified: String

    public init(id: String, title: String, text: String, tags: [String], created: String, modified: String) {
        self.id = id; self.title = title; self.text = text; self.tags = tags
        self.created = created; self.modified = modified
    }

    static let maxTextBytes = 1_000_000
    /// 1,400,000 bytes of ciphertext per note, of which 16 are the GCM tag.
    static let maxPayloadBytes = 1_400_000 - 16
    static let truncationMarker = "\n\n[Truncated for AI access]"

    /// The note as it is sealed: text cut at 1,000,000 bytes, then cut further (still ending with the marker)
    /// until the finished JSON payload fits one sealed note. JSON escaping can make quotes and line breaks twice as long.
    public func fitted() -> AIAccessNote {
        var note = self
        note.text = Self.cappedText(text)
        func size(_ n: AIAccessNote) -> Int { (try? AIAccessSeal.payloadBytes(n).count) ?? Int.max }
        guard size(note) > Self.maxPayloadBytes else { return note }
        let source = Array(Self.stripMarker(note.text).unicodeScalars)
        var low = 0, high = source.count   // largest count of scalars that fits
        while low < high {
            let mid = (low + high + 1) / 2
            var trial = note
            trial.text = String(String.UnicodeScalarView(source[..<mid])) + Self.truncationMarker
            if size(trial) <= Self.maxPayloadBytes { low = mid } else { high = mid - 1 }
        }
        note.text = String(String.UnicodeScalarView(source[..<low])) + Self.truncationMarker
        return note
    }

    private static func stripMarker(_ text: String) -> String {
        text.hasSuffix(truncationMarker) ? String(text.dropLast(truncationMarker.count)) : text
    }

    /// Text over 1,000,000 UTF-8 bytes is cut there (never inside a character) and ends with the marker.
    public static func cappedText(_ text: String) -> String {
        guard text.utf8.count > maxTextBytes else { return text }
        var cut = String.UnicodeScalarView()
        var bytes = 0
        for scalar in text.unicodeScalars {
            let n = String(scalar).utf8.count
            if bytes + n > maxTextBytes { break }
            bytes += n
            cut.append(scalar)
        }
        return String(cut) + truncationMarker
    }
}

/// The one shared scope of an account: which notes are in the AI copy.
public struct AIAccessScope: Codable, Equatable, Sendable {
    public var allNotes: Bool
    public var onlyTags: [String]
    public var excludeTags: [String]

    public init(allNotes: Bool, onlyTags: [String], excludeTags: [String]) {
        self.allNotes = allNotes; self.onlyTags = onlyTags; self.excludeTags = excludeTags
    }
}

/// The scope row as the server stores it: sealed with the copy key and numbered.
public struct AIAccessScopeRow: Equatable, Sendable {
    public var version: Int
    public var epoch: Int
    public var iv: Data
    public var ct: Data

    public init(version: Int, epoch: Int, iv: Data, ct: Data) {
        self.version = version; self.epoch = epoch; self.iv = iv; self.ct = ct
    }
}
