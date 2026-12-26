// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation
import GRDB

/// What the device needs from the service to take over the notes an AI app wrote.
public protocol AIAccessInboxTransport: Sendable {
    func claimInbox(device: String, max: Int) async throws -> [AIAccessInboxItem]
    func ack(device: String, ids: [String]) async throws
    /// The epoch the service holds now, nil when AI access is off.
    func currentEpoch() async throws -> Int?
}

/// Raises the epoch on the service.
public protocol AIAccessKeyChanging: Sendable {
    func changeKey() async throws -> Int
}

extension AIAccessHTTPTransport: AIAccessInboxTransport, AIAccessKeyChanging {
    public func currentEpoch() async throws -> Int? { try await scope()?.epoch }
}

/// What an AI app asked for, as sealed into one inbox item.
struct AIAccessInboxPayload: Codable, Equatable {
    var op: String
    var client: String
    var title: String?
    var text: String?
    var tags: [String]?
    var noteId: String?
    var baseText: String?
    var newText: String?
}

public enum AIAccessInboxError: Error, Equatable, LocalizedError {
    case tryAgainInAFewMinutes
    public var errorDescription: String? { "Notes from AI apps are still being delivered. Try again in a few minutes." }
}

public struct AIAccessInboxResult: Equatable, Sendable {
    public var applied = 0
    /// Items that could not be opened or understood: acknowledged so they do not return, and they never change a note.
    public var skipped = 0
}

/// Applies the writes of AI apps to this library, exactly once even with several devices online:
/// the service leases each item to one device, a created note has an id derived from the item, and an
/// append carries the text it was based on.
public final class AIAccessInbox: Sendable {
    private let db: AppDatabase
    private let store: NoteStore
    private let keys: AIAccessKeys
    private let epoch: Int
    private let device: String
    private let transport: any AIAccessInboxTransport
    private let now: @Sendable () -> Date
    private let pause: @Sendable (TimeInterval) async throws -> Void

    /// `now` and `pause` exist so tests can run the waiting of a key change on a fake clock.
    public init(db: AppDatabase, store: NoteStore, keys: AIAccessKeys, epoch: Int, device: String, transport: any AIAccessInboxTransport,
                now: @escaping @Sendable () -> Date = { Date() },
                pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.db = db; self.store = store; self.keys = keys; self.epoch = epoch; self.device = device; self.transport = transport
        self.now = now; self.pause = pause
    }

    /// A lease lasts 120 seconds; the key change waits a little longer than that for an entry another device holds.
    static let keyChangeWait: TimeInterval = 150
    static let keyChangeStep: TimeInterval = 10

    /// Claims and applies items until none is waiting. Returns how many notes were written or changed.
    @discardableResult public func apply() async throws -> Int { try await drain().applied }

    /// Like `apply`, also counting the items that were skipped.
    public func drain() async throws -> AIAccessInboxResult {
        var total = AIAccessInboxResult()
        while true {
            let items = try await transport.claimInbox(device: device, max: 50)
            if items.isEmpty { return total }
            var done: [String] = []
            var skippedHere = 0
            for item in items {
                switch try applyOne(item) {
                case .applied: total.applied += 1
                case .alreadyApplied: break
                case .skipped: total.skipped += 1; skippedHere += 1
                }
                done.append(item.id)
            }
            // An item sealed under another epoch looks unreadable here. Acknowledging it would delete a valid write, so
            // when anything could not be opened the epoch must still be ours; otherwise nothing of this batch is acknowledged.
            if skippedHere > 0, try await transport.currentEpoch() != epoch { throw AIAccessTransportError.epochMismatch }
            // The local writes are committed; only now does the service forget the items.
            try await transport.ack(device: device, ids: done)
        }
    }

    /// Key change: everything waiting is applied first. If that fails, the key is not changed and nothing is lost.
    /// The service refuses while any entry waits, also one leased by another device; then the entries are applied
    /// again and the call is retried until the longest lease must have ended.
    public func changeKey(using service: any AIAccessKeyChanging) async throws -> Int {
        let deadline = now().addingTimeInterval(Self.keyChangeWait)
        while true {
            _ = try await drain()
            do { return try await service.changeKey() } catch AIAccessTransportError.inboxNotEmpty {
                if now() >= deadline { throw AIAccessInboxError.tryAgainInAFewMinutes }
                try await pause(Self.keyChangeStep)
            }
        }
    }

