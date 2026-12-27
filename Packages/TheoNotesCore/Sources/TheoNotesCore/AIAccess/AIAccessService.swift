// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation

/// Everything the settings screens ask of the service; `AIAccessHTTPTransport` is the real one.
public protocol AIAccessService: AIAccessTransport, AIAccessInboxTransport, AIAccessKeyChanging {
    func approve(code: String, write: Bool) async throws -> AIAccessApproval
    func approvalState(code: String) async throws -> AIAccessApprovalState
    func finish(code: String, keys: AIAccessKeys, epoch: Int) async throws
    func grants() async throws -> [AIAccessGrant]
    func revoke(grantId: String) async throws
    func turnOff() async throws
    func redeem(key: String) async throws -> AIAccessSubscription
    func subscription() async throws -> AIAccessSubscription
}

extension AIAccessHTTPTransport: AIAccessService {}

extension SettingKey where Value == Bool {
    /// This device has AI access from anywhere turned on. Device-local.
    public static var aiAccessOn: SettingKey<Bool> { .init("aiAccessOn", default: false) }
}

extension SettingKey where Value == Int {
    /// The key epoch this device last saw on the service.
    public static var aiAccessEpoch: SettingKey<Int> { .init("aiAccessEpoch", default: 1) }
}

extension SettingKey where Value == String {
    /// The last subscription state this device saw (JSON, `AIAccessLicence`); never the key itself.
    public static var aiAccessLicence: SettingKey<String> { .init("aiAccessLicence", default: "") }
    /// A random install id for inbox leases (not secret).
    public static var aiAccessDevice: SettingKey<String> { .init("aiAccessDevice", default: "") }
}

/// Where AI access gets the library seed: the one iCloud sync keeps in the Keychain for this library's account.
public enum AIAccessSeedSource {
    /// Keys from the seed of the library's sync account, or nil while there is none on this device (sync never set up,
    /// or the seed not here yet). `seed` reads the Keychain item for an account id.
    public static func keys(accountId: String?, seed: (String) throws -> Data?) -> AIAccessKeys? {
        guard let accountId, let data = try? seed(accountId), data.count == 32 else { return nil }
        return AIAccessKeys(seed: SymmetricKey(data: data))
    }
}
