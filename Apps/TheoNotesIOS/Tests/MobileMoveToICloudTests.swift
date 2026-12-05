// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import TheoNotesCore
import CryptoKit
import Foundation
import Security
import Testing
@testable import BaerchenIOS

/// The real glue of "Move This Library to iCloud" on iPhone: `MobileSyncController.leaveForICloud` with a real Keychain item in a
/// namespace of its own, a real `HTTPSyncTransport` whose key-bundle request a URL stub answers, and a real `SyncEngine` on an
/// in-memory server. Mac twin: `MacMoveToICloudTests`.
@MainActor @Suite(.serialized) struct MobileMoveToICloudTests {
    /// Answers the private server's key-bundle request; counts every request.
    final class KeysStub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var bundle = Data()
        nonisolated(unsafe) static var requests = 0
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.requests += 1
            let found = request.url?.path == "/v1/keys"
            let response = HTTPURLResponse(url: request.url!, statusCode: found ? 200 : 404, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: found ? Self.bundle : Data(#"{"error":"not_found"}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    /// The private server's change log, enough for one device: accepts every push, returns what it has.
    actor Server: SyncTransport, SyncBlobTransport {
        var history: [SyncEntity] = []
        func push(_ mutations: [SyncMutation]) async throws -> SyncPushResult {
            var results: [Any] = []
            for mutation in mutations {
                let entity = SyncEntity(mutation: mutation, revision: mutation.parentRevision + 1, sequence: Int64(history.count + 1), receivedAt: 1)
                history.append(entity)
                results.append(["mutationId": mutation.mutationId, "status": "accepted", "entity": try Self.json(entity)])
            }
            return try JSONDecoder().decode(SyncPushResult.self, from: JSONSerialization.data(withJSONObject: ["results": results]))
        }
        func pull(after cursor: Int64) async throws -> SyncPullResult {
            let changes = history.filter { $0.sequence > cursor }
            let page: [String: Any] = ["changes": try changes.map(Self.json), "cursor": changes.last?.sequence ?? cursor, "hasMore": false]
            return try JSONDecoder().decode(SyncPullResult.self, from: JSONSerialization.data(withJSONObject: page))
        }
        static func json(_ entity: SyncEntity) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(entity)) }
        func acknowledge(_ cursor: Int64) async throws {}
        func ensureUploaded(_ hashes: [String]) async throws {}
        func download(hash: String) async throws -> URL { throw CancellationError() }
        func count() -> Int { history.count }
    }

    @MainActor final class World {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mobile-move-" + UUID().uuidString, isDirectory: true)
        let accountID = UUID().uuidString.lowercased()
        let server = Server()
        let library: MobileLibrary
        var namespace: String { "mobile.test." + SyncWire.hash(Data(library.paths.root.path.utf8)) }
        var store: KeychainSyncStore { KeychainSyncStore(namespace: namespace) }

        init() throws { library = try MobileLibrary(paths: AppPaths(root: root)) }

        func controller() -> MobileSyncController {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [KeysStub.self]
            let sync = MobileSyncController(library: library, testServer: (URLSession(configuration: configuration), server))
            sync.stopScheduling()    // only the move itself may run
            return sync
        }

        /// A signed-in device with the account keys, as after pairing; the stub serves the same envelope. Sync is on.
        func signIn() async throws {
            let identity = try await store.identity()
            let far = Int64(Date.now.addingTimeInterval(86_400).timeIntervalSince1970 * 1000)
            try await store.save(SyncCredentials(accountId: accountID, deviceId: identity.id, accessToken: SyncWire.base64(Data(repeating: 1, count: 32)),
                refreshToken: SyncWire.base64(Data(repeating: 2, count: 32)), accessExpiresAt: far, refreshExpiresAt: far + 1))
            let keys = try AccountKeys(accountID: accountID)
            let envelope = try keys.envelope(recovery: RecoveryKey())
            try await store.saveAccount(keys, envelope: envelope)
            struct Bundle: Encodable { let envelope: AccountKeyEnvelope; let revision: Int64 }
            KeysStub.bundle = try JSONEncoder().encode(Bundle(envelope: envelope, revision: 1))
            KeysStub.requests = 0
            try SyncQueue(database: library.database).configure(accountID: accountID)
            try SyncQueue(database: library.database).enable(accountID: accountID)
        }

        func cleanup() {
            SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: AppIdentity.syncKeychainService,
                           kSecAttrAccount: namespace, kSecAttrSynchronizable: false] as CFDictionary)
            for key in [".connected", ".paused"] { UserDefaults.standard.removeObject(forKey: namespace + key) }
            try? library.close()
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test func theRealGlueSyncsOnceBacksUpLetsGoAndSignsOut() async throws {
        let world = try World(); defer { world.cleanup() }
        try await world.signIn()
        let note = try world.library.store.create(text: "# Written before the move\nkept")
        let backup = LibraryBackup(database: world.library.database, paths: world.library.paths)
        let backups = try backup.localBackups().count
        let sync = world.controller()

        try await sync.leaveForICloud()

        #expect(await world.server.count() > 0, "the final sync sent the note through the app's own synchronize")
        #expect(KeysStub.requests > 0, "the real transport asked for the keys")
        #expect(try PrivateServerMove.hasLeft(world.library.database))
        #expect(try CloudSyncStore(database: world.library.database).backend() == SyncBackend.none)
        #expect(try backup.localBackups().count == backups + 1)
        #expect(try await world.store.load() == nil, "signed out: no sign-in")
        #expect(try await world.store.account() == nil, "and no account keys")
        #expect(sync.status == MobileSyncController.movedStatus && !sync.busy && !sync.ready)
        #expect(try world.library.store.note(id: note.id)?.text == "# Written before the move\nkept")
        await sync.shutdown()
    }

    @Test func theRealGlueRefusesThenMovesWithoutAFileNoDeviceEverHad() async throws {
        let world = try World(); defer { world.cleanup() }
        try await world.signIn()
        let note = try world.library.store.create(text: "# Imported cover\n" + AttachmentMarkdown.link(for: "cover-001.jpg"))
        let sync = world.controller()

        await #expect(throws: PrivateServerMoveRefusal.unavailableAttachments(notes: ["Imported cover"], moreNotes: 0, canMoveWithout: true)) {
            try await sync.leaveForICloud()
        }
        #expect(try CloudSyncStore(database: world.library.database).backend() == SyncBackend.cloudflare)
        #expect(try await world.store.load() != nil, "still signed in")

        try await sync.leaveForICloud(withoutMissingFiles: true)

        #expect(try CloudSyncStore(database: world.library.database).backend() == SyncBackend.none)
        #expect(try await world.store.load() == nil, "signed out")
        #expect(try world.library.store.note(id: note.id)?.text.contains("cover-001.jpg") == true, "the note keeps its reference")
        #expect(try PrivateServerMove.filesNeverSent(database: world.library.database, paths: world.library.paths) == 1)
        await sync.shutdown()
    }
}
