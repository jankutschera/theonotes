// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import SwiftUI

/// The Dock icon choices of Settings ▸ Appearance ▸ App Icon. macOS has no system call for another
/// app icon, so the choice sets the icon of the running app (`NSApp.applicationIconImage`) and is
/// applied again at every launch. Nothing is written into the signed app: Finder and Launchpad keep
/// the main icon, and updates stay valid.
enum AppIconChoice: String, CaseIterable, Identifiable {
    case main = "AppIcon"
    case flatTheo = "AppIcon-FlatTheo"
    case mark = "AppIcon-Mark"
    case nightGlasses = "AppIcon-NightGlasses"

    static let defaultsKey = "appIconChoice"
    static let caption = "Changes the Dock icon while Theo Notes is open. Finder and Launchpad keep the main icon."

    var id: String { rawValue }

    var title: String {
        switch self {
        case .main: "Theo"
        case .flatTheo: "Flat Theo"
        case .mark: "Mark"
        case .nightGlasses: "Night Glasses"
        }
    }

    /// The bundled artwork (`<name>.icns` beside the other resources); nil for the main icon, which
    /// is the app's own.
    func image(in bundle: Bundle = .main) -> NSImage? {
        guard self != .main, let url = bundle.url(forResource: rawValue, withExtension: "icns") else { return nil }
        return NSImage(contentsOf: url)
    }

    /// The icon the app launched with, read before the first change.
    @MainActor static let launchIcon: NSImage = NSApp.applicationIconImage

    /// The choices this build carries: the main icon and every alternative whose artwork is bundled.
    static func available(in bundle: Bundle = .main) -> [AppIconChoice] {
        allCases.filter { $0 == .main || $0.image(in: bundle) != nil }
    }

    /// The stored choice; one that is unknown or whose artwork is gone counts as the main icon.
    static func stored(defaults: UserDefaults = .standard, in bundle: Bundle = .main) -> AppIconChoice {
        defaults.string(forKey: defaultsKey).flatMap(AppIconChoice.init(rawValue:))
            .flatMap { available(in: bundle).contains($0) ? $0 : nil } ?? .main
    }

    /// Stores the choice and shows it in the Dock. `apply` is `NSApp.applicationIconImage` in the app;
    /// nil there brings the main icon back.
    @MainActor
    static func choose(
        _ choice: AppIconChoice, defaults: UserDefaults = .standard, in bundle: Bundle = .main,
        apply: (NSImage?) -> Void = { NSApp.applicationIconImage = $0 }
    ) {
        _ = launchIcon
        defaults.set(choice.rawValue, forKey: defaultsKey)
        apply(choice.image(in: bundle))
    }

    /// At launch: the Dock shows the stored choice.
    @MainActor
    static func applyStored(defaults: UserDefaults = .standard, in bundle: Bundle = .main) {
        guard stored(defaults: defaults, in: bundle) != .main else { return }
        choose(stored(defaults: defaults, in: bundle), defaults: defaults, in: bundle)
    }
}

/// Settings ▸ Appearance ▸ App Icon: one tile per choice.
struct AppIconSection: View {
    @State private var selection = AppIconChoice.stored()
    private let choices: [AppIconChoice]

    init(choices: [AppIconChoice] = AppIconChoice.available()) { self.choices = choices }

    var body: some View {
        // With only the main icon in this build there is nothing to choose.
        if choices.count > 1 { section }
    }

    private var section: some View {
        Section {
            HStack(spacing: 16) {
                ForEach(choices) { choice in
                    Button { select(choice) } label: { tile(choice) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(choice.title)
                        .accessibilityAddTraits(choice == selection ? [.isSelected] : [])
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("App Icon")
        } footer: {
            Text(AppIconChoice.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tile(_ choice: AppIconChoice) -> some View {
        VStack(spacing: 6) {
            Image(nsImage: choice.image() ?? AppIconChoice.launchIcon)
                .resizable()
                .frame(width: 56, height: 56)
                .padding(4)
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.accentColor, lineWidth: choice == selection ? 2 : 0)
                }
            Text(choice.title)
                .font(.caption)
                .foregroundStyle(choice == selection ? .primary : .secondary)
        }
    }

    private func select(_ choice: AppIconChoice) {
        selection = choice
        AppIconChoice.choose(choice)
    }
}
