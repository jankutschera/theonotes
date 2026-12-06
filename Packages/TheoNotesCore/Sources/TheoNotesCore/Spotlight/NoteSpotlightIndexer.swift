// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import Observation

/// Where the entries go: the system index in the apps, a fake in tests.
@MainActor public protocol NoteSpotlightIndex {
    func removeAll(completion: @escaping @MainActor (Error?) -> Void)
    func index(_ entries: [NoteIndexItem], completion: @escaping @MainActor (Error?) -> Void)
}

/// The open library an indexer follows.
@MainActor public protocol NoteSpotlightLibrary: AnyObject {
    var database: AppDatabase { get }
    var paths: AppPaths { get }
    /// The database may be read (the library is not closed).
    var spotlightReadable: Bool { get }
    /// Note content may be in the index now: false under App Lock and while the library is closing or busy.
    var spotlightAllowed: Bool { get }
}

/// One process-wide owner of an app's index (iPhone, iPad and Mac). Clear requests are submitted synchronously;
/// Core Spotlight journals them asynchronously and controls when system UI caches disappear.
@MainActor @Observable public final class NoteSpotlightIndexer {
    public typealias Entry = NoteIndexItem

    private struct Fingerprint: Equatable, Sendable {
        let id: String
        let revision: Int
        let locked: Bool
        let location: String
        let deletedAt: Date?
        var eligible: Bool { !locked && location != "trash" && deletedAt == nil }
    }
    private let index: any NoteSpotlightIndex
    private let debounce: Duration
    private let debounceWait: @Sendable (Duration) async throws -> Void
    private let prepareEntries: @Sendable (AppDatabase, AppPaths) async throws -> [Entry]
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var debouncePending = false
    @ObservationIgnored private var preparationTask: Task<Void, Never>?
    @ObservationIgnored private var worker: Task<[Entry], any Error>?
    @ObservationIgnored private var metadata: [Fingerprint]?
    @ObservationIgnored private var connectionID = UUID()
    @ObservationIgnored private var privacyGeneration = 0
    @ObservationIgnored public private(set) weak var followed: (any NoteSpotlightLibrary)?
    @ObservationIgnored private var observation: (any DatabaseCancellable)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var outstanding = 0
    @ObservationIgnored private var needsRebuild = false
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var retryFailures = 0
    @ObservationIgnored private var indexRetryPending = false
    @ObservationIgnored private var indexRetryFailures = 0
    private let retryDelay: Duration?
    public private(set) var scrubPending = false
    public private(set) var lastError: Error?

    public var lastErrorMessage: String? {
        lastError == nil ? nil : "Spotlight could not be updated or cleared. Retrying."
    }

    public init(index: any NoteSpotlightIndex, retryDelay: Duration? = nil, debounce: Duration = .seconds(2),
                debounceWait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                prepareEntries: @escaping @Sendable (AppDatabase, AppPaths) async throws -> [NoteIndexItem] = { database, paths in
                    try NoteIndexItem.load(database: database, paths: paths)
                }) {
        self.index = index
        self.retryDelay = retryDelay
        self.debounce = debounce
        self.debounceWait = debounceWait
        self.prepareEntries = prepareEntries
    }

    isolated deinit {
        retryTask?.cancel(); debounceTask?.cancel(); worker?.cancel(); observation?.cancel()
    }
    public var hasPendingContentUpdate: Bool { debouncePending }
    /// Snapshot the current quiet-period task without changing its ownership.
    public var pendingContentUpdateCompletion: Task<Void, Never>? { debounceTask }
    public var hasBackgroundPreparations: Bool { preparationTask != nil }
    public func waitForBackgroundPreparations() async {
        while let task = preparationTask { await task.value }
    }

