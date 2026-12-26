// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation
import os
import Testing
@testable import TheoNotesCore

/// Answers every request of a test session from a closure and records what was sent.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Sent { var request: URLRequest; var body: Data }
    static let state = OSAllocatedUnfairLock(initialState: (handler: { @Sendable (_: Sent) -> (Int, Data) in (200, Data()) }, sent: [Sent]()))

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; body.append(buffer, count: n) }
        }
        let sent = Sent(request: request, body: body)
        let handler = Self.state.withLock { $0.sent.append(sent); return $0.handler }
        let (status, data) = handler(sent)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func reset(_ handler: @escaping @Sendable (Sent) -> (Int, Data)) { state.withLock { $0.handler = handler; $0.sent = [] } }
    static var sent: [Sent] { state.withLock { $0.sent } }
}

@Suite(.serialized) struct AIAccessHTTPTransportTests {
    static let keys = AIAccessKeys(seed: AIAccessKeysTests.seed)

    static func transport(base: String = "https://ai.example.test") -> AIAccessHTTPTransport {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return AIAccessHTTPTransport(baseURL: URL(string: base)!, keys: keys, session: URLSession(configuration: config),
                                     now: { Date(timeIntervalSince1970: 1_800_000_000) }, nonce: { "nonce-fixed-0001" })
    }

    static func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    @Test func signsTheExactMessageOfTheProtocolPage() async throws {
        StubURLProtocol.reset { _ in (200, Self.json(["version": 3, "epoch": 1, "iv": "AAAA", "ct": "AAAA"])) }
        _ = try await Self.transport(base: "https://AI.Example.test").scope()
        let sent = try #require(StubURLProtocol.sent.first)
        let h = { (name: String) in sent.request.value(forHTTPHeaderField: name) ?? "" }
        let account = Self.keys.accountId
        #expect(h("X-Notes-Account") == account)
        #expect(h("X-Notes-Nonce") == "nonce-fixed-0001")
        #expect(h("X-Notes-Expires") == "1800000120")
        // Built by hand from the protocol page, not by the code under test.
        let emptyBodyHash = "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="
        let expected = "notes-ai-request:1\nGET\nai.example.test\n/v1/scope\n\(account)\nnonce-fixed-0001\n1800000120\n\(emptyBodyHash)"
        let signature = try #require(Data(base64Encoded: h("X-Notes-Signature")))
        #expect(Self.keys.signingKey.publicKey.isValidSignature(signature, for: Data(expected.utf8)))
    }

    @Test func theHostLineKeepsANonDefaultPortOnly() async throws {
        StubURLProtocol.reset { _ in (404, Self.json(["error": "no_scope"])) }
        _ = try await Self.transport(base: "https://Host.test:8443").scope()
        let sent = try #require(StubURLProtocol.sent.first)
        let signature = try #require(Data(base64Encoded: sent.request.value(forHTTPHeaderField: "X-Notes-Signature") ?? ""))
        let line = "notes-ai-request:1\nGET\nhost.test:8443\n/v1/scope\n\(Self.keys.accountId)\nnonce-fixed-0001\n1800000120\n47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="
        #expect(Self.keys.signingKey.publicKey.isValidSignature(signature, for: Data(line.utf8)))
        #expect(AIAccessHTTPTransport.hostLine(URL(string: "https://host.test:443/x")!) == "host.test")
    }

    @Test func sendsThePublicKeyOnlyUntilTheServiceKnowsTheAccount() async throws {
        StubURLProtocol.reset { _ in (200, Self.json(["items": []])) }
        let transport = Self.transport()
        _ = try await transport.claimInbox(device: "d", max: 5)
        _ = try await transport.claimInbox(device: "d", max: 5)
        let sent = StubURLProtocol.sent
        #expect(sent[0].request.value(forHTTPHeaderField: "X-Notes-Public-Key") == Self.keys.signingKey.publicKey.rawRepresentation.base64EncodedString())
        #expect(sent[1].request.value(forHTTPHeaderField: "X-Notes-Public-Key") == nil)
    }

    @Test func sendsThePublicKeyAgainAfterTheAccountWasDeleted() async throws {
        StubURLProtocol.reset { _ in (204, Data()) }
        let transport = Self.transport()
        try await transport.turnOff()
        try await transport.turnOff()
        let sent = StubURLProtocol.sent
        #expect(sent[0].request.value(forHTTPHeaderField: "X-Notes-Public-Key") != nil)
        #expect(sent[1].request.value(forHTTPHeaderField: "X-Notes-Public-Key") != nil)
    }

