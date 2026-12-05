// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
import TheoNotesCore
import UIKit
import WebKit
@testable import BaerchenIOS

@Suite(.serialized) @MainActor struct MobileAttachmentCloseTests {
    /// G30: the page acknowledged the link, so a close check that fails afterwards must not report
    /// the insert as failed; a retry would put the sketch into the note twice.
    @Test func acknowledgedInsertSucceedsWhenTheFollowingCloseCheckIsRefused() async throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let library = try MobileLibrary(paths: paths)
        defer { try? library.close(); try? FileManager.default.removeItem(at: paths.root) }
        let note = try library.store.create(text: "")
        library.selectedID = note.id
        let editor = MobileEditor(library: library)
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController(), container = MobileWebViewContainer()
        container.attach(editor); host.view = container; window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; try? editor.closeForPrivacy() }
        try editor.open(note.id)
        for _ in 0..<600 where !(editor.ready && editor.canShare) { try await Task.sleep(for: .milliseconds(50)) }
        let origin = try await editor.captureAttachmentInsertionOrigin()
        let silent = SilentCloseReply(editor), controller = editor.webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: "bridge", contentWorld: .page)
        controller.addScriptMessageHandler(silent, contentWorld: .page, name: "bridge")
        let session = try #require(editor.session)
        let listener = session.addTextListener { value, _ in if value.contains("Sketch.png") { silent.armed = true } }
        defer { session.removeListener(listener) }
        await #expect(throws: Never.self) { try await editor.insertAttachments([ImportedAttachment(filename: "Sketch.png", data: Data([137, 80, 78, 71]))], origin: origin) }
        #expect(silent.dropped)
        #expect(session.text == "![](Sketch.png)")
    }

    /// Once armed, the page's answer to the close check never arrives.
    @MainActor private final class SilentCloseReply: NSObject, WKScriptMessageHandlerWithReply {
        let editor: MobileEditor
        var armed = false, dropped = false
        init(_ editor: MobileEditor) { self.editor = editor }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
            if armed, (message.body as? [String: Any])?["type"] as? String == "frozenForClose" {
                dropped = true; replyHandler(nil, "dropped"); return
            }
            editor.userContentController(controller, didReceive: message, replyHandler: replyHandler)
        }
    }
}
