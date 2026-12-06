// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

// Shared by the Mac app and the iPhone/iPad app (project.yml lists this file in both targets).

/// A dotted version of one to four whole numbers ("1.2", "1.2.0"). Anything else (a pre-release suffix, an
/// empty part, an unsubstituted build setting) is not a version. Missing trailing parts count as zero.
struct AppVersion: Comparable, Sendable {
    let parts: [Int]

    init?(_ text: String?) {
        guard let text else { return nil }
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(pieces.count) else { return nil }
        var numbers: [Int] = []
        for piece in pieces {
            guard (1...6).contains(piece.count), piece.allSatisfy({ ("0"..."9").contains($0) }), let number = Int(piece)
            else { return nil }
            numbers.append(number)
        }
        parts = numbers
    }

    private var padded: [Int] { parts + Array(repeating: 0, count: 4 - parts.count) }

    static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { lhs.padded == rhs.padded }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool { lhs.padded.lexicographicallyPrecedes(rhs.padded) }
}

/// What one version brought: `release-notes/<version>.md`, one `- ` line per bullet, plain text. The same
/// files feed the update window (scripts/release/appcast.py) and the website.
struct ReleaseNotes: Identifiable, Equatable {
    static let directory = "release-notes"

    /// Bullets under an optional `## ` heading.
    struct Section: Equatable {
        let heading: String?
        var bullets: [String]
    }

    let version: String
    let sections: [Section]

    var id: String { version }
    var bullets: [String] { sections.flatMap(\.bullets) }

    init?(version: String, markdown: String) {
        var sections: [Section] = []
        for line in markdown.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("## ") {
                let heading = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                if !heading.isEmpty { sections.append(Section(heading: heading, bullets: [])) }
            } else if line.hasPrefix("- ") {
                let bullet = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
                guard !bullet.isEmpty else { continue }
                if sections.isEmpty { sections.append(Section(heading: nil, bullets: [])) }
                sections[sections.count - 1].bullets.append(bullet)
            }
        }
        sections.removeAll { $0.bullets.isEmpty }
        guard !sections.isEmpty else { return nil }
        self.version = version
        self.sections = sections
    }

    static func bundled(version: String, bundle: Bundle = .main) -> ReleaseNotes? {
        guard let url = bundle.url(forResource: version, withExtension: "md", subdirectory: directory),
            let text = try? String(contentsOf: url, encoding: .utf8)
        else { return nil }
        return ReleaseNotes(version: version, markdown: text)
    }
}

/// Whether the What's New sheet is due: once, at the first launch of a higher version than the last one
/// launched. A fresh install shows nothing.
@MainActor
final class WhatsNew {
    static let lastVersionKey = "WhatsNew.lastLaunchedVersion"
    static let menuTitle = "What\u{2019}s New"

    /// The installed version's notes; Help ▸ What's New reopens them.
    let notes: ReleaseNotes?
    private var isDue = false
    private let version: String
    private let defaults: UserDefaults

    /// - Parameter isNewLibrary: this launch made the library. It tells a fresh install apart from an update
    ///   from a version (1.2 and older) that did not record what it was.
    init(version: String, notes: ReleaseNotes?, isNewLibrary: Bool, defaults: UserDefaults) {
        self.version = version
        self.notes = notes
        self.defaults = defaults
        guard let installed = AppVersion(version) else { return }
        if let last = AppVersion(defaults.string(forKey: Self.lastVersionKey)) {
            guard installed > last else { return }
            isDue = notes != nil
        } else {
            isDue = notes != nil && !isNewLibrary
        }
        // A due sheet is recorded only when a window takes it: a launch that never shows one asks again.
        if !isDue { defaults.set(version, forKey: Self.lastVersionKey) }
    }

    /// The notes to show now, handed out once.
    func takeDue() -> ReleaseNotes? {
        guard isDue else { return nil }
        isDue = false
        defaults.set(version, forKey: Self.lastVersionKey)
        return notes
    }
}
