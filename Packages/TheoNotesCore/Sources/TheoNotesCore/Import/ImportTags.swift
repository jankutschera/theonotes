// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// Tags an importer adds from the source's own fields (folders, tag lists, journal names).
enum ImportTags {
    /// `#a/b` for each name that can be a tag (`#two words#` where needed); the others are
    /// reported by the caller. A `/` in a name nests.
    static func tokens(_ names: [String], label: String, warnings: inout [String]) -> [String] {
        var seen = Set<String>()
        return names.compactMap { name in
            guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            guard let tag = AppleNotesImporter.tag(name.split(separator: "/").map(String.init)) else {
                warnings.append("\(label): “\(name)” cannot become a tag, left out")
                return nil
            }
            return seen.insert(tag.lowercased()).inserted ? tag : nil
        }
    }

    /// The tags on a last line of their own.
    static func appending(_ tokens: [String], to text: String) -> String {
        guard !tokens.isEmpty else { return text }
        var body = Substring(text)
        while body.last == "\n" { body = body.dropLast() }
        return body + "\n\n" + tokens.joined(separator: " ")
    }
}
