// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import CoreServices
import Foundation
import TheoNotesCore

/// Folder sync on the Mac (docs/roadmap/obsidian-folder-sync.md): off until the person turns it on, then a
/// run at launch, when the app becomes active, after changes in the folder (FSEvents) or the library, and
/// on Sync Now. Runs are serial; changes during a run start one more run after it.
@MainActor @Observable
final class FolderSyncController {
    private(set) var config: FolderSyncConfig
    private(set) var isRunning = false
    private(set) var lastRun: Date?
    private(set) var lastReport: FolderSyncReport?
    private(set) var errorMessage: String?
    /// Why the last run stopped and asks; Sync Now with `allowingLargeChanges` goes ahead.
    private(set) var confirmation: String?

    @ObservationIgnored private let store: NoteStore
    @ObservationIgnored private let paths: AppPaths
    @ObservationIgnored private let notifier: ChangeNotifier
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var libraryObservation: ObservationToken?
    @ObservationIgnored private var activeObservation: (any NSObjectProtocol)?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var runAgain = false
    /// Quick re-runs in a row for files that were being written; capped so a file that never settles
    /// cannot keep the app rescanning (the next change or activation tries again).
    @ObservationIgnored private var settleRetries = 0
    /// Seconds of quiet after the last change before a run starts.
    @ObservationIgnored var delay: Duration = .seconds(2)

    init(store: NoteStore, paths: AppPaths, notifier: ChangeNotifier) {
        self.store = store
        self.paths = paths
        self.notifier = notifier
        config = FolderSyncConfig.load(paths)
        if let sync = FolderSync.configured(store: store) {
            (lastRun, lastReport) = sync.lastRun()
        }
    }

    var folderURL: URL? { config.folder.map { URL(fileURLWithPath: $0, isDirectory: true) } }

    /// At launch: does nothing while the setting is off.
    func start() {
        guard config.enabled, folderURL != nil else { return }
        if let folder = config.folder {
            watcher = FolderWatcher(path: folder) { [weak self] in Task { @MainActor in self?.schedule() } }
        }
        libraryObservation = notifier.observe { [weak self] in Task { @MainActor in self?.schedule() } }
        activeObservation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.schedule() } }
        schedule(after: .zero)
    }

    func stop() {
        watcher = nil
        libraryObservation?.cancel()
        libraryObservation = nil
        if let activeObservation { NotificationCenter.default.removeObserver(activeObservation) }
        activeObservation = nil
        pending?.cancel()
    }

    /// Turns sync on for `folder` (a new folder starts a new state) and runs once.
    func enable(folder: URL) throws {
        try save(FolderSyncConfig(enabled: true, folder: folder.standardizedFileURL.path))
        stop()
        start()
    }

    func disable() throws {
        stop()
        try save(FolderSyncConfig(enabled: false, folder: config.folder))
        confirmation = nil
        FolderSync.configured(store: store)?.releaseFolder()
    }

    private func save(_ new: FolderSyncConfig) throws {
        try new.save(paths)
        config = new
        errorMessage = nil
    }

    /// What turning sync on for `folder` would do: Markdown files there become notes. Runs off the main actor.
    func preview(folder: URL) async -> Result<FolderSyncReport, any Error> {
        let sync = FolderSync(store: store, folder: folder)
        return await Task.detached { Result { try sync.run(dryRun: true, allowingLargeChanges: true) } }.value
    }

    func schedule(after delay: Duration? = nil) {
        pending?.cancel()
        let wait = delay ?? self.delay
        pending = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled else { return }
            await self?.run()
        }
    }

    func run(allowingLargeChanges: Bool = false) async {
        guard config.enabled, let folder = folderURL else { return }
        guard !isRunning else {
            runAgain = true
            return
        }
        isRunning = true
        let sync = FolderSync(store: store, folder: folder)
        let result = await Task.detached { Result { try sync.run(allowingLargeChanges: allowingLargeChanges) } }.value
        isRunning = false
        switch result {
        case let .success(report):
            confirmation = report.needsConfirmation
            errorMessage = nil
            (lastRun, lastReport) = sync.lastRun()
            // A file was being written: look again once it has settled, a few times at most.
            if report.deferred > 0, settleRetries < 5 {
                settleRetries += 1
                schedule(after: .seconds(3))
            } else if report.deferred == 0 {
                settleRetries = 0
            }
        case let .failure(error as FolderSyncError) where error == .busy:
            runAgain = true  // the CLI is syncing; try again after it
        case let .failure(error):
            errorMessage = error.localizedDescription
        }
        if runAgain {
            runAgain = false
            schedule()
        }
    }
}

/// File-level FSEvents for one folder; `onChange` runs on a private queue, only for changes a run can care
/// about (`FolderSync.watches`), so Obsidian's own settings writes do not start runs.
private final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let root: String
    private let onChange: @Sendable () -> Void

    init?(path: String, onChange: @escaping @Sendable () -> Void) {
        root = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        self.onChange = onChange
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let changed = (unsafeBitCast(paths, to: NSArray.self) as? [String]) ?? []
            if changed.count < count || changed.contains(where: watcher.matters) { watcher.onChange() }
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes)
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags)
        else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "FolderSync.watcher"))
        FSEventStreamStart(stream)
    }

    /// A path outside the folder as resolved (a renamed or moved folder) counts, to be safe.
    private func matters(_ path: String) -> Bool {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard resolved.hasPrefix(root + "/") else { return true }
        var isDirectory: ObjCBool = false
        let isFile = FileManager.default.fileExists(atPath: resolved, isDirectory: &isDirectory) && !isDirectory.boolValue
        return FolderSync.watches(String(resolved.dropFirst(root.count + 1)), isFile: isFile)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
