// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation
import GRDB

public enum AIAccessSkipReason: Equatable, Sendable {
    /// No scope row, a network error, a scope that does not open, or another epoch: the run did nothing.
    case scopeUnreadable
    /// The scope changed again after the restart.
    case scopeChanged
    case epochMismatch
}

public struct AIAccessReport: Equatable, Sendable {
    public var uploaded = 0
    public var deleted = 0
    public var unchanged = 0
    public var bytes = 0
    public var tooLarge = false
    public var skipped: AIAccessSkipReason?
}

public enum AIAccessScopeChange: Equatable, Sendable {
    case saved(version: Int)
    case conflict(current: AIAccessScope, version: Int)
}

/// Keeps the AI copy of one library current under the account's one shared scope.
public final class AIAccessReconciler: Sendable {
    private let db: AppDatabase
    private let keys: AIAccessKeys
    private let epoch: Int
    private let transport: any AIAccessTransport

    public init(db: AppDatabase, keys: AIAccessKeys, epoch: Int, transport: any AIAccessTransport) {
        self.db = db; self.keys = keys; self.epoch = epoch; self.transport = transport
    }

    /// Saves a new scope if nobody changed it since `version`; otherwise returns the stored one.
    public func changeScope(_ scope: AIAccessScope, basedOn version: Int) async throws -> AIAccessScopeChange {
        let key = keys.copyKey(epoch: epoch)
        let sealed = try AIAccessSeal.sealScope(scope, key: key, account: keys.accountId)
        do {
            let saved = try await transport.putScope(AIAccessScopeRow(version: version, epoch: epoch, iv: sealed.iv, ct: sealed.ct), ifVersion: version)
            return .saved(version: saved)
        } catch AIAccessTransportError.versionConflict(let current) {
            let theirs = try AIAccessSeal.openScope(iv: current.iv, ct: current.ct, key: keys.copyKey(epoch: current.epoch), account: keys.accountId)
            return .conflict(current: theirs, version: current.version)
        }
    }

    /// `uploads: false` only takes notes out of the copy (locked, trashed, deleted, out of scope): safe from a library that
    /// may be behind, which must not upload.
    public func run(uploads: Bool = true) async throws -> AIAccessReport {
        var attempt = 0
        while true {
            do { return try await runOnce(uploads: uploads) } catch AIAccessTransportError.scopeChanged {
                attempt += 1
                if attempt > 1 { return AIAccessReport(skipped: .scopeChanged) }
            }
        }
    }

    private func runOnce(uploads: Bool) async throws -> AIAccessReport {
        // 1. The scope decides everything; if it cannot be read, nothing happens.
        let row: AIAccessScopeRow?
        do { row = try await transport.scope() } catch { return AIAccessReport(skipped: .scopeUnreadable) }
        guard let row else { return AIAccessReport(skipped: .scopeUnreadable) }
        guard row.epoch == epoch else { return AIAccessReport(skipped: .epochMismatch) }
        let key = keys.copyKey(epoch: epoch)
        guard let scope = try? AIAccessSeal.openScope(iv: row.iv, ct: row.ct, key: key, account: keys.accountId) else {
            return AIAccessReport(skipped: .scopeUnreadable)
        }
        let remote = try await transport.versions()
        guard remote.epoch == epoch else { return AIAccessReport(skipped: .epochMismatch) }
        guard remote.scopeVersion == row.version else { throw AIAccessTransportError.scopeChanged }

        let library = try readLibrary(scope: scope)
        var report = AIAccessReport()

        // 2. Upload what differs.
        var matched: [String] = []
        do {
            for note in (uploads ? library.eligible : []) {
                let sealed = try AIAccessSeal.seal(note, key: key, account: keys.accountId)
                if remote.notes[note.id] == sealed.v {
                    report.unchanged += 1
                } else {
                    do {
                        try await transport.put(id: note.id, v: sealed.v, iv: sealed.iv, ct: sealed.ct, epoch: epoch, scopeVersion: row.version)
                        try remember([note.id])
                        report.uploaded += 1
                    } catch AIAccessTransportError.noteTooLarge {
                        continue   // one note the service refuses never blocks the others or deletes anything
                    } catch AIAccessTransportError.tooLarge {
                        report.tooLarge = true
                        try remember(matched)
                        return report
                    }
                }
                matched.append(note.id)
            }
        } catch {
            // A failed upload must not make the notes that already reached the service unknown: a note deleted later
            // would otherwise stay readable for the AI app.
            try? remember(matched)
            throw error
        }
        try remember(matched)

        // 3. Delete only what this device knows is gone from the scope.
        let known = try knownIDs()
        let eligible = Set(library.eligible.map(\.id))
        for id in remote.notes.keys.sorted() where !eligible.contains(id) {
            let localButOut = library.present.contains(id)
            let knownAndGone = known.contains(id) && !library.present.contains(id)
            guard localButOut || knownAndGone else { continue }
            try await transport.delete(id: id, scopeVersion: row.version)
            report.deleted += 1
        }
        try forget(remote.notes.keys.filter { !eligible.contains($0) && !library.present.contains($0) && known.contains($0) })
        report.bytes = try await transport.versions().bytes
        return report
    }