    public nonisolated static func libraryID(for paths: AppPaths) -> String { NoteIndexItem.libraryID(for: paths) }
    public nonisolated static func identifier(noteID: String, paths: AppPaths) -> String {
        NoteIndexItem.identifier(noteID: noteID, paths: paths)
    }
    public nonisolated static func noteID(from identifier: String, paths: AppPaths) -> String? {
        NoteIndexItem.noteID(from: identifier, paths: paths)
    }
    public nonisolated static func entries(notes: [Note], paths: AppPaths) -> [NoteIndexItem] {
        NoteIndexItem.items(notes: notes, paths: paths)
    }
    nonisolated private static func readMetadata(_ db: Database) throws -> [Fingerprint] {
        try Row.fetchAll(db, sql: "SELECT id,revision,isLocked,location,deletedAt FROM note ORDER BY id").map {
            Fingerprint(id: $0["id"], revision: $0["revision"], locked: $0["isLocked"],
                        location: $0["location"], deletedAt: $0["deletedAt"])
        }
    }

    /// Follows `library`'s notes from now on; nil only clears. Startup, App Lock and library switches
    /// always purge synchronously.
    public func attach(_ library: (any NoteSpotlightLibrary)?) {
        observation?.cancel(); observation = nil
        followed = library
        connectionID = UUID()
        let token = connectionID
        metadata = nil
        refresh()
        guard let library else { return }
        observation = ValueObservation.tracking { db in try Self.readMetadata(db) }.start(in: library.database.pool, scheduling: .immediate,
                onError: { [weak self] error in
                    guard let self, connectionID == token else { return }
                    failClosed(error)
                }, onChange: { [weak self] value in
                    guard let self, connectionID == token else { return }
                    observed(value)
                })
    }

    /// Looks at the notes again after a write the database observation cannot see (the CLI or another process).
    public func contentMayHaveChanged() {
        guard let library = followed, library.spotlightReadable else { return }
        do { observed(try library.database.pool.read { try Self.readMetadata($0) }) }
        catch { failClosed(error) }
    }

    /// Writes every eligible note again without clearing first, so a long-running app's items do not expire.
    public func republish() {
        needsRebuild = true
        pump()
    }

    private func observed(_ value: [Fingerprint]) {
        let previous = metadata
        metadata = value
        guard let previous, previous != value else { return }
        let old = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
        let next = Dictionary(uniqueKeysWithValues: value.map { ($0.id, $0) })
        let losesOrGainsAccess = previous.contains { $0.eligible && next[$0.id]?.eligible != true }
            || value.contains { old[$0.id] != nil && old[$0.id]?.eligible != $0.eligible }
        if losesOrGainsAccess { refresh(); return }
        // Ordinary content updates never delete the index. Fence older preparations and
        // coalesce a burst into one upsert after the user has stopped editing briefly.
        generation &+= 1
        worker?.cancel()
        debounceTask?.cancel()
        debouncePending = true
        needsRebuild = true
        let scheduledGeneration = generation, wait = debounceWait
        debounceTask = Task { [weak self, debounce] in
            do { try await wait(debounce) } catch { return }
            guard !Task.isCancelled, let self, generation == scheduledGeneration else { return }
            debounceTask = nil; debouncePending = false
            pump()
        }
    }

    public func refresh() {
        // Refresh the lightweight baseline so the observation of the same explicit lock
        // does not submit a second purge. No note bodies are read on MainActor.
        if let library = followed, library.spotlightReadable {
            metadata = try? library.database.pool.read { try Self.readMetadata($0) }
        }
        generation &+= 1
        privacyGeneration &+= 1
        debounceTask?.cancel(); debounceTask = nil; debouncePending = false
        worker?.cancel()
        retryTask?.cancel(); retryTask = nil
        indexRetryPending = false; indexRetryFailures = 0
        scrubPending = true
        needsRebuild = true
        removeAll()
    }

    private func failClosed(_ error: Error) {
        generation &+= 1
        privacyGeneration &+= 1
        debounceTask?.cancel(); debounceTask = nil; debouncePending = false
        worker?.cancel()
        retryTask?.cancel(); retryTask = nil
        indexRetryPending = false; indexRetryFailures = 0
        needsRebuild = false
        lastError = error
        scrubPending = true
        removeAll()
    }

    /// Foreground retries cleanup first; a cleaned index whose write failed can then rebuild.
    public func retryPendingPurge() {
        guard scrubPending || indexRetryPending else { return }
        retryTask?.cancel(); retryTask = nil
        if scrubPending { removeAll() }
        else { indexRetryPending = false; pump() }
    }

