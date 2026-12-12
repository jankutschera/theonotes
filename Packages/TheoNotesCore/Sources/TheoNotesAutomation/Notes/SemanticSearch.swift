// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import TheoNotesCore
import Foundation
import GRDB

/// `search --semantic` and the MCP `semantic` argument: notes related in meaning to the query,
/// read from the index the app keeps (`SemanticIndex`). The tool never builds or changes it.
enum SemanticSearch {
    /// The embedder both tools use; tests replace it with a deterministic one.
    nonisolated(unsafe) static var embedder: any SemanticEmbedder = NLSentenceEmbedder()

    /// How many related notes follow the exact matches when the caller sets no limit.
    static let defaultCount = 10

    /// Throws a usage error when no index exists (the feature is off, or has not run yet).
    static func openIndex(_ library: AutomationLibrary) throws(AutomationError) -> SemanticIndex {
        guard SemanticIndex.exists(at: library.paths.semanticIndex) else {
            throw AutomationError(
                code: .usage,
                message: "No semantic index. Turn on On-device intelligence in the app's settings and let it finish indexing.")
        }
        do { return try SemanticIndex(url: library.paths.semanticIndex) } catch {
            throw AutomationError(code: .libraryUnavailable, message: "The semantic index cannot be read: \(error.localizedDescription)")
        }
    }

    /// The related notes that follow `exact` (a page of exact matches): none when the page is already
    /// full or this is not the first page; at most `limit - exact.count` otherwise. Locked notes never.
    static func related(
        query: String, after exact: [Note], limit: Int?, offset: Int, location: LocationFilter, scope: NoteScope,
        index: SemanticIndex, embedder: any SemanticEmbedder = SemanticSearch.embedder, db: Database
    ) throws -> [Note] {
        let room = limit.map { max($0 - exact.count, 0) } ?? defaultCount
        guard offset == 0, room > 0 else { return [] }
        // Fetch extra: scope and location drop some hits.
        let hits = try index.search(query, embedder: embedder, limit: room * 4, excluding: Set(exact.map(\.id)))
        let notes = try AutomationQueries.notes(ids: hits.map(\.noteId), location: location, scope: scope, db: db)
        return Array(notes.prefix(room))
    }
}
