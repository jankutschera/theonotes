// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import Foundation
import SwiftUI
import Testing
import TheoNotesAutomation
import TheoNotesCore
@testable import TheoNotes

@Suite @MainActor struct MacWidgetTests {
    private func snapshot(now: Date = .now) -> WidgetSnapshot {
        let note = WidgetSnapshot.NoteCard(id: "A1", title: "Trip plan", firstLine: "Book the ferry and the room by Friday.")
        let other = WidgetSnapshot.NoteCard(id: "B2", title: "Garden", firstLine: "Beans go in after the last frost.")
        return WidgetSnapshot(libraryID: "library", generatedAt: now, redacted: false,
            nextUp: [.init(date: now, state: .candidate, noteId: note.id, kind: "todo", title: note.title, line: "Call the ferry office")],
            pinned: [note], inbox: [note, other], tags: [.init(id: "travel", notes: [note])], lastOpened: note)
    }

    /// Every link a Mac widget opens is one the app's x-callback parser accepts.
    @Test func widgetLinksAreXCallbackActionsTheAppAnswers() throws {
        let links = [WidgetRoutes.openApp(), WidgetRoutes.note("A1", libraryID: "library")]
            + WidgetCaptureAction.allCases.map { $0.url() }
        for link in links {
            // The test bundle registers no URL scheme of its own.
            var parts = try #require(URLComponents(url: link, resolvingAgainstBaseURL: false))
            parts.scheme = "theonotes"
            _ = try XCallbackRequest.parse(try #require(parts.url))
        }
        #expect(WidgetCaptureAction.newTodo.url().query()?.contains("text=-%20%5B%20%5D%20") == true)
    }

    @Test func publisherWritesTheSnapshotAndRedactsAtOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root.appendingPathComponent("library"))
        try paths.createDirectories()
        let database = try AppDatabase(path: paths.database)
        defer { try? database.pool.close() }
        let store = NoteStore(db: database, notifier: nil, paths: paths)
        let note = try store.create(text: "# Ferry\n\nBook it")
        let tagged = try store.create(text: "# Route #travel")
        let container = root.appendingPathComponent("group")
        var reloads = 0
        let publisher = MacWidgetPublisher(container: container, delay: .milliseconds(1), reload: { reloads += 1 },
            selections: { _ in MobileWidgetSelections(notes: [], tags: ["travel"]) })
        publisher.publish(store: store, database: database, paths: paths, appLockEnabled: false)
        // A tag does not take a note out of the inbox: both are listed there.
        try await wait { Set(WidgetSnapshot.read(container: container)?.inbox.map(\.id) ?? []) == [note.id, tagged.id] }
        #expect(WidgetSnapshot.read(container: container)?.configuredTags.first?.notes.map(\.id) == [tagged.id])
        #expect(reloads == 1)
        // A note that leaves the readable set takes its text out of the file before the call returns.
        try store.trash([note.id])
        publisher.publish(store: store, database: database, paths: paths, appLockEnabled: false)
        #expect(WidgetSnapshot.read(container: container)?.redacted == true)
        try await wait { WidgetSnapshot.read(container: container)?.redacted == false }
        publisher.publish(store: store, database: database, paths: paths, appLockEnabled: true)
        #expect(WidgetSnapshot.read(container: container)?.redacted == true)
        publisher.pending?.cancel()
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    /// Offscreen pictures of the Mac widgets for the design review (no window is shown). `widgetFamily` cannot be set
    /// outside WidgetKit, so each view draws its default family at that family's size.
    @Test(arguments: [ColorScheme.light, .dark]) func theWidgetsRender(_ scheme: ColorScheme) async throws {
        let value = snapshot()
        let pinned = NoteWidgetEntity(libraryID: "library", note: value.pinned[0])
        let tiles: [(String, CGSize, AnyView)] = [
            ("next-up", .init(width: 338, height: 158), AnyView(NextUpWidgetView(entry: .init(date: value.generatedAt, snapshot: value)))),
            ("pinned", .init(width: 338, height: 158), AnyView(PinnedNoteWidgetView(entry: .init(date: value.generatedAt, snapshot: value, note: pinned)))),
            ("list", .init(width: 338, height: 158), AnyView(NoteListWidgetView(entry: .init(date: value.generatedAt, snapshot: value,
                list: TagWidgetEntity(libraryID: "library", tag: nil))))),
            ("last-opened", .init(width: 158, height: 158), AnyView(LastOpenedWidgetView(entry: .init(date: value.generatedAt, snapshot: value)))),
            ("new-note", .init(width: 158, height: 158), AnyView(CaptureActionView(action: .newNote))),
            ("locked", .init(width: 338, height: 158), AnyView(NextUpWidgetView(entry: .init(date: value.generatedAt,
                snapshot: .locked(libraryID: "library", now: value.generatedAt))))),
            ("empty", .init(width: 338, height: 158), AnyView(NoteListWidgetView(entry: .init(date: value.generatedAt, snapshot: nil)))),
        ]
        for (name, size, view) in tiles {
            let tile = view.padding(16).frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme)
            try await UISnapshot.write(tile, size: size, name: "widget-\(name)-\(scheme == .light ? "light" : "dark")",
                appearance: scheme == .light ? .aqua : .darkAqua)
        }
    }
}
