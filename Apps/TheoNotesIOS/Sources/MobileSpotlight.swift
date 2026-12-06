// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppIntents
import CoreSpotlight
import TheoNotesCore

typealias MobileSpotlight = NoteSpotlightIndexer
typealias MobileSpotlightIndex = NoteSpotlightIndex

@MainActor final class MobileSystemSpotlightIndex: NoteSpotlightIndex {
    private let index = CSSearchableIndex.default()
    func removeAll(completion: @escaping @MainActor (Error?) -> Void) {
        index.deleteAllSearchableItems { error in Task { @MainActor in completion(error) } }
    }
    func index(_ entries: [NoteIndexItem], completion: @escaping @MainActor (Error?) -> Void) {
        let items = entries.map { entry in
            let item = entry.searchableItem(lifetime: 24 * 60 * 60)
            // Siri and Shortcuts know the search hit as the same note their actions take.
            item.associateAppEntity(ShortcutNote(id: entry.noteID, title: entry.title))
            return item
        }
        index.indexSearchableItems(items) { error in Task { @MainActor in completion(error) } }
    }
}

extension MobileLibrary: NoteSpotlightLibrary {
    var spotlightReadable: Bool { !isClosed }
    var spotlightAllowed: Bool { !appLockEnabled && !appLocked && !isClosed && !isClosing && !libraryOperationBusy }
}

extension NoteSpotlightIndexer {
    /// The app has one library at a time; its privacy and lifecycle changes purge the index at once.
    func connect(_ library: MobileLibrary?) {
        (followed as? MobileLibrary)?.spotlightDidChange = nil
        library?.spotlightDidChange = { [weak self] in self?.refresh() }
        library?.spotlightPreparationBusy = { [weak self] in self?.hasBackgroundPreparations == true }
        library?.waitForSpotlightPreparation = { [weak self] in await self?.waitForBackgroundPreparations() }
        attach(library)
    }
}
