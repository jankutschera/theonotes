// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// Everything the settings screens ask of the service; `AIAccessHTTPTransport` is the real one.
public protocol AIAccessService: AIAccessTransport, AIAccessInboxTransport, AIAccessKeyChanging {
    func approve(code: String, write: Bool) async throws -> AIAccessApproval
    func approvalState(code: String) async throws -> AIAccessApprovalState
    func finish(code: String, keys: AIAccessKeys, epoch: Int) async throws
    func grants() async throws -> [AIAccessGrant]
    func revoke(grantId: String) async throws
    func turnOff() async throws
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
    /// A random install id for inbox leases (not secret).
    public static var aiAccessDevice: SettingKey<String> { .init("aiAccessDevice", default: "") }
}
