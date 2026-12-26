// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation
import Testing
@testable import TheoNotesCore

@Suite struct AIAccessKeysTests {
    /// Made-up seed: bytes 0x00...0x1f. Never a real key.
    static let seed = SymmetricKey(data: Data((0..<32).map { UInt8($0) }))
    static let fixedIV = Data((0..<12).map { UInt8(0xa0 + $0) })
    static let note = AIAccessNote(id: "0194a000-0000-8000-8000-000000000001", title: "Made-up title",
                                   text: "Made-up text with 漢字.\n\nSecond paragraph.", tags: ["alpha", "beta"],
                                   created: "2026-01-02T03:04:05Z", modified: "2026-01-03T04:05:06Z")
    static let scope = AIAccessScope(allNotes: false, onlyTags: ["alpha"], excludeTags: ["private"])
    static let vectorsURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/ai-access/vectors-v1.json")

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    static func raw(_ key: SymmetricKey) -> Data { key.withUnsafeBytes { Data($0) } }

    /// Builds the shared vector file. Other implementations check themselves against it byte for byte.
    static func makeVectors() throws -> [String: Any] {
        let keys = AIAccessKeys(seed: seed)
        let sealed = try AIAccessSeal.seal(note, key: keys.copyKey(epoch: 1), account: keys.accountId, iv: fixedIV)
        let scopeSealed = try AIAccessSeal.sealScope(scope, key: keys.copyKey(epoch: 1), account: keys.accountId, iv: fixedIV)
        let inboxId = "inbox-0001"
        return [
            "format": "ai-access-vectors-v1",
            "seedHex": hex(raw(seed)),
            "labels": ["copy": AIAccessLabels.copy, "auth": AIAccessLabels.auth, "request": AIAccessLabels.request,
                       "version": AIAccessLabels.version, "inbox": AIAccessLabels.inbox],
            "copyKeyEpoch1Hex": hex(raw(keys.copyKey(epoch: 1))),
            "copyKeyEpoch2Hex": hex(raw(keys.copyKey(epoch: 2))),
            "signingPublicKeyHex": hex(keys.signingKey.publicKey.rawRepresentation),
            "accountId": keys.accountId,
            "epoch": 1,
            "note": ["payload": [
                "id": note.id, "title": note.title, "text": note.text, "tags": note.tags,
                "created": note.created, "modified": note.modified,
            ] as [String: Any], "aad": "\(AIAccessLabels.copy):\(keys.accountId):\(note.id)",
                     "ivBase64": sealed.iv.base64EncodedString(), "ctBase64": sealed.ct.base64EncodedString(), "v": sealed.v],
            "scope": ["payload": ["allNotes": scope.allNotes, "onlyTags": scope.onlyTags, "excludeTags": scope.excludeTags] as [String: Any],
                      "aad": "\(AIAccessLabels.copy):\(keys.accountId):scope",
                      "ivBase64": scopeSealed.iv.base64EncodedString(), "ctBase64": scopeSealed.ct.base64EncodedString()],
            "inbox": ["inboxId": inboxId, "noteId": AIAccessKeys.inboxNoteID(inboxId: inboxId)],
        ]
    }