    @Test func grantsCarryTimesAsUnixSeconds() async throws {
        StubURLProtocol.reset { _ in (200, Self.json([["id": "g1", "client": "Claude", "created": 1_800_000_000, "lastUsed": 1_800_000_500],
                                                       ["id": "g2", "client": "Other", "created": 1_800_000_100, "lastUsed": NSNull()]])) }
        let grants = try await Self.transport().grants()
        #expect(grants == [AIAccessGrant(id: "g1", client: "Claude", created: 1_800_000_000, lastUsed: 1_800_000_500),
                           AIAccessGrant(id: "g2", client: "Other", created: 1_800_000_100, lastUsed: nil)])
    }

    // MARK: Subscription key

    static let madeUpKey = "made-up-subscription-key-0001"

    @Test func redeemSendsTheKeySignedAndReadsTheState() async throws {
        StubURLProtocol.reset { _ in (200, Self.json(["state": "active", "until": "2027-01-09T00:00:00.000Z"])) }
        let subscription = try await Self.transport().redeem(key: Self.madeUpKey)
        #expect(subscription == AIAccessSubscription(state: .active, until: Date(timeIntervalSince1970: 1_799_452_800), deleteAfter: nil))
        let sent = try #require(StubURLProtocol.sent.first)
        #expect(sent.request.httpMethod == "POST" && sent.request.url?.path == "/v1/licence")
        #expect(sent.request.value(forHTTPHeaderField: "X-Notes-Signature") != nil)
        #expect(try #require(JSONSerialization.jsonObject(with: try #require(sent.body)) as? [String: Any]) as NSDictionary == ["key": Self.madeUpKey] as NSDictionary)
    }

    @Test func theKeyNeverAppearsInAnErrorOrItsDescription() async throws {
        StubURLProtocol.reset { _ in (400, Self.json(["error": "invalid_key"])) }
        do { _ = try await Self.transport().redeem(key: Self.madeUpKey); Issue.record("expected an error") } catch {
            #expect(!"\(error)".contains(Self.madeUpKey) && !error.localizedDescription.contains(Self.madeUpKey))
        }
    }

    @Test func subscriptionReadsStateUntilAndDeleteAfterAsIsoText() async throws {
        StubURLProtocol.reset { _ in (200, Self.json(["state": "ended", "until": "2027-01-09T10:00:00Z", "deleteAfter": "2027-02-08T10:00:00.500Z"])) }
        let subscription = try await Self.transport().subscription()
        #expect(subscription.state == .ended)
        #expect(subscription.until == Date(timeIntervalSince1970: 1_799_488_800))
        #expect(subscription.deleteAfter == Date(timeIntervalSince1970: 1_799_488_800 + 30 * 86_400 + 0.5))
        #expect(StubURLProtocol.sent.first?.request.httpMethod == "GET" && StubURLProtocol.sent.first?.request.url?.path == "/v1/licence")
    }

    @Test func subscriptionWithoutADateAndWithStateNoneHasNoDates() async throws {
        StubURLProtocol.reset { _ in (200, Self.json(["state": "none"])) }
        #expect(try await Self.transport().subscription() == AIAccessSubscription(state: .none, until: nil, deleteAfter: nil))
    }

    @Test(arguments: [("active", AIAccessSubscription.State.active), ("ending", .ending), ("past_due", .pastDue), ("ended", .ended), ("revoked", .revoked), ("none", .none)])
    func everyStateOfTheProtocolIsKnown(raw: String, expected: AIAccessSubscription.State) async throws {
        StubURLProtocol.reset { _ in (200, Self.json(["state": raw])) }
        #expect(try await Self.transport().subscription().state == expected)
    }

    @Test(arguments: [
        "{}", #"{"state":"paused"}"#, #"{"state":"active","until":1800000000}"#, #"{"state":"active","until":"not a date"}"#, #"{"state":"ended","deleteAfter":5}"#])
    func anAnswerItDoesNotUnderstandIsAnErrorNeverAnEndedSubscription(_ body: String) async throws {
        StubURLProtocol.reset { _ in (200, Data(body.utf8)) }
        await #expect(throws: AIAccessTransportError.server(status: 200)) { _ = try await Self.transport().subscription() }
    }

    @Test(arguments: [(429, AIAccessTransportError.rateLimited), (503, .tryAgainLater), (500, .server(status: 500)), (502, .server(status: 502))])
    func aFailureToReadTheSubscriptionNeverMeansEnded(status: Int, expected: AIAccessTransportError) async throws {
        StubURLProtocol.reset { _ in (status, Self.json(["error": "x"])) }
        await #expect(throws: expected) { _ = try await Self.transport().subscription() }
    }

    @Test func aNetworkFailureReadingTheSubscriptionIsTheNetworkError() async throws {
        let config = URLSessionConfiguration.ephemeral
        let transport = AIAccessHTTPTransport(baseURL: URL(string: "https://127.0.0.1:1")!, keys: Self.keys, session: URLSession(configuration: config))
        await #expect(throws: AIAccessTransportError.network) { _ = try await transport.subscription() }
    }

    @Test func approveSendsNoKeyMaterial() async throws {
        StubURLProtocol.reset { _ in (200, Self.json(["client": "Claude", "redirectHost": "claude.ai", "started": 1_800_000_000, "number": "123456"])) }
        let approval = try await Self.transport().approve(code: "ABCD2345", write: true)
        #expect(approval == AIAccessApproval(client: "Claude", redirectHost: "claude.ai", started: 1_800_000_000, number: "123456"))
        let body = try #require(StubURLProtocol.sent.first?.body)
        #expect(try #require(JSONSerialization.jsonObject(with: body) as? [String: Any]).keys.sorted() == ["code", "write"])
        let text = String(decoding: body, as: UTF8.self)
        for epoch in 1...3 {
            let k = Self.keys.copyKey(epoch: epoch).withUnsafeBytes { Data($0) }
            #expect(!text.contains(k.base64EncodedString()) && !text.contains(AIAccessKeysTests.hex(k)))
        }
    }

    @Test func finishSendsTheKeyOfTheEpochOnce() async throws {
        StubURLProtocol.reset { _ in (204, Data()) }
        try await Self.transport().finish(code: "ABCD2345", keys: Self.keys, epoch: 2)
        let body = try #require(StubURLProtocol.sent.first?.body)
        let o = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(o["k"] as? String == Self.keys.copyKey(epoch: 2).withUnsafeBytes { Data($0).base64EncodedString() })
    }

    @Test func mapsStatusesToErrors() async throws {
        let current = AIAccessScopeRow(version: 4, epoch: 1, iv: Data([1]), ct: Data([2]))
        let cases: [(Int, [String: Any], AIAccessTransportError)] = [
            (402, ["error": "subscription_required"], .subscriptionRequired),
            (413, ["error": "copy_too_large"], .tooLarge),
            (413, ["error": "note_too_large"], .noteTooLarge),
            (409, ["error": "epoch_mismatch"], .epochMismatch),
            (409, ["error": "scope_changed"], .scopeChanged),
            (409, ["error": "not_confirmed"], .notConfirmed),
            (409, ["error": "not_ready"], .tryAgainLater),
            (409, ["error": "connection_changed"], .connectionChanged),
            (409, ["error": "inbox_not_empty"], .inboxNotEmpty),
            (400, ["error": "invalid_key"], .invalidKey),
            (404, ["error": "licence_unknown"], .licenceUnknown),
            (410, ["error": "licence_revoked"], .licenceRevoked),
            (409, ["error": "licence_move_limit"], .licenceMoveLimit),
            (410, ["error": "licence_ended"], .licenceEnded),
            (409, ["error": "licence_not_newer", "until": "2030-03-17T17:46:40Z"], .licenceNotNewer(until: Date(timeIntervalSince1970: 1_900_000_000))),
            (409, ["error": "licence_not_newer"], .licenceNotNewer(until: nil)),
            (409, ["error": "version_conflict", "current": ["version": 4, "epoch": 1, "iv": "AQ==", "ct": "Ag=="]], .versionConflict(current: current)),
            (401, ["error": "replayed_request"], .unauthorized),
            (429, ["error": "rate_limited"], .rateLimited),
            (503, ["error": "try_again"], .tryAgainLater),
            (400, ["error": "invalid_ids"], .rejected(code: "invalid_ids")),
            (500, [:], .server(status: 500)),
        ]
        for (status, body, expected) in cases {
            let data = Self.json(body)
            StubURLProtocol.reset { _ in (status, data) }
            await #expect(throws: expected, "\(status) \(body)") { try await Self.transport().delete(id: "n", scopeVersion: 1) }
        }
    }

    @Test func claimedInboxItemsCarryTheirCreationSecondsAndOpenInBatches() async throws {
        StubURLProtocol.reset { _ in (200, Self.json(["items": [["id": "i1", "iv": "AQ==", "ct": "Ag==", "created": 1_800_000_000]]])) }
        let items = try await Self.transport().claimInbox(device: "dev", max: 500)
        #expect(items == [AIAccessInboxItem(id: "i1", iv: Data([1]), ct: Data([2]), created: 1_800_000_000)])
        let body = try #require(StubURLProtocol.sent.first?.body)
        #expect(try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])["max"] as? Int == 50)
    }

    @Test func aMissingScopeIsNilNotAnError() async throws {
        StubURLProtocol.reset { _ in (404, Self.json(["error": "no_scope"])) }
        #expect(try await Self.transport().scope() == nil)
    }

    @Test func aNetworkFailureIsTheNetworkError() async throws {
        let config = URLSessionConfiguration.ephemeral   // no stub, unreachable host
        let transport = AIAccessHTTPTransport(baseURL: URL(string: "https://127.0.0.1:1")!, keys: Self.keys, session: URLSession(configuration: config))
        await #expect(throws: AIAccessTransportError.network) { try await transport.turnOff() }
    }
}
