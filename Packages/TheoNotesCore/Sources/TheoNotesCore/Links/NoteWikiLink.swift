// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB

extension NoteStore {
    /// Why a note has no wiki link to copy.
    public enum NoteLinkFailure: Error, Equatable, Sendable {
        /// The note has no title, so no `[[Title]]` names it.
        case untitled
        /// The note is in the Trash or gone: R16 does not resolve links to it.
        case unavailable
        /// Another note with the same title wins the link (R16: newest first), so `[[Title]]` would open that one.
        case shadowed
        /// The title cannot be written in a link: `[`, `]` or `|` (no escape exists).
        case unspellable
    }

    /// `[[Title]]` for Copy Wiki Link: the link that opens exactly this note when pasted into any note
    /// (`WikiLinkResolver`'s rule, so it is built only if it parses back to this note's title key and
    /// resolves here). With `heading`, `[[Title/Heading]]` (`headingLink`).
    public func wikiLink(noteId: String, heading: HeadingRef? = nil) throws -> Result<String, NoteLinkFailure> {
        try db.pool.read { db in
            guard let note = try Note.fetchOne(db, key: noteId), note.location != .trash, note.deletedAt == nil else {
                return .failure(.unavailable)
            }
            guard !note.title.isEmpty else { return .failure(.untitled) }
            guard try Self.resolvedLinkTargetId(key: TitleKey.make(note.title), in: db) == noteId else {
                return .failure(.shadowed)
            }
            if let heading {
                let earlier = NoteParser.metadata(for: note.text).headings.prefix { $0.line < heading.line }.map(\.text)
                switch Self.headingLink(forTitle: note.title, heading: heading.text, earlierHeadings: earlier) {
                case .success(let link): return .success(link)
                case .failure(.untitled): return .failure(.untitled)
                case .failure(.repeated), .failure(.unspellable): return .failure(.unspellable)
                }
            }
            guard let link = Self.mentionLink(forTitle: note.title) else { return .failure(.unspellable) }
            return .success(String(String.UnicodeScalarView(link)))
        }
    }
}
