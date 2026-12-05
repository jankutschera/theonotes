// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
import TheoNotesCore
import UIKit
import WebKit
@testable import BaerchenIOS

/// G18: a closed window whose page never confirms its save used to keep every shared item queued
/// until the next launch.
@Suite(.serialized) @MainActor struct MobileShareInboxBlockedWindowTests {
    @Test func aClosedWindowThatCannotSaveDoesNotKeepNewSharedItemsWaiting() async throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let library = try MobileLibrary(paths: paths, shareContainer: container)
        let note = try library.store.create(text: "# Open in the stuck window")
        let navigation = MobileSceneNavigation(), editor = MobileEditor(library: library)
        navigation.selectedID = note.id
        try library.registerScene(id: navigation.id, editor: editor, navigation: navigation, observation: nil, activity: .active)
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene), host = UIViewController()
        host.view = editor.webView; window.rootViewController = host; window.makeKeyAndVisible()
        defer {
            window.isHidden = true; try? editor.closeForPrivacy(); try? library.close()
            try? FileManager.default.removeItem(at: paths.root); try? FileManager.default.removeItem(at: container)
            previous?.makeKey()
        }
        try editor.open(note.id)
        for _ in 0..<600 where !editor.ready { try await Task.sleep(for: .milliseconds(10)) }
        try #require(editor.ready)
        // The page stops answering the close request for good.
        _ = try await editor.webView.evaluateJavaScript("window.__r=window.__baerchen.receive;window.__baerchen.receive=function(m){if(m.type==='freezeForClose')return;return window.__r(m)};true")
        await #expect(throws: MobileEditorDrainError.self) { try await library.detachScene(id: navigation.id) }

        let inbox = try #require(library.shareInbox)
        let fresh = UUID().uuidString.lowercased(), append = UUID().uuidString.lowercased()
        try inbox.enqueue(CaptureRequest(itemId: fresh, mode: .save, text: "Shared while stuck"), files: [])
        try inbox.enqueue(CaptureRequest(itemId: append, mode: .append, targetNoteId: note.id, text: "later"), files: [])
        await library.drainShareInboxOnActivation()

        #expect(try library.store.note(id: fresh)?.text == "Shared while stuck")
        #expect(try library.store.note(id: note.id)?.text == note.text)
        #expect(FileManager.default.fileExists(atPath: inbox.directory.appendingPathComponent(append + ".capture").path))
    }
}
