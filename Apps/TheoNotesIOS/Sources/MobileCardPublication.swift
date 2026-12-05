// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import TheoNotesCore

/// The iPhone and iPad end of `WidgetSnapshotBuilder`.
@MainActor enum MobileCardPublication {
    nonisolated static func libraryID(for paths: AppPaths) -> String { WidgetSnapshotBuilder.libraryID(for: paths) }

    nonisolated static let maximumConfiguredNotes = WidgetSnapshotBuilder.maximumConfiguredNotes
    nonisolated static let maximumConfiguredTags = WidgetSnapshotBuilder.maximumConfiguredTags

    static func make(library: MobileLibrary, now: Date = .now, calendar: Calendar = .current,
                     configuredNoteIDs: Set<String> = [], configuredTagIDs: Set<String> = []) throws -> WidgetSnapshot {
        guard !library.isClosed, !library.isClosing else { throw WidgetSnapshot.Invalid.publication }
        return try make(store: library.store, database: library.database, paths: library.paths,
            appLockEnabled: library.appLockEnabled, now: now, calendar: calendar,
            configuredNoteIDs: configuredNoteIDs, configuredTagIDs: configuredTagIDs)
    }

    /// Immutable inputs only: detached callers must retain the database until this read completes.
    nonisolated static func make(store: NoteStore, database: AppDatabase, paths: AppPaths,
                     appLockEnabled: Bool, now: Date = .now, calendar: Calendar = .current,
                     configuredNoteIDs: Set<String> = [], configuredTagIDs: Set<String> = []) throws -> WidgetSnapshot {
        try WidgetSnapshotBuilder.make(store: store, database: database, paths: paths, appLockEnabled: appLockEnabled,
            now: now, calendar: calendar, configuredNoteIDs: configuredNoteIDs, configuredTagIDs: configuredTagIDs)
    }
}
