// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation
import os

/// What the app shows after `approve`: who asks, from where, when it started, and the number to type.
public struct AIAccessApproval: Equatable, Sendable {
    public var client: String
    public var redirectHost: String
    /// Unix seconds.
    public var started: Int
    public var number: String

    public init(client: String, redirectHost: String, started: Int, number: String) {
        self.client = client; self.redirectHost = redirectHost; self.started = started; self.number = number
    }
}

public enum AIAccessApprovalState: String, Equatable, Sendable {
    case waiting, approved, confirmed
}

/// What the service knows about the subscription of this account (`GET /v1/licence`).
public struct AIAccessSubscription: Equatable, Sendable {
    public enum State: String, Equatable, Sendable {
        case active, ending, pastDue = "past_due", ended, revoked, none
    }
    public var state: State
    /// Until when the subscription runs; nil when the service names no date.
    public var until: Date?
    /// When the shared copy is deleted; only present when it is scheduled for deletion.
    public var deleteAfter: Date?

    public init(state: State, until: Date?, deleteAfter: Date?) {
        self.state = state; self.until = until; self.deleteAfter = deleteAfter
    }
}

public struct AIAccessGrant: Equatable, Sendable, Decodable {
    public var id: String
    public var client: String
    /// Unix seconds.
    public var created: Int
    /// Unix seconds, nil until the connection was used.
    public var lastUsed: Int?

    public init(id: String, client: String, created: Int, lastUsed: Int?) {
        self.id = id; self.client = client; self.created = created; self.lastUsed = lastUsed
    }
}

public struct AIAccessInboxItem: Equatable, Sendable {
    public var id: String
    public var iv: Data
    public var ct: Data
    /// Unix seconds, set by the service. Every device derives the same timestamps from it.
    public var created: Int
}

/// The signed HTTP client of the AI access service (`docs/ai-access-protocol.md`).
public final class AIAccessHTTPTransport: AIAccessTransport, Sendable {
    private let baseURL: URL
    private let keys: AIAccessKeys
    private let session: URLSession
    private let now: @Sendable () -> Date
    private let nonce: @Sendable () -> String
    private let registered = OSAllocatedUnfairLock(initialState: false)

    public init(baseURL: URL, keys: AIAccessKeys, session: URLSession = .shared,
                now: @escaping @Sendable () -> Date = { Date() }, nonce: @escaping @Sendable () -> String = AIAccessHTTPTransport.randomNonce) {
        self.baseURL = baseURL; self.keys = keys; self.session = session; self.now = now; self.nonce = nonce
    }

    public static func randomNonce() -> String {
        Data((0..<18).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    // MARK: Signing

    /// The exact message of the protocol page.
    static func message(method: String, host: String, pathAndQuery: String, account: String, nonce: String, expires: Int, body: Data) -> Data {
        let hash = Data(SHA256.hash(data: body)).base64EncodedString()
        return Data([AIAccessLabels.request, method, host, pathAndQuery, account, nonce, String(expires), hash].joined(separator: "\n").utf8)
    }

    /// Host of the request URL, lowercase, with the port only when it is not the default of the scheme.
    static func hostLine(_ url: URL) -> String {
        let host = (url.host ?? "").lowercased()
        guard let port = url.port, port != (url.scheme?.lowercased() == "http" ? 80 : 443) else { return host }
        return "\(host):\(port)"
    }

    func signedRequest(method: String, path: String, query: String? = nil, body: Data = Data()) throws -> URLRequest {
        let pathAndQuery = query.map { "\(path)?\($0)" } ?? path
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.path = path
        components.percentEncodedQuery = query
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        let account = keys.accountId, nonce = nonce(), expires = Int(now().timeIntervalSince1970) + 120
        let signature = try keys.signingKey.signature(for: Self.message(
            method: method, host: Self.hostLine(request.url!), pathAndQuery: pathAndQuery, account: account, nonce: nonce, expires: expires, body: body))
        request.setValue(account, forHTTPHeaderField: "X-Notes-Account")
        if !registered.withLock({ $0 }) {
            request.setValue(keys.signingKey.publicKey.rawRepresentation.base64EncodedString(), forHTTPHeaderField: "X-Notes-Public-Key")
        }
        request.setValue(nonce, forHTTPHeaderField: "X-Notes-Nonce")
        request.setValue(String(expires), forHTTPHeaderField: "X-Notes-Expires")
        request.setValue(signature.base64EncodedString(), forHTTPHeaderField: "X-Notes-Signature")
        if !body.isEmpty {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    // MARK: Sending

    private func send(_ method: String, _ path: String, query: String? = nil, json: [String: Any]? = nil) async throws -> (Int, Data) {
        let body = try json.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) } ?? Data()
        let request = try signedRequest(method: method, path: path, query: query, body: body)
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch { throw AIAccessTransportError.network }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw AIAccessTransportError.network }
        if (200..<300).contains(status) { registered.withLock { $0 = true } }
        return (status, data)
    }

    private func object(_ data: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:] }

