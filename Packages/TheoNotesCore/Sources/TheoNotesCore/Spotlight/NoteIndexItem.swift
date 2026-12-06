// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CoreSpotlight
import CryptoKit
import Foundation
import GRDB
import UniformTypeIdentifiers

/// One note as the system's search gets it. Locked notes and the Trash never become one.
public struct NoteIndexItem: Equatable, Sendable {
    public let id: String
    public let libraryID: String
    public let noteID: String
    public let title: String
    public let text: String

    static let eligible = "NOT isLocked AND deletedAt IS NULL AND location!='trash'"

    public static func libraryID(for paths: AppPaths) -> String {
        SHA256.hash(data: Data(paths.root.standardizedFileURL.resolvingSymlinksInPath().path.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    public static func identifier(noteID: String, paths: AppPaths) -> String {
        "theonotes.spotlight.\(libraryID(for: paths)).\(noteID)"
    }

    /// The note an index identifier of this library names; nil for another library's and for anything else.
    public static func noteID(from identifier: String, paths: AppPaths) -> String? {
        let prefix = "theonotes.spotlight.\(libraryID(for: paths))."
        guard identifier.hasPrefix(prefix) else { return nil }
        let id = String(identifier.dropFirst(prefix.count))
        guard UUID(uuidString: id) != nil else { return nil }
        return id
    }

    public static func items(notes: [Note], paths: AppPaths) -> [NoteIndexItem] {
        let libraryID = libraryID(for: paths)
        return notes.filter { !$0.isLocked && $0.deletedAt == nil && $0.location != .trash }
            .map { NoteIndexItem($0, libraryID: libraryID) }
    }

    private init(_ note: Note, libraryID: String) {
        id = "theonotes.spotlight.\(libraryID).\(note.id)"
        self.libraryID = libraryID
        noteID = note.id
        title = String(note.title.prefix(512))
        text = String(PlainTextExport.text(note.text).prefix(100_000))
    }

    /// Every note that may be indexed. Cancellable; the parsing runs outside the read transaction.
    public static func load(database: AppDatabase, paths: AppPaths) throws -> [NoteIndexItem] {
        try Task.checkCancellation()
        let notes = try database.pool.read { try Note.fetchAll($0, sql: "SELECT * FROM note WHERE \(eligible)") }
        let libraryID = libraryID(for: paths)
        return try notes.map {
            try Task.checkCancellation()
            return NoteIndexItem($0, libraryID: libraryID)
        }
    }

    /// The system item; it leaves the index by itself after `lifetime` when nothing publishes it again.
    public func searchableItem(lifetime: TimeInterval) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = title
        attributes.textContent = text
        attributes.contentDescription = text
        let item = CSSearchableItem(uniqueIdentifier: id, domainIdentifier: libraryID, attributeSet: attributes)
        item.expirationDate = Date.now.addingTimeInterval(lifetime)
        return item
    }
}
