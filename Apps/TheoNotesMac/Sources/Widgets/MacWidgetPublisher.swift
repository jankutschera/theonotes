// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import TheoNotesCore
import WidgetKit

/// Writes what the Mac widgets read into the App Group container. The snapshot is built off the main thread after a
/// short pause; text that must leave the file (App Lock, a note that was locked or trashed) leaves it at once.
@MainActor final class MacWidgetPublisher {
    /// The app publishes again after this long, so a running app never lets its widgets expire (`WidgetSnapshot.lifetime`).
    static let refreshInterval: Duration = .seconds(3600)

    private let container: URL
    private let delay: Duration
    private let reload: @MainActor () -> Void
    private let selections: @MainActor (String) async -> MobileWidgetSelections
    private var published: WidgetSnapshot?
    private(set) var pending: Task<Void, Never>?

    init(container: URL, delay: Duration = .seconds(1),
         reload: @escaping @MainActor () -> Void = { WidgetCenter.shared.reloadAllTimelines() },
         selections: @escaping @MainActor (String) async -> MobileWidgetSelections = {
             // Shared with the iPhone app. A system that does not answer leaves the published windows.
             (try? await MobileWidgetConfigurations.current(libraryID: $0)) ?? .init()
         }) {
        self.container = container
        self.delay = delay
        self.reload = reload
        self.selections = selections
        // What an earlier run left is checked like our own.
        published = WidgetSnapshot.read(container: container)
    }

    deinit { pending?.cancel() }

    func publish(store: NoteStore, database: AppDatabase, paths: AppPaths, appLockEnabled: Bool) {
        pending?.cancel()
        let locked = { WidgetSnapshot.locked(libraryID: WidgetSnapshotBuilder.libraryID(for: paths), now: .now) }
        if appLockEnabled {
            write(locked())
        } else if let published, (try? WidgetSnapshotBuilder.isStillEligible(published, database: database)) != true {
            write(locked())
        }
        let libraryID = WidgetSnapshotBuilder.libraryID(for: paths)
        pending = Task { [weak self, delay, selections] in
            var wait = delay
            while (try? await Task.sleep(for: wait)) != nil {
                // What placed widgets are set to show is published even outside the newest pins and tags.
                let chosen = await selections(libraryID)
                let notes = Set(chosen.notes.sorted().prefix(WidgetSnapshotBuilder.maximumConfiguredNotes))
                let tags = Set(chosen.tags.sorted().prefix(WidgetSnapshotBuilder.maximumConfiguredTags))
                let build = Task.detached(priority: .utility) {
                    try WidgetSnapshotBuilder.make(store: store, database: database, paths: paths, appLockEnabled: appLockEnabled,
                                                   configuredNoteIDs: notes, configuredTagIDs: tags)
                }
                let result = await build.result
                guard !Task.isCancelled, let self else { return }
                switch result {
                case .success(let snapshot): write(snapshot)
                case .failure: remove()
                }
                wait = Self.refreshInterval
            }
        }
    }

    private func write(_ snapshot: WidgetSnapshot) {
        let changed = published.map { !Self.showsTheSame($0, snapshot) } ?? true
        if !changed, let published, snapshot.generatedAt.timeIntervalSince(published.generatedAt) < 3000 { return }
        do {
            try snapshot.write(to: container)
            published = snapshot
            // The system gives each widget a reload budget: only new content asks for one.
            if changed { reload() }
        } catch {
            appLogger.error("could not write the widget snapshot: \(PrivacyErrorCode.code(for: error), privacy: .public)")
            remove()
        }
    }

    /// A file that cannot be replaced may still hold old text.
    private func remove() {
        try? FileManager.default.removeItem(at: container.appendingPathComponent(WidgetSnapshot.relativePath))
        published = nil
        reload()
    }

    /// Equal apart from the time of publication.
    static func showsTheSame(_ a: WidgetSnapshot, _ b: WidgetSnapshot) -> Bool {
        var a = a
        a.generatedAt = b.generatedAt
        if !a.nextUp.isEmpty, !b.nextUp.isEmpty { a.nextUp[0].date = b.nextUp[0].date }
        return a == b
    }
}
