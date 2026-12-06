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
    /// Asks the page whether a point lies in something that scrolls sideways (a wide table is a page element, not a
    /// UIKit scroll view, so the touch check below cannot see it).
    var insideSidewaysScroller: (CGPoint) async -> Bool = { _ in false }
    var touchStart: CGPoint?

    func attach(to view: UIView) {
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped))
        swipe.direction = .left
        swipe.delegate = self
        view.addGestureRecognizer(swipe)
    }

    @objc private func swiped() { Task { await recognized() } }

    /// The swipe has ended: Note Info opens unless the swipe began inside a sideways scroller.
    func recognized() async {
        guard allowed() else { return }
        if let start = touchStart, await insideSidewaysScroller(start) { return }
        if allowed() { action() }
    }

    /// The page script behind `insideSidewaysScroller`: true when the element at the point, or one around it,
    /// scrolls sideways.
    static func sidewaysScrollerScript(at point: CGPoint) -> String {
        """
        (() => {
          // A table sits in an open shadow root: go down to the innermost element, then up through the roots.
          let el = document.elementFromPoint(\(point.x), \(point.y));
          while (el && el.shadowRoot) {
            const inner = el.shadowRoot.elementFromPoint(\(point.x), \(point.y));
            if (!inner || inner === el) break;
            el = inner;
          }
          for (; el && el !== document.documentElement; el = el.parentElement || (el.getRootNode() && el.getRootNode().host)) {
            const x = getComputedStyle(el).overflowX;
            if ((x === 'auto' || x === 'scroll') && el.scrollWidth > el.clientWidth + 1) return true;
          }
          return false;
        })()
        """
    }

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
        touchStart = touch.location(in: root)
        return !Self.scrollsSideways(touch.view, within: root)
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
