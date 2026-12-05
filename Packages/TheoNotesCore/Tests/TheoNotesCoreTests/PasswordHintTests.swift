// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

/// The password hint (1.3 C14): the person's words beside the wrapped key, nothing more.
@Suite struct PasswordHintTests {
    @Test func theHintIsKeptAsWrittenOnOneCappedLine() {
        #expect(CryptoEnvelope.cleanedHint(nil) == nil)
        #expect(CryptoEnvelope.cleanedHint(" \n ") == nil)
        #expect(CryptoEnvelope.cleanedHint("  the blue house\nsecond line ") == "the blue house second line")
        #expect(CryptoEnvelope.cleanedHint(String(repeating: "a", count: 500))?.count == CryptoEnvelope.maxHintLength)
    }

    @Test func theHintNeitherComesFromThePasswordNorIsCheckedAgainstIt() throws {
        let (plain, _) = try CryptoEnvelope.create(password: "correct horse")
        #expect(plain.hint == nil, "no hint unless one is written")
        // Saying the password in the hint is the person's choice; the app never compares the two.
        let (same, _) = try CryptoEnvelope.create(password: "correct horse", hint: "correct horse")
        #expect(same.shownHint == "correct horse")
        _ = try same.unwrap(password: "correct horse")
    }

    @Test func theHintDoesNotTakePartInUnlockingAndOlderEnvelopesStillRead() throws {
        let (envelope, key) = try CryptoEnvelope.create(password: "pw", hint: "first pet")
        var edited = envelope
        edited.hint = "something else"
        #expect(try edited.unwrap(password: "pw") == key)
        edited.hint = nil
        let old = try JSONEncoder().encode(edited)
        #expect(!String(decoding: old, as: UTF8.self).contains("hint"), "no key at all without a hint")
        #expect(try JSONDecoder().decode(CryptoEnvelope.self, from: old).hint == nil)
    }

    @Test func aPasswordChangeKeepsOnlyTheHintGivenWithIt() throws {
        let (envelope, _) = try CryptoEnvelope.create(password: "old", hint: "about the old one")
        #expect(try envelope.rewrapped(oldPassword: "old", newPassword: "new").hint == nil)
        #expect(try envelope.rewrapped(oldPassword: "old", newPassword: "new", hint: "about the new one").hint == "about the new one")
    }

    @Test func theLibraryStoresAndReturnsTheHint() throws {
        let tmp = try TempPaths()
        let privacy = NotePrivacy(store: NoteStore(db: try AppDatabase.inMemory(), notifier: nil, paths: tmp.paths))
        #expect(try privacy.passwordHint == nil)
        _ = try privacy.setPassword("pw", hint: " where we met ")
        #expect(try privacy.passwordHint == "where we met")
        try privacy.changePassword(from: "pw", to: "pw2")
        #expect(try privacy.passwordHint == nil)
    }
}
