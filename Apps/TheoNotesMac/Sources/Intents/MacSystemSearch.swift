// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppIntents
import AppKit
import CoreSpotlight
import SwiftUI
import TheoNotesCore

/// The Mac's notes in the system's search.
@MainActor final class MacSystemSpotlightIndex: NoteSpotlightIndex {
    /// An app that stays closed this long drops out of Spotlight, so a change made without it is not shown forever.
    static let lifetime: TimeInterval = 7 * 24 * 60 * 60

    private let index = CSSearchableIndex.default()

    func removeAll(completion: @escaping @MainActor (Error?) -> Void) {
        index.deleteAllSearchableItems { error in Task { @MainActor in completion(error) } }
    }

    func index(_ entries: [NoteIndexItem], completion: @escaping @MainActor (Error?) -> Void) {
        index.indexSearchableItems(entries.map(Self.item)) { error in Task { @MainActor in completion(error) } }
    }

    static func item(_ entry: NoteIndexItem) -> CSSearchableItem {
        let item = entry.searchableItem(lifetime: lifetime)
        // Siri and Shortcuts know the search hit as the same note their actions take.
        item.associateAppEntity(ShortcutNote(id: entry.noteID, title: entry.title))
        return item
    }
}

extension AppEnvironment: NoteSpotlightLibrary {
    var spotlightReadable: Bool { true }
    /// With App Lock on, no note content is in the index at all.
    var spotlightAllowed: Bool { !appLock.isEnabled }
}

/// Keeps the Spotlight index of the app's library current while the app runs.
@MainActor final class MacSystemSearch {
    private static var running: MacSystemSearch?

    let indexer: NoteSpotlightIndexer
    private var observation: ObservationToken?
    private var activation: (any NSObjectProtocol)?
    private var republisher: Task<Void, Never>?

    init(environment: AppEnvironment, indexer: NoteSpotlightIndexer = NoteSpotlightIndexer(index: MacSystemSpotlightIndex())) {
        self.indexer = indexer
        indexer.attach(environment)
        environment.appLock.addEnabledChangeHandler { [weak indexer] _ in indexer?.refresh() }
        // The CLI and the MCP server write from other processes.
        observation = environment.notifier.observe { [weak indexer] in
            Task { @MainActor in indexer?.contentMayHaveChanged() }
        }
        activation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak indexer] _ in MainActor.assumeIsolated { indexer?.retryPendingPurge() } }
        republisher = Task { [weak indexer] in
            while (try? await Task.sleep(for: .seconds(86_400))) != nil { indexer?.republish() }
        }
    }

    isolated deinit {
        republisher?.cancel()
        observation?.cancel()
        if let activation { NotificationCenter.default.removeObserver(activation) }
    }

    /// Once, after launch. Only the default library is indexed: a `--data-dir` copy never enters Spotlight.
    static func start(_ app: AppModel) {
        guard running == nil, app.environment.syncPolicy == .enabled else { return }
        running = MacSystemSearch(environment: app.environment)
    }

    /// A Spotlight hit: the note opens the way `app open` opens it. False for anything that is not a
    /// readable note of this library, and while App Lock is engaged.
    @discardableResult
    static func open(identifier: String, in app: AppModel) -> Bool {
        guard let id = NoteIndexItem.noteID(from: identifier, paths: app.environment.paths),
              app.environment.noteForSystem(id: id) != nil else { return false }
        return app.openNote(OpenNoteRequest(noteId: id))
    }
}

extension AppDelegate {
    @objc func application(
        _ application: NSApplication, continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        guard userActivity.activityType == CSSearchableItemActionType, let app,
              let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return false }
        return MacSystemSearch.open(identifier: identifier, in: app)
    }
}

extension AppEnvironment {
    /// The note the system may be told about: readable, outside the Trash, and App Lock not engaged.
    func noteForSystem(id: String) -> Note? {
        guard !appLock.isLocked, let note = (try? store.note(id: id)) ?? nil,
              !note.isLocked, note.location != .trash, note.deletedAt == nil else { return nil }
        return note
    }
}

enum OpenNoteActivity {
    static let type = AppIdentity.current.bundleIdentifier + ".view-note"

    /// Names the note on screen. It is not searchable or handed off: Spotlight has its own index.
    @MainActor static func describe(_ activity: NSUserActivity, note: Note) {
        let entity = ShortcutNote(note)
        activity.title = entity.title
        activity.appEntityIdentifier = EntityIdentifier(for: entity)
        activity.isEligibleForSearch = false
        activity.isEligibleForHandoff = false
    }
}

extension View {
    /// Tells the system which note this view shows, so "this note" works in Siri and Shortcuts.
    @MainActor func openNoteActivity(_ environment: AppEnvironment, noteID: String?) -> some View {
        let note = noteID.flatMap { environment.noteForSystem(id: $0) }
        return userActivity(OpenNoteActivity.type, isActive: note != nil) { activity in
            if let note { OpenNoteActivity.describe(activity, note: note) }
        }
    }
}
