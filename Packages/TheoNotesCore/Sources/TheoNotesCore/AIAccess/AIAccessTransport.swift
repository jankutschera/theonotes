// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// Failures of the AI access service, as the wire protocol names them (`docs/ai-access-protocol.md`).
public enum AIAccessTransportError: Error, Equatable, Sendable {
    case subscriptionRequired
    /// The copy is over its size or note limit (`copy_too_large`).
    case tooLarge
    /// One sealed note is over its limit (`note_too_large`).
    case noteTooLarge
    case epochMismatch
    case scopeChanged
    case notConfirmed
    /// `finish` found AI access turned off or the key changed during the login: nothing was connected, nothing deleted.
    case connectionChanged
    /// A key change was refused because inbox entries are still waiting (also leased ones).
    case inboxNotEmpty
    /// The subscription key has the wrong format or signature.
    case invalidKey
    /// The service does not know the key yet; try again later.
    case licenceUnknown
    case licenceRevoked
    /// The key was moved to another account too often.
    case licenceMoveLimit
    /// The key belongs to a subscription that has ended (410 `licence_ended`).
    case licenceEnded
    /// The account already has a subscription that runs longer (409 `licence_not_newer`); `until` is when it ends.
    case licenceNotNewer(until: Date?)
    case noScope
    /// The scope was changed by another device; carries the row now stored.
    case versionConflict(current: AIAccessScopeRow)
    case unauthorized
    /// 429: try again later, never a reason to change or delete anything.
    case rateLimited
    /// 503, or 409 `not_ready`: try again later.
    case tryAgainLater
    /// Any other refusal, with the service's error code.
    case rejected(code: String)
    case server(status: Int)
    case network
}

/// What a device needs from the service to keep the AI copy current.
public protocol AIAccessTransport: Sendable {
    /// The shared scope row, or nil when AI access is not on for the account.
    func scope() async throws -> AIAccessScopeRow?
    /// Writes the scope at `ifVersion` and returns the new version; throws `.versionConflict` when it moved.
    func putScope(_ row: AIAccessScopeRow, ifVersion: Int) async throws -> Int
    func versions() async throws -> (epoch: Int, scopeVersion: Int, notes: [String: String], bytes: Int)
    func put(id: String, v: String, iv: Data, ct: Data, epoch: Int, scopeVersion: Int) async throws
    func delete(id: String, scopeVersion: Int) async throws
}