    private func indexWriteFailed(_ error: Error) {
        generation &+= 1
        privacyGeneration &+= 1
        retryTask?.cancel(); retryTask = nil
        needsRebuild = true
        indexRetryPending = true
        lastError = error
        removeAll() // A failed index write may have partially applied; clean it before retrying.
    }

    private func scheduleIndexRetry() {
        guard retryTask == nil, indexRetryPending, !scrubPending else { return }
        indexRetryFailures = min(indexRetryFailures + 1, 6)
        let delay = retryDelay ?? .seconds(min(60, 1 << indexRetryFailures))
        retryTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self else { return }
            retryTask = nil
            guard indexRetryPending, !scrubPending else { return }
            indexRetryPending = false
            pump() // Rechecks the current library, App Lock and privacy/lifecycle state.
        }
    }

    private func schedulePurgeRetry() {
        guard retryTask == nil, scrubPending else { return }
        retryFailures = min(retryFailures + 1, 6)
        let delay = retryDelay ?? .seconds(min(60, 1 << retryFailures))
        retryTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self else { return }
            retryTask = nil
            guard scrubPending else { return }
            removeAll()
        }
    }

    private func removeAll() {
        scrubPending = true
        // Ordinary edits advance content generation without invalidating this privacy purge.
        let submittedPrivacyGeneration = privacyGeneration
        outstanding += 1
        index.removeAll { [weak self] error in
            guard let self else { return }
            outstanding -= 1
            if submittedPrivacyGeneration == privacyGeneration {
                if let error {
                    lastError = error
                    scrubPending = true
                    schedulePurgeRetry()
                } else {
                    scrubPending = false
                    if !indexRetryPending && indexRetryFailures == 0 { lastError = nil }
                    retryFailures = 0
                    retryTask?.cancel(); retryTask = nil
                    if indexRetryPending { scheduleIndexRetry() }
                }
            }
            pump()
        }
    }

    private func pump() {
        guard outstanding == 0, preparationTask == nil, needsRebuild, !scrubPending,
              !indexRetryPending, !debouncePending else { return }
        guard let library = followed, library.spotlightAllowed else {
            needsRebuild = false
            return
        }
        needsRebuild = false
        let submittedGeneration = generation, submittedPrivacyGeneration = privacyGeneration
        let database = library.database, paths = library.paths, prepare = prepareEntries
        let job = Task.detached(priority: .utility) { try await prepare(database, paths) }
        worker = job
        preparationTask = Task { [weak self, weak library] in
            let result = await job.result
            guard let self else { return }
            worker = nil; preparationTask = nil
            guard submittedGeneration == generation, let library, followed === library,
                  library.spotlightAllowed else { pump(); return }
            switch result {
            case .failure(let error):
                if error is CancellationError { pump() }
                else { failClosed(error) }
            case .success(let entries):
                guard !entries.isEmpty else { return }
                do {
                    // MainActor privacy mutations and this final ID-only validation are
                    // synchronous. A remote lock cannot slip between validation and submit.
                    let eligible = try Self.eligibleIDs(in: database)
                    guard entries.allSatisfy({ entry in
                        Self.noteID(from: entry.id, paths: paths).map(eligible.contains) == true
                    }) else { refresh(); return }
                } catch { failClosed(error); return }
                submit(entries, generation: submittedGeneration, privacy: submittedPrivacyGeneration)
            }
        }
    }

    private static func eligibleIDs(in database: AppDatabase) throws -> Set<String> {
        try database.pool.read {
            Set(try String.fetchAll($0, sql: "SELECT id FROM note WHERE \(NoteIndexItem.eligible)"))
        }
    }

    private func submit(_ entries: [Entry], generation submittedGeneration: Int, privacy submittedPrivacyGeneration: Int) {
        outstanding += 1
        index.index(entries) { [weak self] error in
            guard let self else { return }
            outstanding -= 1
            if submittedPrivacyGeneration != privacyGeneration {
                // A privacy change needs a compensating purge even if the old write failed.
                removeAll()
                return
            }
            guard submittedGeneration == generation else { pump(); return }
            if let error { indexWriteFailed(error); return }
            indexRetryFailures = 0
            lastError = nil
            pump()
        }
    }
}