    @Test func derivesTheFixedKAndAccountIdFromAFixedSeed() throws {
        let keys = AIAccessKeys(seed: Self.seed)
        #expect(keys.accountId.count == 32)
        #expect(Self.raw(keys.copyKey(epoch: 1)) != Self.raw(keys.copyKey(epoch: 2)))
        let expectedK1 = HKDF<SHA256>.deriveKey(inputKeyMaterial: Self.seed, salt: Data(),
                                                info: Data("notes-ai-copy:1:1".utf8), outputByteCount: 32)
        #expect(Self.raw(keys.copyKey(epoch: 1)) == Self.raw(expectedK1))
        let expected = try JSONSerialization.data(withJSONObject: Self.makeVectors(), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        if ProcessInfo.processInfo.environment["AI_ACCESS_WRITE_VECTORS"] == "1" {
            try (expected + Data("\n".utf8)).write(to: Self.vectorsURL)
        }
        let onDisk = try Data(contentsOf: Self.vectorsURL)
        #expect(onDisk == expected + Data("\n".utf8), "Fixtures/ai-access/vectors-v1.json is out of date")
    }

    @Test func sealThenOpenRoundTrips() throws {
        let keys = AIAccessKeys(seed: Self.seed)
        let k = keys.copyKey(epoch: 1)
        let sealed = try AIAccessSeal.seal(Self.note, key: k, account: keys.accountId)
        #expect(try AIAccessSeal.open(iv: sealed.iv, ct: sealed.ct, key: k, account: keys.accountId, noteId: Self.note.id) == Self.note)
        #expect(throws: (any Error).self) {
            try AIAccessSeal.open(iv: sealed.iv, ct: sealed.ct, key: k, account: "other", noteId: Self.note.id)
        }
        #expect(throws: (any Error).self) {
            try AIAccessSeal.open(iv: sealed.iv, ct: sealed.ct, key: keys.copyKey(epoch: 2), account: keys.accountId, noteId: Self.note.id)
        }
    }

    @Test func scopeOpensOnlyUnderItsOwnAAD() throws {
        let keys = AIAccessKeys(seed: Self.seed)
        let k = keys.copyKey(epoch: 1)
        let row = try AIAccessSeal.sealScope(Self.scope, key: k, account: keys.accountId)
        #expect(try AIAccessSeal.openScope(iv: row.iv, ct: row.ct, key: k, account: keys.accountId) == Self.scope)
        #expect(throws: (any Error).self) { try AIAccessSeal.openScope(iv: row.iv, ct: row.ct, key: k, account: "other") }
        // A note row never opens as the scope, and the scope never opens as a note.
        let note = try AIAccessSeal.seal(Self.note, key: k, account: keys.accountId)
        #expect(throws: (any Error).self) { try AIAccessSeal.openScope(iv: note.iv, ct: note.ct, key: k, account: keys.accountId) }
        #expect(throws: (any Error).self) {
            try AIAccessSeal.open(iv: row.iv, ct: row.ct, key: k, account: keys.accountId, noteId: "scope")
        }
    }

    @Test func versionIsAnHMACNotAPlainHash() throws {
        let keys = AIAccessKeys(seed: Self.seed)
        let a = try AIAccessSeal.seal(Self.note, key: keys.copyKey(epoch: 1), account: keys.accountId)
        let b = try AIAccessSeal.seal(Self.note, key: keys.copyKey(epoch: 1), account: keys.accountId)
        let c = try AIAccessSeal.seal(Self.note, key: keys.copyKey(epoch: 2), account: keys.accountId)
        #expect(a.v == b.v, "same payload, same key: same version even with a new IV")
        #expect(a.v != c.v, "another key: another version")
        #expect(a.v.count == 64)
        let payload = try AIAccessSeal.payloadBytes(Self.note)
        #expect(a.v != Self.hex(Data(SHA256.hash(data: Data(AIAccessLabels.version.utf8) + payload))))
        var edited = Self.note; edited.title = "Another title"
        #expect(try AIAccessSeal.seal(edited, key: keys.copyKey(epoch: 1), account: keys.accountId).v != a.v)
    }

    @Test func textOverOneMillionBytesIsCutWithTheMarker() throws {
        let marker = "\n\n[Truncated for AI access]"
        let big = String(repeating: "a", count: 1_000_001)
        let cut = AIAccessNote.cappedText(big)
        #expect(cut == String(repeating: "a", count: 1_000_000) + marker)
        #expect(AIAccessNote.cappedText("short") == "short")
        let exact = String(repeating: "b", count: 1_000_000)
        #expect(AIAccessNote.cappedText(exact) == exact)
        // A cut never splits a multi-byte character: 3-byte characters, 1,000,000 is not a multiple of 3.
        let wide = String(repeating: "漢", count: 400_000)
        let cutWide = AIAccessNote.cappedText(wide)
        #expect(cutWide.hasSuffix(marker))
        #expect(cutWide.utf8.count - marker.utf8.count <= 1_000_000)
        #expect(cutWide.utf8.count - marker.utf8.count == 999_999)
    }

    @Test func aTextOfOnlyQuotesAndLineBreaksIsCutUntilTheSealedNoteFits() throws {
        let nasty = String(repeating: "\"\n", count: 500_000)     // 1,000,000 bytes, 3,000,000 as JSON
        var note = Self.note
        note.text = nasty
        let fitted = note.fitted()
        let payload = try AIAccessSeal.payloadBytes(fitted)
        #expect(payload.count <= 1_400_000 - 16)
        #expect(fitted.text.hasSuffix("\n\n[Truncated for AI access]"))
        #expect(fitted.text.count > 100_000, "cut to fit, not to nothing")
        let keys = AIAccessKeys(seed: Self.seed)
        #expect(try AIAccessSeal.seal(fitted, key: keys.copyKey(epoch: 1), account: keys.accountId).ct.count <= 1_400_000)
        #expect(Self.note.fitted() == Self.note, "a small note is unchanged")
    }

    @Test func inboxNoteIDIsStableAndShapedLikeAStoreIdWithVersionEight() {
        let id = AIAccessKeys.inboxNoteID(inboxId: "inbox-0001")
        #expect(id == AIAccessKeys.inboxNoteID(inboxId: "inbox-0001"))
        #expect(id != AIAccessKeys.inboxNoteID(inboxId: "inbox-0002"))
        let parts = id.split(separator: "-").map(String.init)
        #expect(parts.map(\.count) == [8, 4, 4, 4, 12])
        #expect(id == id.lowercased())
        #expect(parts[2].first == "8")
        #expect("89ab".contains(parts[3].first!))
        let digest = Data(SHA256.hash(data: Data("notes-ai-inbox:1:inbox-0001".utf8)))
        #expect(Self.hex(digest.prefix(4)) == parts[0])
    }
}
