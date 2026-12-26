// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation

public enum AIAccessError: Error, Equatable, Sendable {
    case invalidKey
}

/// Keys of AI access from anywhere, all derived from the library seed a device already holds.
/// The copy key K never leaves the device except inside the one approval request that completes a grant.
public struct AIAccessKeys: Sendable {
    private let seed: SymmetricKey
    public let signingKey: Curve25519.Signing.PrivateKey

    public init(seed: SymmetricKey) {
        self.seed = seed
        let raw = HKDF<SHA256>.deriveKey(inputKeyMaterial: seed, salt: Data(),
                                         info: Data(AIAccessLabels.auth.utf8), outputByteCount: 32)
        // 32 bytes is always a valid Ed25519 seed.
        self.signingKey = try! Curve25519.Signing.PrivateKey(rawRepresentation: raw.withUnsafeBytes { Data($0) })
    }

    /// HKDF-SHA256(seed, info `notes-ai-copy:1:<epoch>`), 32 bytes.
    public func copyKey(epoch: Int) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: seed, salt: Data(),
                               info: Data("\(AIAccessLabels.copy):\(epoch)".utf8), outputByteCount: 32)
    }

    /// Lowercase hex of SHA-256(raw public key), first 32 characters.
    public var accountId: String {
        String(Data(SHA256.hash(data: signingKey.publicKey.rawRepresentation)).hexString.prefix(32))
    }

    /// Note id for an inbox item: SHA-256(`notes-ai-inbox:1:<inboxId>`), first 16 bytes, version 8, variant 10,
    /// formatted like the store's lowercase hyphenated ids.
    public static func inboxNoteID(inboxId: String) -> String {
        var bytes = Array(SHA256.hash(data: Data("\(AIAccessLabels.inbox):\(inboxId)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }
        return [hex[0..<4], hex[4..<6], hex[6..<8], hex[8..<10], hex[10..<16]].map { $0.joined() }.joined(separator: "-")
    }
}

extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}

/// AES-256-GCM sealing of AI copy rows. The AAD binds a row to its account and kind of row.
public enum AIAccessSeal {
    public struct Sealed: Equatable, Sendable {
        public let iv: Data
        public let ct: Data
        public let v: String
    }

    static func aad(account: String, id: String) -> Data { Data("\(AIAccessLabels.copy):\(account):\(id)".utf8) }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    public static func payloadBytes(_ note: AIAccessNote) throws -> Data { try encoder.encode(note) }

    /// `iv` is random unless a test pins it. `v` is HMAC-SHA256(K, `notes-ai-version:1` + payload bytes), hex.
    public static func seal(_ note: AIAccessNote, key: SymmetricKey, account: String, iv: Data? = nil) throws -> Sealed {
        let payload = try payloadBytes(note)
        let box = try seal(payload, key: key, aad: aad(account: account, id: note.id), iv: iv)
        let mac = HMAC<SHA256>.authenticationCode(for: Data(AIAccessLabels.version.utf8) + payload, using: key)
        return Sealed(iv: box.iv, ct: box.ct, v: Data(mac).hexString)
    }

    public static func sealScope(_ scope: AIAccessScope, key: SymmetricKey, account: String, iv: Data? = nil) throws -> (iv: Data, ct: Data) {
        try seal(encoder.encode(scope), key: key, aad: aad(account: account, id: "scope"), iv: iv)
    }

    public static func open(iv: Data, ct: Data, key: SymmetricKey, account: String, noteId: String) throws -> AIAccessNote {
        try JSONDecoder().decode(AIAccessNote.self, from: openBytes(iv: iv, ct: ct, key: key, aad: aad(account: account, id: noteId)))
    }

    public static func openScope(iv: Data, ct: Data, key: SymmetricKey, account: String) throws -> AIAccessScope {
        try JSONDecoder().decode(AIAccessScope.self, from: openBytes(iv: iv, ct: ct, key: key, aad: aad(account: account, id: "scope")))
    }

    /// Inbox items are sealed by the server with the key a grant carries; the device opens them here.
    public static func openInbox(iv: Data, ct: Data, key: SymmetricKey, account: String, inboxId: String) throws -> Data {
        try openBytes(iv: iv, ct: ct, key: key, aad: aad(account: account, id: "inbox:\(inboxId)"))
    }

    /// The service seals inbox items with the key a connection carries; tests do it here.
    static func sealInbox(_ payload: Data, key: SymmetricKey, account: String, inboxId: String, iv: Data? = nil) throws -> (iv: Data, ct: Data) {
        try seal(payload, key: key, aad: aad(account: account, id: "inbox:\(inboxId)"), iv: iv)
    }

    private static func seal(_ plain: Data, key: SymmetricKey, aad: Data, iv: Data?) throws -> (iv: Data, ct: Data) {
        let nonce = try iv.map { try AES.GCM.Nonce(data: $0) } ?? AES.GCM.Nonce()
        let box = try AES.GCM.seal(plain, using: key, nonce: nonce, authenticating: aad)
        return (Data(nonce), box.ciphertext + box.tag)
    }

    private static func openBytes(iv: Data, ct: Data, key: SymmetricKey, aad: Data) throws -> Data {
        guard ct.count >= 16 else { throw AIAccessError.invalidKey }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv), ciphertext: ct.dropLast(16), tag: ct.suffix(16))
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }
}
