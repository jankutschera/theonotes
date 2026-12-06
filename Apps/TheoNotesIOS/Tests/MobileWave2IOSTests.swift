// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
import UIKit
import TheoNotesCore
@testable import BaerchenIOS

/// 1.3 wave 2, iPhone and iPad shell.
@Suite(.serialized) @MainActor struct MobileWave2IOSTests {
    private func makeLibrary() throws -> (MobileLibrary, AppPaths) {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        return (try MobileLibrary(paths: paths), paths)
    }

    @Test func mergeTrashesOriginalsDeselectsThemAndUndoes() async throws {
        let (library, paths) = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: paths.root) }
        let first = try library.store.create(text: "First"), second = try library.store.create(text: "Second")
        let navigation = MobileSceneNavigation()
        navigation.selectedID = first.id
        try await library.mergeNotesAfterDraining([second.id, first.id], in: navigation)
        let merged = try #require(library.mergeUndo).mergedID
        #expect(try library.store.note(id: merged)?.text == "Second\n\nFirst")
        #expect(try library.store.note(id: first.id)?.location == .trash)
        #expect(navigation.selectedID == nil)
        // The merged note was opened before the undo: its session goes with it.
        _ = try library.session(for: merged)
        navigation.selectedID = merged
        try await library.undoMergeAfterDraining(in: navigation)
        #expect(try library.store.note(id: merged) == nil)
        #expect(try library.store.note(id: first.id)?.location == .notes)
        #expect(try library.store.note(id: second.id)?.location == .notes)
        #expect(library.mergeUndo == nil && navigation.selectedID == nil)
        library.recoveryMessage = nil
        try library.flush()
        #expect(library.recoveryMessage == nil)
    }

    @Test func listSettingsAreStoredAndReadBack() throws {
        let (library, paths) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        try library.setTagSortOrder(.noteCount)
        try library.setHideSubtagNotes(true)
        try library.setHideAttachmentPreviews(true)
        try library.close()
        let reopened = try MobileLibrary(paths: paths)
        defer { try? reopened.close() }
        #expect(reopened.tagSortOrder == .noteCount && reopened.hideSubtagNotes && reopened.hideAttachmentPreviews)
    }

    @Test func tagLinesShowOnlyWhatIsExpanded() throws {
        let (library, paths) = try makeLibrary()
        defer { try? library.close(); try? FileManager.default.removeItem(at: paths.root) }
        _ = try library.store.create(text: "Fixture\n#a/b/c #d")
        let tree = try library.database.pool.read { try LibraryQueries.tagTree(db: $0) }
        func lines(_ expanded: Set<String>) -> [MobileTagLine] { MobileTagLine.visible(tree, expanded: expanded) }
        #expect(lines([]).map(\.node.name) == ["a", "d"])
        #expect(lines(TagSortOrder.parentIDs(in: tree)).map(\.depth) == [0, 1, 2, 0])
        // An open child under a closed parent stays hidden.
        #expect(lines(Set(tree.flatMap(\.children).map(\.id))).map(\.node.name) == ["a", "d"])
    }

    @Test func caretStepsOverWholeCharacters() {
        let text = "a👩‍👩‍👧b"
        let length = (text as NSString).length
        func target(_ anchor: Int, _ head: Int, _ step: Int) -> Int? {
            MobileEditor.caretTarget(in: text, selection: SelectionRange(anchor: anchor, head: head), step: step)
        }
        #expect(target(1, 1, 1) == length - 1)
        #expect(target(length - 1, length - 1, -1) == 1)
        #expect(target(0, 0, -1) == 0)
        #expect(target(length, length, 1) == length)
        // A selection collapses to the side of the arrow.
        #expect(target(length, 1, -1) == 1)
        #expect(target(length, 1, 1) == length)
        #expect(target(length + 1, length + 1, 1) == nil)
    }

    @Test func searchKeysTypeAndMoveInTheField() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        let field = UITextField(frame: CGRect(x: 0, y: 0, width: 300, height: 40))
        window.addSubview(field); window.makeKeyAndVisible()
        defer { window.isHidden = true }
        field.text = "ab"
        try #require(field.becomeFirstResponder())
        MobileSearchKeys.attach(to: field)
        let keys = try #require(field.inputAccessoryView?.subviews.compactMap { $0 as? UIStackView }.first)
        #expect(keys.arrangedSubviews.compactMap(\.accessibilityIdentifier) == ["search-left", "search-right", "search-#", "search-[", "search-]", "search-/"])
        MobileSearchKeys.move(field, by: -1)
        field.insertText("#")
        #expect(field.text == "a#b")
    }

    @Test func sharedExportRemovesOnlyItsOwnCopy() throws {
        let first = try MobileSharedExport(wrapper: FileWrapper(regularFileWithContents: Data("one".utf8)), name: "One.md")
        #expect(try String(contentsOf: first.url, encoding: .utf8) == "one")
        let second = try MobileSharedExport(wrapper: FileWrapper(regularFileWithContents: Data("two".utf8)), name: "Two.md")
        // Another window's share leaves the first copy alone.
        #expect(FileManager.default.fileExists(atPath: first.url.path))
        second.remove()
        #expect(!FileManager.default.fileExists(atPath: second.url.path))
        #expect(FileManager.default.fileExists(atPath: first.url.path))
        first.remove()
        #expect(!FileManager.default.fileExists(atPath: first.url.path))
    }

    @Test func passwordHintIsSavedWithTheNewPassword() async throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let library = try MobileLibrary(paths: paths)
        defer { try? library.close(); try? FileManager.default.removeItem(at: paths.root) }
        try await library.unlockNotes(password: "first password", createPassword: true, hint: "the usual one")
        #expect(try NotePrivacy(store: library.store).passwordHint == "the usual one")
    }
}
