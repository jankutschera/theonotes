// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB

// A file iCloud cannot hand over (a part is gone or damaged, or this device has no room for it) holds back its own note and nothing
// else. This file counts such answers, spaces the attempts out, and decides whether a first sync may switch uploads on meanwhile.

/// Which downloads failed although iCloud answered, how often, and when the next attempt is due. In memory: a relaunch tries at once.
public final class CloudUnfetchedFiles: @unchecked Sendable {
    static let givenUpAfter = 3
    static let firstPause: TimeInterval = 5
    static let longestPause: TimeInterval = 3600

    private struct Entry { var failures: Int; var nextTry: Date; var error: any Error }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private let clock: @Sendable () -> Date

    init(clock: @escaping @Sendable () -> Date = { Date() }) { self.clock = clock }

    /// iCloud was reached and the file still did not come. A network, account or server failure says nothing about the file.
    static func isAnswer(_ error: any Error) -> Bool {
        switch error {
        case is CloudBlobError: true
        case CloudPolicyError.corruptAttachment: true
        case CloudSyncError.failed(let code): code == "assetNotAvailable" || code == "assetFileNotFound"
        default: false
        }
    }

    /// The last failure while its pause runs; nil when the file may be asked for.
    func paused(_ hash: String) -> (any Error)? {
        lock.withLock { entries[hash].flatMap { $0.nextTry > clock() ? $0.error : nil } }
    }

    func failed(_ hash: String, _ error: any Error) {
        guard Self.isAnswer(error) else { return }
        lock.withLock {
            let failures = (entries[hash]?.failures ?? 0) + 1
            let pause = min(Self.longestPause, Self.firstPause * pow(2, Double(min(failures, 20) - 1)))
            entries[hash] = Entry(failures: failures, nextTry: clock().addingTimeInterval(pause), error: error)
        }
    }

    func arrived(_ hash: String) { lock.withLock { entries[hash] = nil } }

    /// The person asked for a sync: every file is tried again now. The count stays.
    func endPauses() { lock.withLock { for hash in entries.keys { entries[hash]?.nextTry = .distantPast } } }

    var givenUp: Set<String> { lock.withLock { Set(entries.filter { $0.value.failures >= Self.givenUpAfter }.keys) } }

    /// Seconds until the next file is due again; nil when none is paused.
    var nextPause: TimeInterval? {
        let now = clock()
        return lock.withLock { entries.values.map { $0.nextTry.timeIntervalSince(now) }.filter { $0 > 0 }.min() }
    }
}

/// A note that stays as it is in iCloud until one of its files can be fetched.
public struct CloudWaitingNote: Sendable, Equatable {
    public let id: String
    public let title: String
}

/// What still waits after a download.
struct CloudWaiting {
    var notes: [CloudWaitingNote] = []
    /// A first sync may switch uploads on: nothing waits, or only `notes` and what belongs to them.
    var allowsUploads = false
}

extension CloudFirstRun {
    /// The gate of a first sync. It exists because a device that publishes before it has merged what the cloud holds can send a second
    /// copy of a note or starter notes nobody asked for. A waiting version is fenced on its own (`hasPendingRemote`: neither an edit nor
    /// a deletion of that entity goes out), so a note whose file was given up, its attachments and its import references may
    /// stay behind. Everything else must be applied first.
    ///
    /// One import case stays closed: this library imported the waiting note itself, under another id. The two are only joined
    /// while uploads are off (`reconcileImport`); opening now would publish the second copy.
    static func waiting(store: CloudSyncStore, reader: CloudRemoteReader, pinner: CloudAssetPinner, givenUp: Set<String>) throws -> CloudWaiting {
        // A locked note without a password vault here cannot be opened at all and does not hold the library back; an entity fenced by
        // an unreadable record says so in its own state.
        let rows = try store.database.pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT entityType, entityId, waitingFor FROM ck_remote r WHERE (r.waitingFor IS NOT 'unlock' OR EXISTS(SELECT 1 FROM crypto_envelope)) AND NOT EXISTS(
                    SELECT 1 FROM ck_quarantine q WHERE q.entityType=r.entityType AND q.entityId=r.entityId AND q.ignoredByUser=0)
                ORDER BY recordName
                """).map { (type: $0["entityType"] as String, id: $0["entityId"] as String, waitingFor: $0["waitingFor"] as String?) }
        }
        var result = CloudWaiting(allowsUploads: rows.isEmpty)
        guard !rows.isEmpty, !givenUp.isEmpty else { return result }
        func value(_ type: SyncEntityType, _ id: String) -> SyncRemoteValue? {
            CloudReconciler.sibling(type, id, store: store, reader: reader, pinner: pinner)?.value
        }
        func hold(_ id: String, _ title: String) {
            guard !result.notes.contains(where: { $0.id == id }) else { return }
            result.notes.append(CloudWaitingNote(id: id, title: title.isEmpty ? "Untitled" : title))
        }
        let waiting = rows.filter { $0.waitingFor == CloudRemoteVersion.Waiting.dependency.rawValue }
        var excused = 0
        for row in waiting where row.type == SyncEntityType.note.rawValue {
            guard case .note(let note)? = value(.note, row.id) else { continue }
            var files = Set((note.attachmentSnapshots ?? [:]).values.map(\.blobHash))
            for id in note.attachmentIds { if case .attachment(let file)? = value(.attachment, id) { files.insert(file.blobHash) } }
            guard !files.isDisjoint(with: givenUp) else { continue }
            hold(note.id, note.title)
            excused += 1
        }
        for row in waiting where row.type == SyncEntityType.attachment.rawValue {
            guard case .attachment(let file)? = value(.attachment, row.id) else { continue }
            if givenUp.contains(file.blobHash), let title = try store.database.pool.read({ try String.fetchOne($0, sql: "SELECT title FROM note WHERE id=?", arguments: [file.noteId]) }) {
                hold(file.noteId, title)      // a new version of a file whose note is already here
            }
            if result.notes.contains(where: { $0.id == file.noteId }) { excused += 1 }
        }
        for row in waiting where row.type == SyncEntityType.externalRef.rawValue {
            guard case .externalRef(let ref)? = value(.externalRef, row.id), let note = ref.noteId, result.notes.contains(where: { $0.id == note }) else { continue }
            let importedHere = try store.database.pool.read {
                try Bool.fetchOne($0, sql: "SELECT EXISTS(SELECT 1 FROM external_ref WHERE source=? AND externalId=? AND noteId IS NOT ?)", arguments: [ref.source, ref.externalId, note])
            }
            if importedHere == false { excused += 1 }
        }
        result.allowsUploads = excused == rows.count
        return result
    }
}
