// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
import TheoNotesCore
@testable import BaerchenIOS

@Suite @MainActor struct MobilePasswordHintTests {
    @Test func theSavedHintReadsBackFromTheLibraryAndTheCopyWarns() throws {
        let library = try MobileLibrary(paths: AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("hint-" + UUID().uuidString)))
        defer { try? FileManager.default.removeItem(at: library.paths.root) }
        let privacy = NotePrivacy(store: library.store)
        _ = try privacy.setPassword("pw", hint: "the blue house")
        #expect(try privacy.passwordHint == "the blue house")
        #expect(MobilePasswordHint.line("the blue house") == "Hint: the blue house")
        #expect(MobilePasswordHint.caption.contains("Do not write the password"))
    }
}
