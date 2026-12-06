// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import Testing
import TheoNotesCore
@testable import TheoNotes

/// C9, host side: the switch reaches the page as `setSettings.linkPreviews`, `requestLinkPreview`
/// is answered for the shown note only, and the Settings section.
@MainActor
@Suite(.serialized) struct LinkPreviewHostTests {
    let root: URL
    let environment: AppEnvironment
    let page = FakeEditorPage()
    let controller: EditorBridgeController
    let noteId: String

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TheoNotesMacTests-\(UUID().uuidString)")
        environment = try AppEnvironment(paths: AppPaths(root: root))
        noteId = try environment.store.create(text: "# A").id
        controller = EditorBridgeController(environment: environment, page: page, openExternally: { _ in }, checksumInterval: nil)
    }

    private var switches: [Bool] {
        page.delivered.compactMap { if case .setSettings(let s) = $0 { s.linkPreviews } else { nil } }
    }

    private var replies: [LinkPreviewReply] {
        page.delivered.compactMap { if case .linkPreview(let reply) = $0 { reply } else { nil } }
    }

    private func open() throws {
        try controller.open(noteId: noteId)
        _ = controller.handle(.ready(version: EditorBridge.version))
    }

    @Test func offByDefaultAndTheSwitchReachesThePage() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try open()
        #expect(switches.isEmpty)
        TheoNotesCore.Settings(db: environment.database).loadLinkPreviews = true
        try await waitUntil("setSettings on", timeout: .seconds(5)) { switches == [true] }
        TheoNotesCore.Settings(db: environment.database).loadLinkPreviews = false
        try await waitUntil("setSettings off", timeout: .seconds(5)) { switches == [true, false] }
    }

    @Test func clearingTheCacheMakesTheOpenNoteForgetItsCards() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = TheoNotesCore.Settings(db: environment.database)
        settings.loadLinkPreviews = true
        try open()
        try await waitUntil("setSettings on", timeout: .seconds(5)) { switches == [true] }
        try await environment.database.pool.write {
            try $0.execute(sql: "INSERT INTO link_preview (url, title, fetched_at, status) VALUES ('https://example.org/a', 'A', 0, 'ok')")
        }
        // Give the observation time to see the filled cache before it is emptied.
        try await Task.sleep(for: .milliseconds(300))
        try LinkPreviews(db: environment.database).clear()
        try await waitUntil("cards dropped", timeout: .seconds(5)) { switches == [true, false, true] }
    }

    @Test func aRequestIsAnsweredEmptyWhileOffAndIgnoredForAnotherNote() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try open()
        _ = controller.handle(.requestLinkPreview(LinkPreviewRequest(
            noteId: "other", requestId: "r0", url: "https://example.invalid/", mode: .paste)))
        _ = controller.handle(.requestLinkPreview(LinkPreviewRequest(
            noteId: noteId, requestId: "r1", url: "https://example.invalid/", mode: .paste)))
        try await waitUntil("linkPreview", timeout: .seconds(5)) { !replies.isEmpty }
        #expect(replies == [LinkPreviewReply(requestId: "r1", url: "https://example.invalid/")])
    }

    @Test(arguments: [false, true])
    func settingsSectionSnapshot(dark: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let view = Form { LinkPreviewSettingsSection(database: environment.database) }.formStyle(.grouped)
        try await UISnapshot.write(
            view, size: CGSize(width: 520, height: 190), name: "link-preview-settings-\(dark ? "dark" : "light")",
            appearance: dark ? .darkAqua : .aqua)
    }
}
