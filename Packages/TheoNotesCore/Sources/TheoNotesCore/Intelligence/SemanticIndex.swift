// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Accelerate
import Foundation
import GRDB
import Synchronization

/// The rebuildable index behind "Related by meaning": one unit vector per readable note, in a
/// file next to (not inside) the notes database. Deleting the file is always safe.
///
/// Locked, trashed and deleted notes have no row. The app builds the index (`sync`); the command
/// line tool and the MCP server only read it (`search`).
public final class SemanticIndex: Sendable {
    public struct Hit: Sendable, Equatable {
        public var noteId: String
        public var score: Float
    }

    /// What one `sync` did.
    public struct SyncReport: Sendable, Equatable {
        public var embedded = 0
        public var removed = 0
        public var skipped = 0
    }

    /// The least cosine similarity a note needs to count as related. Apple's sentence embedding scores
    /// a clearly related short note at 0.2 to 0.35 and an unrelated one near 0.1 (measured on macOS).
    public static let defaultFloor: Float = 0.2

    private let queue: DatabaseQueue
    /// Vectors per language, loaded on the first search; nil after any change.
    private let cache = Mutex<[String: Matrix]?>(nil)

    struct Matrix: Sendable {
        var ids: [String] = []
        var flat: [Float] = []
        var dimension = 0
    }

