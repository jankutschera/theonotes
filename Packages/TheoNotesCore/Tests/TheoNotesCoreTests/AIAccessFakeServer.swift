// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
@testable import TheoNotesCore

/// An in-memory AI access service with the rules of the wire protocol: one scope row with a version,
/// a copy that refuses a stale scope version or epoch, and a size cap. Several "devices" share one.
actor FakeAIAccessServer {
    struct Entry { var v: String; var iv: Data; var ct: Data }
    private(set) var scopeRow: AIAccessScopeRow?
    private(set) var notes: [String: Entry] = [:]
    var epoch = 1
    var capBytes = 20_000_000
    var maxNotes = 10_000
    var failNextScopeRead = false
    /// Uploads fail with a network error once this many notes were stored.
    var failPutsAfter: Int?
    private(set) var deleteCount = 0
    private(set) var putCount = 0

    init(epoch: Int = 1) { self.epoch = epoch }

    func setCap(_ bytes: Int) { capBytes = bytes }
    func setMaxNotes(_ n: Int) { maxNotes = n }
    func failScopeRead() { failNextScopeRead = true }
    func failPuts(after count: Int?) { failPutsAfter = count }
    func dropScope() { scopeRow = nil }
    /// The key change of the service: a new epoch, and every copy row is gone.
    func bumpEpoch() -> Int { epoch += 1; notes = [:]; return epoch }
    func plantNote(id: String, v: String = "planted") { notes[id] = Entry(v: v, iv: Data(), ct: Data(count: 16)) }

    func readScope() throws -> AIAccessScopeRow? {
        if failNextScopeRead { failNextScopeRead = false; throw AIAccessTransportError.network }
        return scopeRow
    }

    func writeScope(_ row: AIAccessScopeRow, ifVersion: Int) throws -> Int {
        guard row.epoch == epoch else { throw AIAccessTransportError.epochMismatch }
        let current = scopeRow?.version ?? 0
        guard ifVersion == current else {
            guard let scopeRow else { throw AIAccessTransportError.versionConflict(current: AIAccessScopeRow(version: 0, epoch: epoch, iv: Data(), ct: Data())) }
            throw AIAccessTransportError.versionConflict(current: scopeRow)
        }
        scopeRow = AIAccessScopeRow(version: current + 1, epoch: row.epoch, iv: row.iv, ct: row.ct)
        return current + 1
    }

    func listVersions() -> (epoch: Int, scopeVersion: Int, notes: [String: String], bytes: Int) {
        (epoch, scopeRow?.version ?? 0, notes.mapValues(\.v), notes.values.reduce(0) { $0 + $1.ct.count + 256 })
    }

    func putNote(id: String, v: String, iv: Data, ct: Data, epoch: Int, scopeVersion: Int) throws {
        if let limit = failPutsAfter, putCount >= limit { throw AIAccessTransportError.network }
        guard epoch == self.epoch else { throw AIAccessTransportError.epochMismatch }
        guard scopeVersion == scopeRow?.version else { throw AIAccessTransportError.scopeChanged }
        guard ct.count <= 1_400_000 else { throw AIAccessTransportError.noteTooLarge }
        let others = notes.filter { $0.key != id }.values
        guard others.count + 1 <= maxNotes, others.reduce(0, { $0 + $1.ct.count + 256 }) + ct.count + 256 <= capBytes else {
            throw AIAccessTransportError.tooLarge
        }
        notes[id] = Entry(v: v, iv: iv, ct: ct)
        putCount += 1
    }

    func deleteNote(id: String, scopeVersion: Int) throws {
        guard scopeVersion == scopeRow?.version else { throw AIAccessTransportError.scopeChanged }
        notes[id] = nil
        deleteCount += 1
    }
}

/// One device's connection to the fake. `hook` runs before every call, so a test can change the world
/// (for example the scope on another device) in the middle of a run.
struct FakeAIAccessTransport: AIAccessTransport {
    let server: FakeAIAccessServer
    var beforeCall: (@Sendable (String) async -> Void)? = nil

    func scope() async throws -> AIAccessScopeRow? { await beforeCall?("scope"); return try await server.readScope() }
    func putScope(_ row: AIAccessScopeRow, ifVersion: Int) async throws -> Int {
        try await server.writeScope(row, ifVersion: ifVersion)
    }
    func versions() async throws -> (epoch: Int, scopeVersion: Int, notes: [String: String], bytes: Int) {
        await beforeCall?("versions"); return await server.listVersions()
    }
    func put(id: String, v: String, iv: Data, ct: Data, epoch: Int, scopeVersion: Int) async throws {
        await beforeCall?("put"); try await server.putNote(id: id, v: v, iv: iv, ct: ct, epoch: epoch, scopeVersion: scopeVersion)
    }
    func delete(id: String, scopeVersion: Int) async throws {
        await beforeCall?("delete"); try await server.deleteNote(id: id, scopeVersion: scopeVersion)
    }
}
