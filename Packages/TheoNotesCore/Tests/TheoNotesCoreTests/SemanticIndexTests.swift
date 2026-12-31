// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import Testing
@testable import TheoNotesCore

/// Maps a text to a vector by topic keywords, so "meaning" is deterministic: no model needed.
struct TopicEmbedder: SemanticEmbedder {
    var identifier = "topic/1"
    let topics = ["cat", "invoice", "recipe"]
    func embed(_ text: String, language: String?) -> SemanticVector? {
        let lower = text.lowercased()
        let values = topics.map { lower.contains($0) ? Float(1) : 0.05 }
        return SemanticMath.normalized(values).map { SemanticVector(language: "en", values: $0) }
    }
}

/// Takes its time over one note and says whether it started and finished.
final class SlowEmbedder: SemanticEmbedder, @unchecked Sendable {
    private let lock = NSLock()
    private var states = (started: false, finished: false)
    var started: Bool { lock.withLock { states.started } }
    var finished: Bool { lock.withLock { states.finished } }
    var identifier: String { "slow" }
    func embed(_ text: String, language: String?) -> SemanticVector? {
        lock.withLock { states.started = true }
        Thread.sleep(forTimeInterval: 0.3)
        lock.withLock { states.finished = true }
        return nil
    }
}

@Suite struct SemanticIndexTests {
    let db: AppDatabase
    let store: NoteStore
    let tmp: TempPaths
    let index: SemanticIndex
    let embedder = TopicEmbedder()

    init() throws {
        tmp = try TempPaths()
        db = try AppDatabase.inMemory()
        store = NoteStore(db: db, notifier: nil, paths: tmp.paths)
        index = try SemanticIndex()
    }

    @Test func relatedNotesComeBackBestFirstAndExcludeWhatTheCallerShows() async throws {
        let cat = try store.create(text: "# Whiskers\nMy cat sleeps all day")
        let bill = try store.create(text: "# Bill\nInvoice for March")
        try await index.sync(with: db, embedder: embedder)
        let hits = try index.search("cat", embedder: embedder)
        #expect(hits.map(\.noteId) == [cat.id])
        #expect(try index.search("invoice", embedder: embedder, excluding: [bill.id]).isEmpty)
    }

    @Test func lockedTrashedAndDeletedNotesAreNeverIndexed() async throws {
        let locked = try store.create(text: "# Secret cat\nsecret")
        let trashed = try store.create(text: "# Old cat\nold")
        let kept = try store.create(text: "# Cat\nkept")
        try await db.pool.write { try $0.execute(sql: "UPDATE note SET isLocked = 1 WHERE id = ?", arguments: [locked.id]) }
        try store.trash([trashed.id])
        try await index.sync(with: db, embedder: embedder)
        #expect(try index.count() == 1)
        #expect(try index.search("cat", embedder: embedder).map(\.noteId) == [kept.id])
    }

    @Test func aNoteThatBecomesLockedLosesItsRowAtTheNextSync() async throws {
        let note = try store.create(text: "# Cat\nbody")
        try await index.sync(with: db, embedder: embedder)
        #expect(try index.count() == 1)
        try await db.pool.write { try $0.execute(sql: "UPDATE note SET isLocked = 1 WHERE id = ?", arguments: [note.id]) }
        let report = try await index.sync(with: db, embedder: embedder)
        #expect(report.removed == 1)
        #expect(try index.count() == 0)
    }

    @Test func syncIsIncremental() async throws {
        let note = try store.create(text: "# Cat\nbody")
        _ = try store.create(text: "# Bill\ninvoice")
        #expect(try await index.sync(with: db, embedder: embedder).embedded == 2)
        #expect(try await index.sync(with: db, embedder: embedder).embedded == 0)
        _ = try store.updateText(id: note.id, text: "# Recipe\nsoup", expectedRevision: note.revision)
        #expect(try await index.sync(with: db, embedder: embedder).embedded == 1)
        #expect(try index.search("recipe", embedder: embedder).map(\.noteId) == [note.id])
        #expect(try index.search("cat", embedder: embedder).isEmpty)
    }

    @Test func aNewEmbedderRebuildsTheIndex() async throws {
        _ = try store.create(text: "# Cat\nbody")
        try await index.sync(with: db, embedder: embedder)
        var next = embedder
        next.identifier = "topic/2"
        #expect(try await index.sync(with: db, embedder: next).embedded == 1)
    }

