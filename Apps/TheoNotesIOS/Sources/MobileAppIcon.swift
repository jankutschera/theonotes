// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import UIKit

/// The app icons Settings ▸ Themes ▸ App Icon offers. `iconName` is the asset-catalog name the system
/// takes; the main icon is `nil`. The three alternate sets are in `Assets.xcassets` and `project.yml`.
enum MobileAppIcon: String, CaseIterable, Identifiable {
    case theo, flatTheo, mark, nightGlasses

    var id: String { rawValue }

    var iconName: String? {
        switch self {
        case .theo: nil
        case .flatTheo: "AppIcon-FlatTheo"
        case .mark: "AppIcon-Mark"
        case .nightGlasses: "AppIcon-NightGlasses"
        }
    }

    var title: String {
        switch self {
        case .theo: "Theo"
        case .flatTheo: "Flat Theo"
        case .mark: "Mark"
        case .nightGlasses: "Night Glasses"
        }
    }

    /// The picture in the list. An app icon set cannot be loaded as an image, so each has a small image set.
    var preview: String {
        switch self {
        case .theo: "IconPreview-Theo"
        case .flatTheo: "IconPreview-FlatTheo"
        case .mark: "IconPreview-Mark"
        case .nightGlasses: "IconPreview-NightGlasses"
        }
    }

    /// The choice for the name the system reports; an unknown name counts as the main icon.
    init(iconName: String?) {
        self = Self.allCases.first { $0.iconName == iconName } ?? .theo
    }
}

/// What the picker needs from `UIApplication`, so a test can stand in for the system.
@MainActor protocol MobileIconSwitching {
    var supportsAlternateIcons: Bool { get }
    var alternateIconName: String? { get }
    func setAlternateIconName(_ name: String?) async throws
}

extension UIApplication: MobileIconSwitching {}

@MainActor @Observable final class MobileAppIconModel {
    private let switcher: any MobileIconSwitching
    private(set) var selected: MobileAppIcon
    private(set) var errorMessage: String?
    var isAvailable: Bool { switcher.supportsAlternateIcons }

    init(switcher: any MobileIconSwitching = UIApplication.shared) {
        self.switcher = switcher
        selected = MobileAppIcon(iconName: switcher.alternateIconName)
    }

    /// The system shows its own confirmation; the choice counts once it reports success.
    func choose(_ icon: MobileAppIcon) async {
        guard icon != selected else { return }
        errorMessage = nil
        do {
            try await switcher.setAlternateIconName(icon.iconName)
            selected = MobileAppIcon(iconName: switcher.alternateIconName)
        } catch {
            errorMessage = "The icon could not be changed. \(error.localizedDescription)"
            selected = MobileAppIcon(iconName: switcher.alternateIconName)
        }
    }
}

/// Settings ▸ Themes ▸ App Icon: one row per icon, the current one checked.
struct MobileAppIconSection: View {
    @State private var model = MobileAppIconModel()

    var body: some View {
        if model.isAvailable {
            Section {
                ForEach(MobileAppIcon.allCases) { icon in
                    Button { Task { await model.choose(icon) } } label: {
                        HStack(spacing: 14) {
                            Image(icon.preview)
                                .resizable().scaledToFit().frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator))
                                .accessibilityHidden(true)
                            Text(icon.title).foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if model.selected == icon { Image(systemName: "checkmark").foregroundStyle(Color.accentColor).fontWeight(.semibold) }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)  // plain text, not a tinted button: only the check carries the accent
                    .accessibilityAddTraits(model.selected == icon ? .isSelected : [])
                    .accessibilityIdentifier("app-icon-\(icon.rawValue)")
                }
            } header: { Text("App Icon") } footer: {
                if let message = model.errorMessage { Text(message).foregroundStyle(.red) }
                else { Text("The icon on your Home Screen and in the App Library. The system asks you to confirm.") }
            }
        }
    }
}