    /// Opens (creating when missing) the index file. A file that cannot be opened is deleted once
    /// and recreated: it is only a cache.
    public init(url: URL) throws {
        do {
            queue = try Self.open(url)
        } catch {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: url.path + suffix)
            }
            queue = try Self.open(url)
        }
    }

    /// Whether the index file exists, without creating it (the command line tool asks this).
    public static func exists(at url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// For tests: an index that lives in memory.
    public init() throws { queue = try Self.configure(DatabaseQueue()) }

    private static func open(_ url: URL) throws -> DatabaseQueue {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        // The app writes while the command line tool reads: wait for a batch instead of failing.
        configuration.busyMode = .timeout(3)
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        try queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA journal_mode = WAL") }
        return try configure(queue)
    }

    private static func configure(_ queue: DatabaseQueue) throws -> DatabaseQueue {
        try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS entry (
                    noteId TEXT PRIMARY KEY, stamp TEXT NOT NULL, language TEXT NOT NULL, vector BLOB NOT NULL);
                """)
        }
        return queue
    }

    public func count() throws -> Int { try queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM entry") ?? 0 } }

    /// Removes every row (turning the feature off, or a new embedder).
    public func clear() throws {
        try queue.write { try $0.execute(sql: "DELETE FROM entry; DELETE FROM meta") }
        cache.withLock { $0 = nil }
    }

    // MARK: sync

    /// Brings the index in line with `library`: embeds notes whose text changed, drops rows of
    /// notes that are gone, locked or in the Trash. Commits every `batch` notes, so a cancelled
    /// run keeps what it did. Throws `CancellationError` when cancelled.
    @discardableResult
    public func sync(with library: AppDatabase, embedder: any SemanticEmbedder, batch: Int = 50) async throws -> SyncReport {
        var report = SyncReport()
        try adopt(embedder.identifier)
        var known = try knownStamps()
        var live = Set<String>()
        var pending: [(id: String, stamp: String, vector: SemanticVector)] = []
        // A note's revision and modification time say whether its text changed, so unchanged notes cost nothing.
        let stamps = try await library.pool.read { db in
            try Row.fetchAll(
                db, sql: "SELECT id, revision, modifiedAt FROM note WHERE deletedAt IS NULL AND NOT isLocked AND location != 'trash'"
            ).map { row -> [String] in
                let modified: Date = row["modifiedAt"]
                return [row["id"], "\(row["revision"] as Int)-\(Int(modified.timeIntervalSince1970 * 1000))"]
            }
        }
        for pair in stamps {
            try Task.checkCancellation()
            let id = pair[0], stamp = pair[1]
            live.insert(id)
            if known[id] == stamp { continue }
            let content = try await library.pool.read { db -> [String]? in
                guard let row = try Row.fetchOne(
                    db, sql: "SELECT title, text FROM note WHERE id = ? AND NOT isLocked", arguments: [id])
                else { return nil }
                return [row["title"], row["text"]]
            }
            guard let content else { live.remove(id); continue }
            guard let vector = embedder.embed(content[0] + "\n" + content[1], language: nil) else {
                report.skipped += 1
                continue
            }
            pending.append((id, stamp, vector))
            if pending.count >= batch { report.embedded += try write(pending); pending = [] }
            known[id] = stamp
            await Task.yield()
        }
        report.embedded += try write(pending)
        let gone = Set(known.keys).subtracting(live)
        report.removed = try remove(gone)
        return report
    }

    /// A different embedder than the one that made the rows: they are useless, so they go.
    private func adopt(_ identifier: String) throws {
        let stored = try queue.read { try String.fetchOne($0, sql: "SELECT value FROM meta WHERE key = 'embedder'") }
        guard stored != identifier else { return }
        try clear()
        try queue.write { try $0.execute(sql: "INSERT OR REPLACE INTO meta VALUES ('embedder', ?)", arguments: [identifier]) }
    }

    private func knownStamps() throws -> [String: String] {
        try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT noteId, stamp FROM entry").reduce(into: [:]) { $0[$1[0] as String] = $1[1] as String }
        }
    }

    private func remove(_ ids: Set<String>) throws -> Int {
        guard !ids.isEmpty else { return 0 }
        try queue.write { db in
            for id in ids { try db.execute(sql: "DELETE FROM entry WHERE noteId = ?", arguments: [id]) }
        }
        cache.withLock { $0 = nil }
        return ids.count
    }

    private func write(_ rows: [(id: String, stamp: String, vector: SemanticVector)]) throws -> Int {
        guard !rows.isEmpty else { return 0 }
        try queue.write { db in
            for row in rows {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO entry (noteId, stamp, language, vector) VALUES (?, ?, ?, ?)",
                    arguments: [row.id, row.stamp, row.vector.language, row.vector.values.withUnsafeBytes { Data($0) }])
            }
        }
        cache.withLock { $0 = nil }
        return rows.count
    }

    // MARK: search

    /// The notes closest in meaning to `query`, best first, with a similarity of at least `floor`.
    /// `excluding` leaves out notes the caller already shows (the exact matches).
    public func search(
        _ query: String, embedder: any SemanticEmbedder, limit: Int = 10, floor: Float = SemanticIndex.defaultFloor,
        excluding: Set<String> = []
    ) throws -> [Hit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let matrices = try loadMatrices()
        var hits: [Hit] = []
        for (language, matrix) in matrices where matrix.dimension > 0 {
            guard let vector = embedder.embed(trimmed, language: language), vector.values.count == matrix.dimension else { continue }
            hits += Self.rank(vector.values, in: matrix, floor: floor, excluding: excluding)
        }
        return Array(hits.sorted { $0.score > $1.score }.prefix(limit))
    }

    static func rank(_ query: [Float], in matrix: Matrix, floor: Float, excluding: Set<String>) -> [Hit] {
        let rows = matrix.ids.count
        var scores = [Float](repeating: 0, count: rows)
        // scores = matrix (rows x dimension) * query
        vDSP_mmul(matrix.flat, 1, query, 1, &scores, 1, vDSP_Length(rows), 1, vDSP_Length(matrix.dimension))
        var hits: [Hit] = []
        for (index, score) in scores.enumerated() where score >= floor && !excluding.contains(matrix.ids[index]) {
            hits.append(Hit(noteId: matrix.ids[index], score: score))
        }
        return hits
    }

    private func loadMatrices() throws -> [String: Matrix] {
        if let cached = cache.withLock({ $0 }) { return cached }
        var matrices: [String: Matrix] = [:]
        try queue.read { db in
            let cursor = try Row.fetchCursor(db, sql: "SELECT noteId, language, vector FROM entry")
            while let row = try cursor.next() {
                let id: String = row["noteId"], language: String = row["language"], data: Data = row["vector"]
                var matrix = matrices[language] ?? Matrix()
                let count = data.count / MemoryLayout<Float>.size
                if matrix.dimension == 0 { matrix.dimension = count }
                guard count == matrix.dimension else { continue }
                matrix.ids.append(id)
                data.withUnsafeBytes { matrix.flat.append(contentsOf: $0.bindMemory(to: Float.self)) }
                matrices[language] = matrix
            }
        }
        cache.withLock { $0 = matrices }
        return matrices
    }

    /// Frees the loaded vectors (low memory, or the feature turned off).
    public func dropCache() { cache.withLock { $0 = nil } }
}
