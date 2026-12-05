// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import TheoNotesCore
import SwiftUI
import Testing
@testable import TheoNotes

/// The password hint in the Mac sheets (1.3 C14), with pictures for the design pass.
@MainActor @Suite(.serialized) struct PasswordHintSheetTests {
    @Test func createAsksForAHintAndUnlockShowsIt() async throws {
        let fx = try PrivacyFixture()
        defer { fx.destroy() }
        let create = PasswordSheetModel(kind: .create, vault: fx.vault)
        #expect(create.offersHint && create.savedHint == nil)
        #expect(create.visibleStrings.contains(PasswordSheetModel.hintCaption))
        create.password = "pw"
        create.confirmation = "pw"
        create.hint = "the blue house"
        try await UISnapshot.write(PasswordSheetView(model: create), size: CGSize(width: 400, height: 380), name: "password-create-hint")
        await create.submit()
        let unlock = PasswordSheetModel(kind: .unlock(.lockNotes), vault: fx.vault)
        #expect(!unlock.offersHint)
        #expect(unlock.savedHint == "the blue house")
        #expect(unlock.visibleStrings.contains("Hint: the blue house"))
        for (name, appearance) in [("password-unlock-hint-light", NSAppearance.Name.aqua), ("password-unlock-hint-dark", .darkAqua)] {
            try await UISnapshot.write(PasswordSheetView(model: unlock), size: CGSize(width: 400, height: 220), name: name, appearance: appearance)
        }
        let change = PasswordSheetModel(kind: .change, vault: fx.vault)
        #expect(change.offersHint && change.hint.isEmpty)
        try await UISnapshot.write(PasswordSheetView(model: change), size: CGSize(width: 400, height: 420), name: "password-change-hint")
    }
}