    // MARK: Library

    private struct Library {
        var eligible: [AIAccessNote]
        /// Every note id in the library (also locked, trashed or deleted-marked ones).
        var present: Set<String>
    }

    private func readLibrary(scope: AIAccessScope) throws -> Library {
        let only = Self.keys(scope.onlyTags), exclude = Self.keys(scope.excludeTags)
        return try db.pool.read { db in
            var eligible: [AIAccessNote] = []
            var present = Set<String>()
            for note in try Note.fetchAll(db, sql: "SELECT * FROM note ORDER BY id") {
                present.insert(note.id)
                guard note.deletedAt == nil, !note.isLocked, note.location != .trash else { continue }
                let carried = Set(try String.fetchAll(db, sql: """
                    SELECT t.pathKey FROM note_tag nt JOIN tag t ON t.id = nt.tagId WHERE nt.noteId = ?
                    """, arguments: [note.id]))
                if !scope.allNotes, carried.isDisjoint(with: only) { continue }
                if !carried.isDisjoint(with: exclude) { continue }
                let direct = try String.fetchAll(db, sql: """
                    SELECT t.displayPath FROM note_tag nt JOIN tag t ON t.id = nt.tagId
                    WHERE nt.noteId = ? AND nt.isDirect = 1 ORDER BY t.displayPath
                    """, arguments: [note.id])
                eligible.append(AIAccessNote(
                    id: note.id, title: note.title, text: note.text, tags: direct,
                    created: note.createdAt.ISO8601Format(), modified: note.modifiedAt.ISO8601Format()).fitted())
            }
            return Library(eligible: eligible, present: present)
        }
    }

    /// Canonical tag keys as the tag table stores them: no `#`, no surrounding whitespace.
    private static func keys(_ tags: [String]) -> Set<String> {
        let noise = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "#"))
        return Set(tags.map { CanonicalKey.make($0.trimmingCharacters(in: noise)) }.filter { !$0.isEmpty })
    }

    // MARK: Known ids

    private func knownIDs() throws -> Set<String> {
        Set(try db.pool.read { try String.fetchAll($0, sql: "SELECT id FROM ai_copy_known") })
    }

    private func remember(_ ids: [String]) throws {
        try db.pool.write { db in
            for id in ids { try db.execute(sql: "INSERT OR IGNORE INTO ai_copy_known (id) VALUES (?)", arguments: [id]) }
        }
    }

    private func forget(_ ids: [String]) throws {
        try db.pool.write { db in
            for id in ids { try db.execute(sql: "DELETE FROM ai_copy_known WHERE id = ?", arguments: [id]) }
        }
    }
}
