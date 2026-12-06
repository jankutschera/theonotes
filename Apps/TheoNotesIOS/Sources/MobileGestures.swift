// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import UIKit

/// A swipe along the bar under the open note: right goes back, left goes forward, up opens Quick
/// Open. The bar, not the text, so neither text selection nor the system's back swipe is touched.
enum MobileBarSwipe: Equatable {
    case back, forward, quickOpen

    static func action(for translation: CGSize) -> MobileBarSwipe? {
        let across = translation.width, down = translation.height
        if abs(across) >= 60, abs(across) > 2 * abs(down) { return across > 0 ? .back : .forward }
        if down <= -40, -down > 2 * abs(across) { return .quickOpen }
        return nil
    }
}

/// A leftward swipe on the open note of an iPhone shows Note Info. It stays out of the way of a
/// text selection and of anything that scrolls sideways itself (wide tables, code).
@MainActor final class MobileNoteSwipe: NSObject, UIGestureRecognizerDelegate {
    var action: () -> Void = {}
    var allowed: () -> Bool = { true }

    func attach(to view: UIView) {
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped))
        swipe.direction = .left
        swipe.delegate = self
        view.addGestureRecognizer(swipe)
    }

    @objc private func swiped() { if allowed() { action() } }

    static func scrollsSideways(_ view: UIView?, within root: UIView) -> Bool {
        var current = view
        while let candidate = current, candidate !== root {
            if let scroll = candidate as? UIScrollView, scroll.isScrollEnabled,
               scroll.contentSize.width > scroll.bounds.width + 1 { return true }
            current = candidate.superview
        }
        return false
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let root = recognizer.view, root.traitCollection.userInterfaceIdiom == .phone else { return false }
        return !Self.scrollsSideways(touch.view, within: root)
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
