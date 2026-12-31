// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import Testing
import TheoNotesCore
import UIKit
@testable import TheoNotesIOS

/// A selected note row sits on a fill of the theme's accent (the split view's tint).
@MainActor struct MobileNoteRowContrastTests {
    @Test(arguments: ThemeCatalog.all())
    func selectedRowPreviewAndDateReadOnTheSelectionFill(theme: Theme) {
        let fill = theme.color(.accent)
        let traits = UITraitCollection(userInterfaceStyle: theme.appearance == .dark ? .dark : .light)
        for increased in [false, true] {
            let text = UIColor(MobileNoteRow.metadataColor(selectionFill: fill, increasedContrast: increased))
                .resolvedColor(with: traits)
            var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            #expect(text.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
            func over(_ top: CGFloat, _ bottom: Double) -> Double { Double(top * alpha) + bottom * Double(1 - alpha) }
            let drawn = luminance(over(red, fill.red), over(green, fill.green), over(blue, fill.blue))
            let background = luminance(fill.red, fill.green, fill.blue)
            let ratio = (max(drawn, background) + 0.05) / (min(drawn, background) + 0.05)
            #expect(ratio >= 4.5, "\(theme.id), increased contrast \(increased): \(ratio)")
        }
    }

    private func luminance(_ red: Double, _ green: Double, _ blue: Double) -> Double {
        let linear = [red, green, blue].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
}
