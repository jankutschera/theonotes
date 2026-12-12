// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import TheoNotesCore

extension LibraryModel {
    func reloadSavedSearches() {
        let loaded = (try? SavedSearches(db: environment.database).list()) ?? []
        if loaded != savedSearches { savedSearches = loaded }
    }

    /// Opening a saved search shows Notes (inside the window's workspace) with its query in the search field.
    func openSavedSearch(_ saved: SavedSearch) {
        selectScope(.notes)
        search.query = saved.query
    }

    /// Keeps the search in the field. A blank name is not saved.
    func saveCurrentSearch(named name: String) {
        change { try $0.add(name: name, query: search.query) }
    }

    func renameSavedSearch(_ saved: SavedSearch, to name: String) {
        change { try $0.rename(id: saved.id, to: name) }
    }

    func deleteSavedSearch(_ saved: SavedSearch) {
        change { try $0.delete(id: saved.id) }
    }

    private func change(_ body: (SavedSearches) throws -> some Any) {
        do {
            _ = try body(SavedSearches(db: environment.database))
            environment.notifier.post()  // the other windows reload theirs
            reloadSavedSearches()
        } catch {
            appLogger.error("saved search change failed: \(error)")
            NSSound.beep()
        }
    }
}

enum SavedSearchText {
    static let save = "Save Search…"
    static let saveTitle = "Save this search in the sidebar"
    static let rename = "Rename…"
    static let renameTitle = "Rename saved search"
    static let delete = "Delete"

    /// A small alert with a name field; nil when cancelled or blank.
    @MainActor static func promptForName(title: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = initial
        field.placeholderString = "Name"
        field.setAccessibilityLabel("Name")
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}
