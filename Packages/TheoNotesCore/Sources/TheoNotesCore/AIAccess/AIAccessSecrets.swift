// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation
import Security

/// One secret in the Keychain. Nothing here logs, prints or puts the bytes into an error.
public protocol AIAccessSecretStore: Sendable {
    func read() throws -> Data?
    /// Adds the item; an item that already exists with another value is never overwritten.
    func add(_ value: Data) throws
    func remove() throws
}

public enum AIAccessSecretError: Error, Equatable, Sendable {
    case exists
    case keychain(status: Int32)
}

/// Neutral service names, listed in `docs/crypto-labels.md`.
public struct AIAccessKeychainItem: AIAccessSecretStore {
    /// The random seed of a Mac without iCloud sync, on this device only.
    public static let deviceKeyService = "theonotes-ai-device-key:1"
    /// The subscription key, in the iCloud-synced Keychain so every device of the person has it.
    public static let subscriptionKeyService = "theonotes-ai-subscription-key:1"

    public let service: String
    public let synchronizable: Bool
    public let accessGroup: String

    public init(service: String, synchronizable: Bool, accessGroup: String = AppIdentity.current.keychainAccessGroup) {
        self.service = service; self.synchronizable = synchronizable; self.accessGroup = accessGroup
    }

    public static func deviceKey() -> AIAccessKeychainItem {
        #if DEBUG
        // A debug build can act as a second Mac of the same person: another suffix is another own key, so another account.
        if let suffix = ProcessInfo.processInfo.environment["THEONOTES_AI_ACCESS_DEVICE_KEY_SUFFIX"], !suffix.isEmpty {
            return .init(service: deviceKeyService + "." + suffix, synchronizable: false)
        }
        #endif
        return .init(service: deviceKeyService, synchronizable: false)
    }
    public static func subscriptionKey() -> AIAccessKeychainItem { .init(service: subscriptionKeyService, synchronizable: true) }

    private var query: [CFString: Any] {
        KeychainCloudKeySeedStore.base(service: service, account: "default", synchronizable: synchronizable, accessGroup: accessGroup)
    }

    public func read() throws -> Data? {
        var search = query
        search[kSecReturnData] = true
        search[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw AIAccessSecretError.keychain(status: status) }
        return result as? Data
    }

    public func add(_ value: Data) throws {
        let status = SecItemAdd(KeychainCloudKeySeedStore.addAttributes(query, value: value, synchronizable: synchronizable) as CFDictionary, nil)
        if status == errSecDuplicateItem { throw AIAccessSecretError.exists }
        guard status == errSecSuccess else { throw AIAccessSecretError.keychain(status: status) }
    }

    public func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AIAccessSecretError.keychain(status: status) }
    }
}

/// For tests and previews.
public final class AIAccessMemorySecret: AIAccessSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?
    public init(_ value: Data? = nil) { self.value = value }
    public func read() throws -> Data? { lock.withLock { value } }
    public func add(_ new: Data) throws { try lock.withLock { if value != nil { throw AIAccessSecretError.exists }; value = new } }
    public func remove() throws { lock.withLock { value = nil } }
}

/// Where the keys of AI access come from. The sync key is used when it is there, unless AI access is on with a key of this
/// device: that device stays on its own key, also when iCloud sync is turned on later, until AI access is turned off and on
/// again. With AI access off an own key is of no use once the sync key is there, and is let go. While sync is on but its key
/// has not arrived nothing is made. Without sync the device makes its own random key once, in this Mac's Keychain.
public enum AIAccessKeySource {
    public enum Resolution: Sendable {
        case keys(AIAccessKeys, own: Bool)
        /// iCloud sync is on, its key has not arrived yet: wait, do not make one.
        case waitingForSync
        case unavailable
    }

    public static func resolve(syncOn: Bool, accountId: String?, syncSeed: (String) throws -> Data?, own: any AIAccessSecretStore,
                               featureOn: Bool = true,
                               random: () -> Data = { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }) -> Resolution {
        func keys(_ data: Data?) -> AIAccessKeys? { data.flatMap { $0.count == 32 ? AIAccessKeys(seed: SymmetricKey(data: $0)) : nil } }
        let stored: Data?
        do { stored = try own.read() } catch { return .unavailable }
        let sync = syncOn ? AIAccessSeedSource.keys(accountId: accountId, seed: syncSeed) : nil
        if let found = keys(stored) {
            if !featureOn, syncOn {
                // An own key nobody uses yet must not carry a turn-on into its own account while the sync key is on its way.
                guard let sync else { return .waitingForSync }
                try? own.remove(); return .keys(sync, own: false)
            }
            return .keys(found, own: true)
        }
        if syncOn {
            guard let sync else { return .waitingForSync }
            return .keys(sync, own: false)
        }
        let seed = random()
        do { try own.add(seed) } catch AIAccessSecretError.exists {
            // Another start of the app made it first.
            guard let again = try? own.read(), let found = keys(again) else { return .unavailable }
            return .keys(found, own: true)
        } catch { return .unavailable }
        return keys(seed).map { .keys($0, own: true) } ?? .unavailable
    }
}
