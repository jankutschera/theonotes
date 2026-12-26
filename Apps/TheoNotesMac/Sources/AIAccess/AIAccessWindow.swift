// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import SwiftUI

/// The window an approval link opens: the approval sheet, then the number. One at a time.
@MainActor
enum AIAccessWindow {
    private static var window: NSWindow?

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
        made.center()
        window = made
        made.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private static func close() {
        window?.close()
        window = nil
    }
}
