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
    static let truncationMarker = "\n\n[Truncated for AI access]"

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