    // MARK: One item

    private enum Outcome { case applied, alreadyApplied, skipped }

    private func applyOne(_ item: AIAccessInboxItem) throws -> Outcome {
        if try db.pool.read({ try Self.isApplied(item.id, in: $0) }) { return .alreadyApplied }
        guard let plain = try? AIAccessSeal.openInbox(iv: item.iv, ct: item.ct, key: keys.copyKey(epoch: epoch), account: keys.accountId, inboxId: item.id),
              let payload = try? JSONDecoder().decode(AIAccessInboxPayload.self, from: plain) else { return .skipped }
        let stamp = Date(timeIntervalSince1970: TimeInterval(item.created))
        let id = AIAccessKeys.inboxNoteID(inboxId: item.id)
        let apply: (Database) throws -> Void
        switch payload.op {
        case "create":
            guard let title = payload.title, let text = payload.text else { return .skipped }
            apply = { try Self.create(id: id, title: title, text: text, tags: payload.tags ?? [], at: stamp, in: $0) }
        case "append":
            guard let noteId = payload.noteId, let base = payload.baseText, let new = payload.newText else { return .skipped }
            apply = { try Self.append(to: noteId, base: base, new: new, client: payload.client, fallbackId: id, at: stamp, in: $0) }
        default:
            return .skipped
        }
        // The note change and the applied marker commit together: a stop in between cannot leave a change without
        // its marker, which would apply the item a second time after the person removed what it added.
        let outcome: Outcome = try store.write { db in
            if try Self.isApplied(item.id, in: db) { return .alreadyApplied }
            try apply(db)
            try db.execute(sql: "INSERT OR IGNORE INTO ai_inbox_applied (id) VALUES (?)", arguments: [item.id])
            return .applied
        }
        return outcome
    }

    private static func isApplied(_ id: String, in db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM ai_inbox_applied WHERE id = ?)", arguments: [id]) == true
    }

    private static func create(id: String, title: String, text: String, tags: [String], at stamp: Date, in db: Database) throws {
        // Also a note in Trash or marked deleted counts: the id was used, so the item is done.
        guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM note WHERE id = ?)", arguments: [id]) != true else { return }
        let tokens = tags.compactMap { try? NoteStore.tagToken($0).token }
        let body = ["# " + title, text, tokens.joined(separator: " ")].filter { !$0.isEmpty }.joined(separator: "\n\n")
        _ = try NoteStore.insert(id: id, text: body, now: stamp, in: db)
    }

    private static func append(to noteId: String, base: String, new: String, client: String, fallbackId: String, at stamp: Date, in db: Database) throws {
        let block = Self.block(base: base, new: new)
        // The target is gone, unreadable or read-only: keep what the AI app wrote as a new note.
        guard let note = try Note.fetchOne(db, key: noteId), note.deletedAt == nil, !note.isLocked, !note.isReadOnly else {
            return try create(id: fallbackId, title: "Added by \(client)", text: block, tags: [], at: stamp, in: db)
        }
        // Read and write happen in one transaction, so no other writer can change the note in between;
        // the revision check stays as the store's own guard.
        let current = note.text
        if TextNormalization.identical(current, new) { return }
        let merged: String
        if TextNormalization.identical(current, base) {
            merged = new
        } else {
            switch ThreeWayMerge.merge(base: base, local: current, remote: new) {
            case .clean(let text): merged = text
            case .conflict: merged = current.contains(block) ? current : current + "\n\n" + block
            }
        }
        if merged == current { return }
        _ = try NoteStore.writeText(id: noteId, text: merged, expectedRevision: note.revision, now: stamp, in: db)
    }

    /// The text the AI app added: `new` is `base` + blank line + the block.
    static func block(base: String, new: String) -> String {
        guard new.hasPrefix(base) else { return new }
        return String(new.dropFirst(base.count)).trimmingCharacters(in: .newlines)
    }
}
