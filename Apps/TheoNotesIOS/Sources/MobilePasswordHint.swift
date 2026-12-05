// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import TheoNotesCore
import SwiftUI

/// The optional reminder that belongs to the Note Password, on iPhone and iPad.
enum MobilePasswordHint {
    static let label = "Password Hint (optional)"
    static let caption = "Anyone who can open Theo Notes can read the hint. Do not write the password in it."
    static func line(_ hint: String) -> String { "Hint: " + hint }
}

/// The hint field with its warning, for the sheets that create or change the password.
struct MobilePasswordHintField: View {
    @Binding var hint: String

    var body: some View {
        Section {
            TextField(MobilePasswordHint.label, text: $hint)
                .accessibilityIdentifier("note-password-hint")
        } footer: {
            Text(MobilePasswordHint.caption)
        }
    }
}

/// The saved hint, for the sheet that unlocks. Draws nothing when there is none.
struct MobilePasswordHintLine: View {
    let store: NoteStore

    var body: some View {
        if let hint = (try? NotePrivacy(store: store).passwordHint) ?? nil {
            Text(verbatim: MobilePasswordHint.line(hint))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .accessibilityIdentifier("saved-password-hint")
        }
    }
}
