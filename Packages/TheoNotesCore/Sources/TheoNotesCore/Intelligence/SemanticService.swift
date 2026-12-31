// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB

/// Keeps the `SemanticIndex` of one library up to date in the background and answers "related by
/// meaning" for the note lists. Off until `setEnabled(true)`; turning it off deletes the index.
///
/// Everything runs on the device. A change to the library restarts a 3-second quiet timer; the
/// sync then runs at utility priority and commits in batches, so quitting loses nothing.
public actor SemanticService {
    /// How long the library stays unchanged before the index catches up.
    public static let quietPeriod: Duration = .seconds(3)
    /// The most related notes a list shows.
    public static let relatedLimit = 10

    private let library: AppDatabase
    private let url: URL
    private let embedder: any SemanticEmbedder
    private let quiet: Duration
    private let notifier: ChangeNotifier?
    private var changeToken: ObservationToken?
    private var index: SemanticIndex?
    private var observer: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var isShutDown = false
    /// Bumped by every sync that finishes; tests and the lists use it to know the index changed.
    public private(set) var syncCount = 0

    public init(
        library: AppDatabase, paths: AppPaths, embedder: any SemanticEmbedder = NLSentenceEmbedder(),
        quietPeriod: Duration = SemanticService.quietPeriod, notifier: ChangeNotifier? = nil
    ) {
        self.notifier = notifier
        self.library = library
        self.url = paths.semanticIndex
        self.embedder = embedder
        self.quiet = quietPeriod
    }

    public var isEnabled: Bool { index != nil }

    public func setEnabled(_ enabled: Bool) {
        if enabled {
            guard index == nil, !isShutDown else { return }
            guard let opened = try? SemanticIndex(url: url) else { return }
            index = opened
            scheduleSync(immediately: true)
            observeLibrary()
        } else {
            stop()
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        }
    }

    /// Stops background work (the library closes, or the feature is off). The index file stays.
    public func stop() {
        // The cancelled tasks are kept: they may still run, and `shutdown()` waits for them.
        observer?.cancel()
        changeToken?.cancel(); changeToken = nil
        syncTask?.cancel()
        index?.dropCache(); index = nil
    }

    /// Stops for good and returns when no background work is left, so the library's files can be
    /// removed. A `setEnabled(true)` that arrives later, from a task started earlier, does nothing.
    public func shutdown() async {
        isShutDown = true
        stop()
        await observer?.value
        await syncTask?.value
    }

    /// Waits for the sync that is running or scheduled (tests).
    public func waitForSync() async { await syncTask?.value }

    private func observeLibrary() {
        // The observation below sees only this connection; the CLI and MCP server write from other processes.
        changeToken = notifier?.observe { [weak self] in
            Task { await self?.scheduleSync(immediately: false) }
        }
        let pool = library.pool
        observer = Task { [weak self] in
            // Any write to the notes changes this row; locked and trashed notes count, as they leave the index.
            let observation = ValueObservation.tracking { db in
                try Row.fetchOne(db, sql: "SELECT COUNT(*) AS n, MAX(modifiedAt) AS m, SUM(isLocked) AS l, SUM(location = 'trash') AS t, SUM(deletedAt IS NOT NULL) AS d FROM note")
                    .map { "\($0["n"] as Int)/\($0["m"] as String? ?? "")/\($0["l"] as Int? ?? 0)/\($0["t"] as Int? ?? 0)/\($0["d"] as Int? ?? 0)" }
            }.removeDuplicates()
            var first = true
            do {
                for try await _ in observation.values(in: pool) {
                    if first { first = false; continue }  // the initial value: setEnabled already scheduled a sync
                    await self?.scheduleSync(immediately: false)
                }
            } catch {}
        }
    }

    private func scheduleSync(immediately: Bool) {
        guard let index else { return }
        let previous = syncTask
        previous?.cancel()
        let library = library, embedder = embedder
        let wait = immediately ? Duration.zero : quiet
        syncTask = Task(priority: .utility) { [weak self] in
            await previous?.value  // one sync at a time, so waiting for the last one waits for all
            do {
                try await Task.sleep(for: wait)
                try await index.sync(with: library, embedder: embedder)
                await self?.didSync()
            } catch {}
        }
    }

    private func didSync() { syncCount += 1 }

    // MARK: related notes

    /// The notes of `scope` closest in meaning to the free-text part of `query`, best first, minus
    /// `excluding` (the exact matches). Empty when the feature is off, the index is empty, the
    /// query has no words (only operators), or there is no exact match (`excluding` is empty): a
    /// search that finds nothing shows no notes. The command line and MCP server query the index directly.
    public func relatedItems(
        to query: String, in scope: SidebarScope, workspace: Workspace? = nil, sort: NoteSort, excluding: Set<String>,
        now: Date, calendar: Calendar, locale: Locale = .current, limit: Int = SemanticService.relatedLimit
    ) async -> [NoteListItem] {
        guard let index, !excluding.isEmpty else { return [] }
        let words = SemanticService.freeText(of: query, locale: locale)
        guard !words.isEmpty else { return [] }
        let embedder = embedder
        let ids = await Task.detached(priority: .userInitiated) {
            (try? index.search(words, embedder: embedder, limit: limit * 4, excluding: excluding)) ?? []
        }.value.map(\.noteId)
        guard !ids.isEmpty else { return [] }
        let rank = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        let listed = (try? await library.pool.read {
            try LibraryQueries.notes(in: scope, sort: sort, workspace: workspace, now: now, calendar: calendar, db: $0)
        }) ?? []
        return Array(listed.filter { rank[$0.id] != nil && !$0.isLocked }.sorted { rank[$0.id]! < rank[$1.id]! }.prefix(limit))
    }

    /// The plain words of a search query: operators (`#tag`, `@filter`, `-negated`) are not meaning.
    static func freeText(of query: String, locale: Locale = .current) -> String {
        SearchCompiler.highlightTerms(SearchParser.parse(query, locale: locale)).filter { !$0.hasPrefix("#") }
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
