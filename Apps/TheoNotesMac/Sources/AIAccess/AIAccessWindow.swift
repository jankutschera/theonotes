// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import SwiftUI

/// The window an approval link opens: the approval sheet, then the number. One at a time.
@MainActor
enum AIAccessWindow {
    private static var window: NSWindow?
    private static var closer: Closer?

    /// Closing the window by any way, also with the red button, cancels the approval: it must not finish unseen.
    private final class Closer: NSObject, NSWindowDelegate {
        let host: AIAccessHost
        init(host: AIAccessHost) { self.host = host }
        func windowWillClose(_ notification: Notification) {
            MainActor.assumeIsolated { AIAccessWindow.closed(host: host) }
        }
    }

    static func show(host: AIAccessHost) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let controller = NSHostingController(rootView: AIAccessApprovalScreen(host: host, close: { close() }))
        let made = NSWindow(contentViewController: controller)
        made.title = "Connect an AI App"
        made.styleMask = [.titled, .closable]
        made.isReleasedWhenClosed = false
        closer = Closer(host: host)
        made.delegate = closer
        made.center()
        window = made
        made.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private static func close() { window?.close() }

    /// The window is gone: nothing stays pending, and the next link opens a fresh one.
    static func closed(host: AIAccessHost) {
        host.model?.cancelApproval()
        host.presenting = false
        window = nil; closer = nil
    }
}