    @Test func aCancelledSyncKeepsWhatItCommitted() async throws {
        for i in 0..<5 { _ = try store.create(text: "# Cat \(i)\nbody") }
        let index = index, db = db, embedder = embedder
        let task = Task { try await index.sync(with: db, embedder: embedder, batch: 2) }
        task.cancel()
        _ = try? await task.value
        // Whatever ran is intact; a second run completes the rest.
        try await index.sync(with: db, embedder: embedder)
        #expect(try index.count() == 5)
    }

    @Test func clearEmptiesTheIndex() async throws {
        _ = try store.create(text: "# Cat\nbody")
        try await index.sync(with: db, embedder: embedder)
        try index.clear()
        #expect(try index.count() == 0)
        #expect(try index.search("cat", embedder: embedder).isEmpty)
    }

    @Test func indexFileSurvivesReopenAndCorruptFileIsReplaced() async throws {
        let url = tmp.paths.semanticIndex
        _ = try store.create(text: "# Cat\nbody")
        do {
            let first = try SemanticIndex(url: url)
            try await first.sync(with: db, embedder: embedder)
        }
        #expect(try SemanticIndex(url: url).count() == 1)
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        try Data("not a database".utf8).write(to: url)
        #expect(try SemanticIndex(url: url).count() == 0)
    }

    @Test func chunkingKeepsTheStartOfALongNoteAndSkipsBlankLines() {
        let long = (0..<400).map { "line \($0)" }.joined(separator: "\n\n")
        let chunks = NLSentenceEmbedder.chunks(of: long)
        #expect(chunks.count == 6)
        #expect(chunks.allSatisfy { $0.count <= 500 })
        #expect(chunks[0].hasPrefix("line 0"))
        #expect(NLSentenceEmbedder.chunks(of: "  \n\n ").isEmpty)
    }

    @Test func realEmbedderRelatesSynonymsOnThisDevice() throws {
        let embedder = NLSentenceEmbedder()
        guard let dog = embedder.embed("a puppy plays in the garden", language: "en"),
            let cat = embedder.embed("my kitten sleeps on the sofa", language: "en"),
            let tax = embedder.embed("quarterly tax return deadline", language: "en")
        else { return }  // no English model on this machine: nothing to check
        func dot(_ a: SemanticVector, _ b: SemanticVector) -> Float { zip(a.values, b.values).reduce(0) { $0 + $1.0 * $1.1 } }
        #expect(dot(dog, cat) > dot(dog, tax))
    }