    static func row(_ o: [String: Any]) -> AIAccessScopeRow? {
        guard let version = o["version"] as? Int, let epoch = o["epoch"] as? Int,
              let iv = (o["iv"] as? String).flatMap({ Data(base64Encoded: $0) }),
              let ct = (o["ct"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return nil }
        return AIAccessScopeRow(version: version, epoch: epoch, iv: iv, ct: ct)
    }

    /// Maps a failed answer to the error the app acts on. A 409, 429 or 503 means "try again later".
    func failure(status: Int, data: Data) -> AIAccessTransportError {
        let body = object(data)
        let code = body["error"] as? String ?? ""
        switch (status, code) {
        case (402, _): return .subscriptionRequired
        case (413, "note_too_large"): return .noteTooLarge
        case (413, _): return .tooLarge
        case (409, "epoch_mismatch"): return .epochMismatch
        case (409, "scope_changed"): return .scopeChanged
        case (409, "not_confirmed"): return .notConfirmed
        case (409, "connection_changed"): return .connectionChanged
        case (409, "inbox_not_empty"): return .inboxNotEmpty
        case (400, "invalid_key"): return .invalidKey
        case (404, "licence_unknown"): return .licenceUnknown
        case (410, "licence_revoked"): return .licenceRevoked
        case (409, "licence_move_limit"): return .licenceMoveLimit
        case (410, "licence_ended"): return .licenceEnded
        case (409, "licence_not_newer"): return .licenceNotNewer(until: (body["until"] as? String).flatMap(Self.iso))
        case (409, "version_conflict"):
            if let current = (body["current"] as? [String: Any]).flatMap(Self.row) { return .versionConflict(current: current) }
            return .rejected(code: code)
        case (404, "no_scope"): return .noScope
        case (401, _): return .unauthorized
        case (429, _): return .rateLimited
        case (503, _), (409, "not_ready"): return .tryAgainLater
        default: return status >= 500 ? .server(status: status) : .rejected(code: code)
        }
    }

    private func call(_ method: String, _ path: String, query: String? = nil, json: [String: Any]? = nil,
                      ok: Set<Int> = [200, 204]) async throws -> Data {
        let (status, data) = try await send(method, path, query: query, json: json)
        guard ok.contains(status) else { throw failure(status: status, data: data) }
        return data
    }

    // MARK: AIAccessTransport

    public func scope() async throws -> AIAccessScopeRow? {
        do { return Self.row(object(try await call("GET", "/v1/scope", ok: [200]))) } catch AIAccessTransportError.noScope { return nil }
    }

    public func putScope(_ row: AIAccessScopeRow, ifVersion: Int) async throws -> Int {
        let data = try await call("PUT", "/v1/scope", json: [
            "ifVersion": ifVersion, "epoch": row.epoch, "iv": row.iv.base64EncodedString(), "ct": row.ct.base64EncodedString()], ok: [200])
        guard let version = object(data)["version"] as? Int else { throw AIAccessTransportError.server(status: 200) }
        return version
    }

    public func versions() async throws -> (epoch: Int, scopeVersion: Int, notes: [String: String], bytes: Int) {
        let o = object(try await call("GET", "/v1/copy/versions", ok: [200]))
        guard let epoch = o["epoch"] as? Int, let scopeVersion = o["scopeVersion"] as? Int, let bytes = o["bytes"] as? Int,
              let list = o["notes"] as? [[String: Any]] else { throw AIAccessTransportError.server(status: 200) }
        var notes: [String: String] = [:]
        for item in list { if let id = item["id"] as? String, let v = item["v"] as? String { notes[id] = v } }
        return (epoch, scopeVersion, notes, bytes)
    }

    public func put(id: String, v: String, iv: Data, ct: Data, epoch: Int, scopeVersion: Int) async throws {
        _ = try await call("PUT", "/v1/copy/notes/\(id)", json: [
            "v": v, "iv": iv.base64EncodedString(), "ct": ct.base64EncodedString(), "epoch": epoch, "scopeVersion": scopeVersion])
    }

    public func delete(id: String, scopeVersion: Int) async throws {
        _ = try await call("DELETE", "/v1/copy/notes/\(id)", query: "scopeVersion=\(scopeVersion)")
    }

    // MARK: Approval

    public func approve(code: String, write: Bool) async throws -> AIAccessApproval {
        let o = object(try await call("POST", "/v1/approve", json: ["code": code, "write": write], ok: [200]))
        guard let client = o["client"] as? String, let host = o["redirectHost"] as? String,
              let started = (o["started"] as? NSNumber)?.intValue, let number = o["number"] as? String else { throw AIAccessTransportError.server(status: 200) }
        return AIAccessApproval(client: client, redirectHost: host, started: started, number: number)
    }

    public func approvalState(code: String) async throws -> AIAccessApprovalState {
        let o = object(try await call("GET", "/v1/approve/status", query: "code=\(code)", ok: [200]))
        guard let state = (o["state"] as? String).flatMap(AIAccessApprovalState.init(rawValue:)) else { throw AIAccessTransportError.server(status: 200) }
        return state
    }

    /// Derives K here, sends it once and keeps no reference to it.
    public func finish(code: String, keys: AIAccessKeys, epoch: Int) async throws {
        let k = keys.copyKey(epoch: epoch).withUnsafeBytes { Data($0).base64EncodedString() }
        _ = try await call("POST", "/v1/approve/finish", json: ["code": code, "k": k])
    }

    // MARK: Subscription key

    /// Binds a subscription key to this account. The key is sent once and kept nowhere, not in an error either.
    public func redeem(key: String) async throws -> AIAccessSubscription {
        try Self.subscription(object(try await call("POST", "/v1/licence", json: ["key": key], ok: [200])))
    }

    /// The state the service holds. Any failure to read it (network, 429, 5xx) throws; it never means "ended".
    public func subscription() async throws -> AIAccessSubscription {
        try Self.subscription(object(try await call("GET", "/v1/licence", ok: [200])))
    }

    /// `until` and `deleteAfter` are ISO 8601 text; anything else is an answer this client does not understand.
    static func subscription(_ o: [String: Any]) throws -> AIAccessSubscription {
        guard let state = (o["state"] as? String).flatMap(AIAccessSubscription.State.init(rawValue:)) else { throw AIAccessTransportError.server(status: 200) }
        func date(_ name: String) throws -> Date? {
            guard let raw = o[name], !(raw is NSNull) else { return nil }
            guard let text = raw as? String, let parsed = iso(text) else { throw AIAccessTransportError.server(status: 200) }
            return parsed
        }
        return AIAccessSubscription(state: state, until: try date("until"), deleteAfter: try date("deleteAfter"))
    }

    private static func iso(_ text: String) -> Date? {
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return (try? Date(text, strategy: fractional)) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle()))
    }

    // MARK: Connections, inbox, account

    public func grants() async throws -> [AIAccessGrant] {
        try JSONDecoder().decode([AIAccessGrant].self, from: try await call("GET", "/v1/grants", ok: [200]))
    }

    public func revoke(grantId: String) async throws { _ = try await call("DELETE", "/v1/grants/\(grantId)") }

    public func claimInbox(device: String, max: Int) async throws -> [AIAccessInboxItem] {
        let o = object(try await call("POST", "/v1/inbox/claim", json: ["device": device, "max": Swift.min(max, 50)], ok: [200]))
        return (o["items"] as? [[String: Any]] ?? []).compactMap { item in
            guard let id = item["id"] as? String, let iv = (item["iv"] as? String).flatMap({ Data(base64Encoded: $0) }),
                  let ct = (item["ct"] as? String).flatMap({ Data(base64Encoded: $0) }), let created = (item["created"] as? NSNumber)?.intValue else { return nil }
            return AIAccessInboxItem(id: id, iv: iv, ct: ct, created: created)
        }
    }

    public func ack(device: String, ids: [String]) async throws { _ = try await call("POST", "/v1/inbox/ack", json: ["device": device, "ids": ids]) }

    /// Raises the epoch on the service; the caller rewrites the scope with the new key.
    public func changeKey() async throws -> Int {
        let o = object(try await call("POST", "/v1/epoch", ok: [200]))
        guard let epoch = o["epoch"] as? Int else { throw AIAccessTransportError.server(status: 200) }
        return epoch
    }

    public func turnOff() async throws {
        _ = try await call("DELETE", "/v1/account")
        // The account row is gone, so the next request must register the public key again.
        registered.withLock { $0 = false }
    }
}
