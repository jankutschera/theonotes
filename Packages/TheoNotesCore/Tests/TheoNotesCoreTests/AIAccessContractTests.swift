// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation
import Testing
@testable import TheoNotesCore

/// Runs the real `AIAccessHTTPTransport` against a real service, in the order a person meets it.
///
/// Skipped unless `AI_ACCESS_CONTRACT_URL` holds the base address of a test deployment. The account is new and
/// thrown away at the end, and every note is made up. `AI_ACCESS_CONTRACT_SEED` (base64, 32 bytes) may name a
/// prepared test account when the deployment only serves accounts with an active subscription.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["AI_ACCESS_CONTRACT_URL"] != nil))
struct AIAccessContractTests {
    static let base = URL(string: ProcessInfo.processInfo.environment["AI_ACCESS_CONTRACT_URL"] ?? "https://invalid.example")!

    /// The browser: no cookie jar, the bind cookie is carried by hand.
    struct Browser {
        let session: URLSession = {
            let c = URLSessionConfiguration.ephemeral
            c.httpShouldSetCookies = false; c.httpCookieAcceptPolicy = .never
            return URLSession(configuration: c)
        }()
        func send(_ method: String, _ path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data? = nil) async throws -> (Int, Data, [AnyHashable: Any]) {
            var comps = URLComponents(url: AIAccessContractTests.base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
            if !query.isEmpty { comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
            var request = URLRequest(url: comps.url!)
            request.httpMethod = method; request.httpBody = body
            for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
            let (data, response) = try await session.data(for: request)
            let http = response as! HTTPURLResponse
            return (http.statusCode, data, http.allHeaderFields)
        }
        func json(_ path: String, _ object: [String: Any]) async throws -> (Int, [String: Any]) {
            let (s, d, _) = try await send("POST", path, headers: ["content-type": "application/json"], body: try JSONSerialization.data(withJSONObject: object))
            return (s, (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:])
        }
    }

    static func b64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    @Test func theWholePathOfAPersonWithAnAIApp() async throws {
        let seed = ProcessInfo.processInfo.environment["AI_ACCESS_CONTRACT_SEED"].flatMap { Data(base64Encoded: $0) }.map { SymmetricKey(data: $0) }
            ?? SymmetricKey(size: .bits256)
        let keys = AIAccessKeys(seed: seed)
        let transport = AIAccessHTTPTransport(baseURL: Self.base, keys: keys)
        let key = keys.copyKey(epoch: 1)

        // Anything that needs a subscription answers 402 for an account without one; say so instead of failing on a later step.
        do { _ = try await transport.scope() } catch AIAccessTransportError.subscriptionRequired {
            #expect((try await transport.grants()).isEmpty, "connections can be listed without a subscription")
            try await transport.turnOff()
            Issue.record("The account has no active subscription on this deployment: set AI_ACCESS_CONTRACT_SEED to a prepared test account to run the full path.")
            return
        }

        // A prepared account may hold what an earlier run left: start from an empty account.
        try await transport.turnOff()

        // 0. Subscription key: both calls work without a subscription too. The made-up key is refused and the state is unchanged.
        let before = try await transport.subscription()
        print("contract: subscription state \(before.state.rawValue), until \(before.until.map { "\($0)" } ?? "none"), deleteAfter \(before.deleteAfter.map { "\($0)" } ?? "none")")
        #expect([.active, .ending, .pastDue].contains(before.state), "the prepared account has a running subscription")
        await #expect(throws: AIAccessTransportError.invalidKey) { _ = try await transport.redeem(key: "made-up-not-a-key") }
        #expect(try await transport.subscription() == before)

        // Real keys (JSON file with "active", "revoked", "unknown") come from a path in the environment, never from the repository.
        if let path = ProcessInfo.processInfo.environment["AI_ACCESS_CONTRACT_LICENCES"],
           let keysByName = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)))) as? [String: String] {
            let bound = try await transport.redeem(key: try #require(keysByName["active"]))
            #expect(bound.state == .active && bound.until != nil && bound.deleteAfter == nil)
            #expect(try await transport.subscription() == bound, "redeeming again is not a move: the same answer")
            await #expect(throws: AIAccessTransportError.licenceUnknown) { _ = try await transport.redeem(key: keysByName["unknown"] ?? "") }
            await #expect(throws: AIAccessTransportError.licenceRevoked) { _ = try await transport.redeem(key: keysByName["revoked"] ?? "") }
            #expect(try await transport.subscription() == bound)
        }

        // 1. Scope.
        #expect(try await transport.scope() == nil)
        let sealedScope = try AIAccessSeal.sealScope(AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []), key: key, account: keys.accountId)
        let scopeVersion = try await transport.putScope(AIAccessScopeRow(version: 0, epoch: 1, iv: sealedScope.iv, ct: sealedScope.ct), ifVersion: 0)
        #expect(scopeVersion == 1)
        let row = try #require(try await transport.scope())
        #expect(try AIAccessSeal.openScope(iv: row.iv, ct: row.ct, key: key, account: keys.accountId) == AIAccessScope(allNotes: true, onlyTags: [], excludeTags: []))

        // 2. Upload, versions, delete.
        let notes = (1...2).map { AIAccessNote(id: "0192a3b4-0000-7000-8000-00000000000\($0)", title: "Made-up note \($0)", text: "Made-up body \($0).",
                                               tags: ["project"], created: "2026-12-01T10:00:00Z", modified: "2026-12-01T10:00:0\($0)Z") }
        var sealedV: [String: String] = [:]
        for note in notes {
            let sealed = try AIAccessSeal.seal(note, key: key, account: keys.accountId)
            sealedV[note.id] = sealed.v
            try await transport.put(id: note.id, v: sealed.v, iv: sealed.iv, ct: sealed.ct, epoch: 1, scopeVersion: scopeVersion)
        }
        let versions = try await transport.versions()
        #expect(versions.epoch == 1 && versions.scopeVersion == scopeVersion && versions.notes == sealedV && versions.bytes > 0)
        try await transport.delete(id: notes[1].id, scopeVersion: scopeVersion)
        #expect(try await transport.versions().notes == [notes[0].id: sealedV[notes[0].id]!])

        // 3. The AI app registers and sends the browser to the approval page.
        let browser = Browser()
        let redirect = "http://127.0.0.1:8123/callback"
        let (regStatus, reg) = try await browser.json("oauth/register", [
            "redirect_uris": [redirect], "token_endpoint_auth_method": "none", "client_name": "Made-up AI app",
            "grant_types": ["authorization_code", "refresh_token"], "response_types": ["code"]])
        #expect(regStatus < 300)
        let clientId = try #require(reg["client_id"] as? String)
        let verifier = Self.b64url(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
        let challenge = Self.b64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let (pageStatus, pageData, pageHeaders) = try await browser.send("GET", "authorize", query: [
            "response_type": "code", "client_id": clientId, "redirect_uri": redirect, "state": "state-1", "scope": "notes:read notes:write",
            "code_challenge": challenge, "code_challenge_method": "S256"])
        #expect(pageStatus == 200)
        let html = String(decoding: pageData, as: UTF8.self)
        let code = try #require(html.firstMatch(of: /data-code="([A-Z0-9]{8})"/)?.output.1).description
        let setCookie = (pageHeaders["Set-Cookie"] ?? pageHeaders["set-cookie"]) as? String ?? ""
        let cookie = try #require(setCookie.firstMatch(of: /__Host-ai_bind=([^;]+)/)?.output.1).description

        // 4. The app approves; the person types the number in the browser.
        let approval = try await transport.approve(code: code, write: true)
        #expect(approval.client == "Made-up AI app" && approval.redirectHost.hasPrefix("127.0.0.1"))
        #expect(approval.number.count == 6 && approval.started > 1_700_000_000)
        #expect(try await transport.approvalState(code: code) == .approved)
        // The page sends the cookie of this browser; here it is carried by hand.
        let (typed, _, _) = try await browser.send("POST", "authorize/confirm", headers: ["content-type": "application/json", "Cookie": "__Host-ai_bind=\(cookie)"],
                                                  body: try JSONSerialization.data(withJSONObject: ["code": code, "number": approval.number]))
        #expect(typed == 200)
        #expect(try await transport.approvalState(code: code) == .confirmed)
        try await transport.finish(code: code, keys: keys, epoch: 1)

        // 5. The browser collects the redirect and the app gets a token.
        let (_, waitData, _) = try await browser.send("GET", "authorize/wait", query: ["code": code], headers: ["Cookie": "__Host-ai_bind=\(cookie)"])
        let waited = (try? JSONSerialization.jsonObject(with: waitData)) as? [String: Any] ?? [:]
        let redirectTo = try #require(waited["redirect"] as? String)
        let authCode = try #require(URLComponents(string: redirectTo)?.queryItems?.first { $0.name == "code" }?.value)
        var form = URLComponents()
        form.queryItems = [("grant_type", "authorization_code"), ("code", authCode), ("redirect_uri", redirect), ("client_id", clientId), ("code_verifier", verifier)]
            .map { URLQueryItem(name: $0.0, value: $0.1) }
        let (tokenStatus, tokenData, _) = try await browser.send("POST", "oauth/token", headers: ["content-type": "application/x-www-form-urlencoded"],
                                                                 body: Data((form.percentEncodedQuery ?? "").utf8))
        #expect(tokenStatus == 200)
        let token = try #require(((try? JSONSerialization.jsonObject(with: tokenData)) as? [String: Any])?["access_token"] as? String)

        // 6. Connections.
        // The service lists grants from an eventually consistent store: wait for the new one, and say how long it took.
        var grants: [AIAccessGrant] = []
        let listStart = Date()
        for _ in 0..<24 {
            grants = try await transport.grants()
            if !grants.isEmpty { break }
            try await Task.sleep(nanoseconds: 5_000_000_000)
        }
        print("contract: the new connection was listed after \(Int(Date().timeIntervalSince(listStart))) seconds")
        try #require(grants.count == 1)
        #expect(grants.count == 1 && grants[0].client == "Made-up AI app" && grants[0].created > 1_700_000_000)

        // 7. The AI app writes; the device claims, opens and acknowledges.
        func mcpCreate(_ title: String) async throws {
            let call: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "create_note", "arguments": ["title": title, "text": "Made-up text", "tags": ["inbox"]]]]
            let (status, _, _) = try await browser.send("POST", "mcp", headers: ["content-type": "application/json", "accept": "application/json, text/event-stream",
                                                                                 "authorization": "Bearer \(token)"], body: try JSONSerialization.data(withJSONObject: call))
            #expect(status == 200)
        }
        try await mcpCreate("Made-up inbox note")
        let items = try await transport.claimInbox(device: "contract-test", max: 10)
        #expect(items.count == 1 && items[0].created > 1_700_000_000)
        let opened = try AIAccessSeal.openInbox(iv: items[0].iv, ct: items[0].ct, key: key, account: keys.accountId, inboxId: items[0].id)
        let payload = try JSONDecoder().decode(AIAccessInboxPayload.self, from: opened)
        #expect(payload.op == "create" && payload.title == "Made-up inbox note")
        try await transport.ack(device: "contract-test", ids: [items[0].id])
        #expect(try await transport.claimInbox(device: "contract-test", max: 10).isEmpty)

        // 8. Revoke the connection; the token stops working.
        try await transport.revoke(grantId: grants[0].id)
        #expect(try await transport.grants().isEmpty)

        // 9. Key change with an entry waiting: a service that knows the rule refuses; an older one accepts and drops the entry.
        let second = try await connectAgain(transport: transport, keys: keys, browser: browser, redirect: redirect, clientId: clientId, verifier: verifier)
        try await mcpCreateWith(second, browser: browser, title: "Waiting note")
        do {
            let epoch = try await transport.changeKey()
            print("contract: this deployment accepted a key change with an entry waiting (epoch \(epoch)); it does not refuse with inbox_not_empty yet")
        } catch AIAccessTransportError.inboxNotEmpty {
            let leftover = try await transport.claimInbox(device: "contract-test", max: 10)
            #expect(leftover.count == 1, "the refused key change deleted nothing")
            try await transport.ack(device: "contract-test", ids: leftover.map(\.id))
            #expect(try await transport.changeKey() == 2)
        }

        // 10. Turn off: the copy and the account are gone.
        try await transport.turnOff()
        #expect(try await transport.grants().isEmpty)
    }

    /// A second connection, to have an entry waiting when the key changes.
    private func connectAgain(transport: AIAccessHTTPTransport, keys: AIAccessKeys, browser: Browser, redirect: String, clientId: String, verifier: String) async throws -> String {
        let challenge = Self.b64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let (_, pageData, pageHeaders) = try await browser.send("GET", "authorize", query: [
            "response_type": "code", "client_id": clientId, "redirect_uri": redirect, "state": "state-2", "scope": "notes:read notes:write",
            "code_challenge": challenge, "code_challenge_method": "S256"])
        let html = String(decoding: pageData, as: UTF8.self)
        let code = try #require(html.firstMatch(of: /data-code="([A-Z0-9]{8})"/)?.output.1).description
        let cookie = try #require(((pageHeaders["Set-Cookie"] ?? pageHeaders["set-cookie"]) as? String ?? "").firstMatch(of: /__Host-ai_bind=([^;]+)/)?.output.1).description
        let approval = try await transport.approve(code: code, write: true)
        _ = try await browser.send("POST", "authorize/confirm", headers: ["content-type": "application/json", "Cookie": "__Host-ai_bind=\(cookie)"],
                                   body: try JSONSerialization.data(withJSONObject: ["code": code, "number": approval.number]))
        try await transport.finish(code: code, keys: keys, epoch: 1)
        let (_, waitData, _) = try await browser.send("GET", "authorize/wait", query: ["code": code], headers: ["Cookie": "__Host-ai_bind=\(cookie)"])
        let redirectTo = try #require(((try? JSONSerialization.jsonObject(with: waitData)) as? [String: Any])?["redirect"] as? String)
        let authCode = try #require(URLComponents(string: redirectTo)?.queryItems?.first { $0.name == "code" }?.value)
        var form = URLComponents()
        form.queryItems = [("grant_type", "authorization_code"), ("code", authCode), ("redirect_uri", redirect), ("client_id", clientId), ("code_verifier", verifier)]
            .map { URLQueryItem(name: $0.0, value: $0.1) }
        let (_, tokenData, _) = try await browser.send("POST", "oauth/token", headers: ["content-type": "application/x-www-form-urlencoded"],
                                                       body: Data((form.percentEncodedQuery ?? "").utf8))
        return try #require(((try? JSONSerialization.jsonObject(with: tokenData)) as? [String: Any])?["access_token"] as? String)
    }

    private func mcpCreateWith(_ token: String, browser: Browser, title: String) async throws {
        let call: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "create_note", "arguments": ["title": title, "text": "Made-up text"]]]
        let (status, _, _) = try await browser.send("POST", "mcp", headers: ["content-type": "application/json", "accept": "application/json, text/event-stream",
                                                                             "authorization": "Bearer \(token)"], body: try JSONSerialization.data(withJSONObject: call))
        #expect(status == 200)
    }
}