    @Test(.tags(.perf), PerfGate.onlyInPerfPass) func testPerfRankingTwentyThousandNotes() {
        let dimension = 512
        var matrix = SemanticIndex.Matrix(dimension: dimension)
        for i in 0..<20_000 {
            matrix.ids.append("n\(i)")
            matrix.flat += (0..<dimension).map { _ in Float.random(in: -1...1) }
        }
        let query = SemanticMath.normalized((0..<dimension).map { _ in Float.random(in: -1...1) })!
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = SemanticIndex.rank(query, in: matrix, floor: 0.2, excluding: []) }
        print("[perf] semantic rank, 20,000 notes x 512 dimensions: \(elapsed)")
        #expect(elapsed < .milliseconds(250))
    }

    // MARK: service

    @Test func serviceListsRelatedNotesOfTheScopeAndDeletesTheFileWhenTurnedOff() async throws {
        let cat = try store.create(text: "# Cat\nbody")
        let service = SemanticService(library: db, paths: tmp.paths, embedder: embedder, quietPeriod: .milliseconds(50))
        await service.setEnabled(true)
        await service.waitForSync()
        // Operators are not meaning: `#foo` is dropped, `cat` is searched.
        let related = await service.relatedItems(
            to: "cat #foo", in: .notes, sort: .modifiedDescending, excluding: ["exact"], now: .now, calendar: .current)
        #expect(related.map(\.id) == [cat.id])
        let exact = await service.relatedItems(
            to: "cat", in: .notes, sort: .modifiedDescending, excluding: [cat.id], now: .now, calendar: .current)
        #expect(exact.isEmpty)
        let operatorsOnly = await service.relatedItems(
            to: "#foo @today", in: .notes, sort: .modifiedDescending, excluding: ["exact"], now: .now, calendar: .current)
        #expect(operatorsOnly.isEmpty)
        #expect(FileManager.default.fileExists(atPath: tmp.paths.semanticIndex.path))
        await service.setEnabled(false)
        #expect(!FileManager.default.fileExists(atPath: tmp.paths.semanticIndex.path))
        let off = await service.relatedItems(
            to: "cat", in: .notes, sort: .modifiedDescending, excluding: ["exact"], now: .now, calendar: .current)
        #expect(off.isEmpty)
    }

    @Test func aShutDownServiceStaysOffAndKeepsItsIndexFile() async throws {
        let service = SemanticService(library: db, paths: tmp.paths, embedder: embedder, quietPeriod: .milliseconds(50))
        await service.setEnabled(true)
        await service.shutdown()
        await service.setEnabled(true)
        #expect(await !service.isEnabled)
        #expect(FileManager.default.fileExists(atPath: tmp.paths.semanticIndex.path))
    }

    /// `MobileLibrary.close()` queues a `stop()` that can run before the awaited `shutdown()`.
    @Test func shutdownWaitsForASyncThatAnEarlierStopCancelled() async throws {
        _ = try store.create(text: "# Cat\nbody")
        let slow = SlowEmbedder()
        let service = SemanticService(library: db, paths: tmp.paths, embedder: slow)
        await service.setEnabled(true)
        while !slow.started { try await Task.sleep(for: .milliseconds(5)) }
        await service.stop()
        await service.shutdown()
        #expect(slow.finished)
    }

    @Test func noRelatedNotesWhenTheSearchHasNoExactMatch() async throws {
        let cat = try store.create(text: "# Cat\nbody")
        let other = try store.create(text: "# Cat two\nbody")
        let service = SemanticService(library: db, paths: tmp.paths, embedder: embedder, quietPeriod: .milliseconds(50))
        await service.setEnabled(true)
        await service.waitForSync()
        // No exact match (nothing excluded): related notes would be unrelated notes under an empty state.
        let none = await service.relatedItems(
            to: "cat", in: .notes, sort: .modifiedDescending, excluding: [], now: .now, calendar: .current)
        #expect(none.isEmpty)
        // With one exact match the same query lists the other related note.
        let some = await service.relatedItems(
            to: "cat", in: .notes, sort: .modifiedDescending, excluding: [cat.id], now: .now, calendar: .current)
        #expect(some.map(\.id) == [other.id])
    }

    @Test func serviceCatchesUpAfterTheLibraryChanges() async throws {
        let service = SemanticService(library: db, paths: tmp.paths, embedder: embedder, quietPeriod: .milliseconds(50))
        await service.setEnabled(true)
        await service.waitForSync()
        let before = await service.syncCount
        let note = try store.create(text: "# Invoice\nMarch")
        for _ in 0..<100 where await service.syncCount == before { try await Task.sleep(for: .milliseconds(50)) }
        await service.waitForSync()
        let related = await service.relatedItems(
            to: "invoice", in: .notes, sort: .modifiedDescending, excluding: ["exact"], now: .now, calendar: .current)
        #expect(related.map(\.id) == [note.id])
        await service.stop()
    }

    @Test func serviceIndexesANoteAnotherConnectionWritesWithoutARestart() async throws {
        let channel = ChangeNotifier(name: "com.truebrewbirdie.theonotes.test.\(UUID().uuidString)")
        let service = SemanticService(
            library: try AppDatabase(path: tmp.paths.database), paths: tmp.paths, embedder: embedder,
            quietPeriod: .milliseconds(50), notifier: channel)
        await service.setEnabled(true)
        await service.waitForSync()
        let before = await service.syncCount
        // The CLI / MCP server: its own connection, its own store, the same library file.
        let other = NoteStore(db: try AppDatabase(path: tmp.paths.database), notifier: channel, paths: tmp.paths)
        let note = try other.create(text: "# Invoice\nMarch")
        for _ in 0..<100 where await service.syncCount == before { try await Task.sleep(for: .milliseconds(50)) }
        await service.waitForSync()
        let related = await service.relatedItems(
            to: "invoice", in: .notes, sort: .modifiedDescending, excluding: ["exact"], now: .now, calendar: .current)
        #expect(related.map(\.id) == [note.id])
        await service.stop()
    }
}
