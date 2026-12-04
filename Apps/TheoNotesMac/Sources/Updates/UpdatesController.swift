// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Combine
import Observation
import Sparkle
import SwiftUI

/// In-app updates through Sparkle 2: Theo Notes ▸ Check for Updates… and one check a day. Sparkle owns the
/// update window, the download, the signature checks, the replacement and the relaunch; the feed address, the
/// public key and the defaults are the `SU…` keys of Info.plist.
@MainActor
@Observable
final class UpdatesController {
    /// Only the Release configuration says YES (project.yml THEONOTES_UPDATES). A development build or an
    /// install built from source must never replace itself with the published app.
    static let availableInfoKey = "THEONOTES_UpdatesAvailable"

    static func isAvailable(infoDictionary: [String: Any]?) -> Bool {
        infoDictionary?[availableInfoKey] as? String == "YES"
    }

    private(set) var canCheckForUpdates = false
    private(set) var checksAutomatically = false

    @ObservationIgnored private let sparkle: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: Set<AnyCancellable> = []

    var isAvailable: Bool { sparkle != nil }

    init(available: Bool) {
        sparkle = available
            ? SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil) : nil
        guard let updater = sparkle?.updater else { return }
        updater.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] value in MainActor.assumeIsolated { self?.canCheckForUpdates = value } }
            .store(in: &observations)
        // The update window can change this too, so the setting follows the updater.
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .sink { [weak self] value in MainActor.assumeIsolated { self?.checksAutomatically = value } }
            .store(in: &observations)
    }

    /// The updater of the real app; unit-test runs and builds without updates make none.
    static func live(bundle: Bundle = .main) -> UpdatesController {
        UpdatesController(available: !isRunningUnitTests && isAvailable(infoDictionary: bundle.infoDictionary))
    }

    func checkForUpdates() {
        sparkle?.checkForUpdates(nil)
    }

    func setChecksAutomatically(_ on: Bool) {
        sparkle?.updater.automaticallyChecksForUpdates = on
    }
}

/// Theo Notes ▸ Check for Updates…, directly under About.
struct UpdateCommands: Commands {
    static let title = "Check for Updates\u{2026}"

    let controller: UpdatesController

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(Self.title) { controller.checkForUpdates() }
                .disabled(!controller.canCheckForUpdates)
        }
    }
}

/// Settings ▸ General ▸ Updates.
struct UpdateSettingsSection: View {
    let controller: UpdatesController

    var body: some View {
        Section {
            Toggle(
                "Check for updates automatically",
                isOn: Binding(get: { controller.checksAutomatically }, set: { controller.setChecksAutomatically($0) }))
        } header: {
            Text("Updates")
        } footer: {
            Text("Once a day. Theo Notes asks before it installs, unless you choose otherwise in the update window.")
                .foregroundStyle(.secondary)
        }
    }
}
