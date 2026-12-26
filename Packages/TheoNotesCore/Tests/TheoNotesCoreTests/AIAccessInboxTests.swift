// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CryptoKit
import Foundation
import GRDB
import Testing
@testable import TheoNotesCore

/// The inbox of the fake service: items are leased to one device for 120 s on a clock the test moves.
actor FakeInboxServer {
    struct Item { var item: AIAccessInboxItem; var leaseDevice: String?; var leaseUntil = 0 }
    private(set) var items: [Item] = []
    private var clock = 1_800_000_000
    var failClaims = false
    var epochCalls = 0

    func add(_ item: AIAccessInboxItem) { items.append(Item(item: item)) }
    func advance(_ seconds: Int) { clock += seconds }
    func setFailClaims(_ fail: Bool) { failClaims = fail }
    var count: Int { items.count }

    func claim(device: String, max: Int) throws -> [AIAccessInboxItem] {
        if failClaims { throw AIAccessTransportError.network }
        var out: [AIAccessInboxItem] = []
        for i in items.indices where out.count < max && (items[i].leaseDevice == nil || items[i].leaseUntil < clock) {
            items[i].leaseDevice = device; items[i].leaseUntil = clock + 120
            out.append(items[i].item)
        }
        return out.sorted { ($0.created, $0.id) < ($1.created, $1.id) }
    }

    func acknowledge(device: String, ids: [String]) {
        items.removeAll { ids.contains($0.item.id) && $0.leaseDevice == device && $0.leaseUntil >= clock }
    }

    func countEpoch() -> Int { epochCalls += 1; return epochCalls + 1 }
    var serviceEpoch = 1
    func setServiceEpoch(_ e: Int) { serviceEpoch = e }
}

struct FakeInboxTransport: AIAccessInboxTransport, AIAccessKeyChanging {
    let server: FakeInboxServer
    var beforeAck: (@Sendable () async throws -> Void)? = nil
    func claimInbox(device: String, max: Int) async throws -> [AIAccessInboxItem] { try await server.claim(device: device, max: max) }
    func ack(device: String, ids: [String]) async throws { try await beforeAck?(); await server.acknowledge(device: device, ids: ids) }
    func changeKey() async throws -> Int { await server.countEpoch() }
    func currentEpoch() async throws -> Int? { await server.serviceEpoch }
}

/// A clock that only moves when a test "sleeps".
final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 0
    private var slept: [TimeInterval] = []
    var now: Date { lock.withLock { Date(timeIntervalSince1970: 1_800_000_000 + seconds) } }
    var elapsed: TimeInterval { lock.withLock { seconds } }
    var sleeps: [TimeInterval] { lock.withLock { slept } }
    func sleep(_ s: TimeInterval) { lock.withLock { seconds += s; slept.append(s) } }
}

/// A service that refuses the key change a number of times with `inbox_not_empty`.
final class RefusingKeyService: AIAccessKeyChanging, @unchecked Sendable {
    private let lock = NSLock()
    private var left: Int
    private let whileRefused: @Sendable (Int) async throws -> Void
    private var calls = 0
    init(refuse: Int, whileRefused: @escaping @Sendable (Int) async throws -> Void) { left = refuse; self.whileRefused = whileRefused }
    func changeKey() async throws -> Int {
        let (refused, n): (Bool, Int) = lock.withLock { calls += 1; let r = left > 0; if r { left -= 1 }; return (r, calls) }
        if refused { try await whileRefused(n); throw AIAccessTransportError.inboxNotEmpty }
        return 2
    }
}

/// One device: a made-up library plus its inbox worker.
struct InboxPeer {
    let device: AIAccessDevice
    let name: String
    var store: NoteStore { device.store }
    var db: AppDatabase { device.db }

    init(_ name: String, seed: SymmetricKey = AIAccessKeysTests.seed) throws {
        self.name = name
        device = try AIAccessDevice(server: FakeAIAccessServer(), seed: seed)
    }

    func inbox(_ server: FakeInboxServer, store guarded: NoteStore) -> AIAccessInbox {
        AIAccessInbox(db: db, store: guarded, keys: device.keys, epoch: 1, device: name, transport: FakeInboxTransport(server: server))
    }

    func inbox(_ server: FakeInboxServer, clock: FakeClock) -> AIAccessInbox {
        AIAccessInbox(db: db, store: store, keys: device.keys, epoch: 1, device: name, transport: FakeInboxTransport(server: server),
                      now: { clock.now }, pause: { clock.sleep($0) })
    }

    func inbox(_ server: FakeInboxServer, beforeAck: (@Sendable () async throws -> Void)? = nil) -> AIAccessInbox {
        AIAccessInbox(db: db, store: store, keys: device.keys, epoch: 1, device: name,
                      transport: FakeInboxTransport(server: server, beforeAck: beforeAck))
    }

    func texts() throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try db.pool.read { try Note.fetchAll($0, sql: "SELECT * FROM note") }.map { ($0.id, $0.text) })
    }

    func payload(_ id: String) throws -> SyncNotePayload? {
        guard let note = try store.note(id: id) else { return nil }
        return SyncNotePayload(note: note, directTags: NoteParser.metadata(for: note.text).tags.sorted(), pinnedTags: [], attachmentIds: [])
    }

    func put(_ p: SyncNotePayload) throws {
        if let note = try store.note(id: p.id) {
            if note.text != p.text { _ = try store.updateText(id: p.id, text: p.text, expectedRevision: note.revision, now: Date(timeIntervalSince1970: TimeInterval(p.modifiedAt) / 1000)) }
        } else {
            _ = try store.write { try NoteStore.insert(id: p.id, text: p.text, now: Date(timeIntervalSince1970: TimeInterval(p.createdAt) / 1000), in: $0) }
        }
    }
}

/// A stand-in for the sync between two devices: it merges through `SyncNoteMerge.reconcile` against the
/// last state both had, and a conflict fails the test.
final class SyncBetween {
    var base: [String: SyncNotePayload] = [:]
    func step(_ a: InboxPeer, _ b: InboxPeer) throws {
        let ids = Set(try a.texts().keys).union(try b.texts().keys)
        for id in ids.sorted() {
            let result = try SyncNoteMerge.reconcile(base: base[id], local: try a.payload(id), remote: try b.payload(id),
                                                     entityID: id, rejectedMutationID: "m1", remoteRevision: 1)
            guard case .merged(let merged) = result else { Issue.record("sync conflict on \(id)"); continue }
            if let merged { try a.put(merged); try b.put(merged); base[id] = merged }
        }
    }
}

@Suite struct AIAccessInboxTests {
    static let t0 = 1_800_000_000

    func enqueue(_ server: FakeInboxServer, id: String, created: Int = t0, _ payload: AIAccessInboxPayload) async throws {
        let keys = AIAccessKeys(seed: AIAccessKeysTests.seed)
        let sealed = try AIAccessSeal.sealInbox(JSONEncoder().encode(payload), key: keys.copyKey(epoch: 1), account: keys.accountId, inboxId: id)
        await server.add(AIAccessInboxItem(id: id, iv: sealed.iv, ct: sealed.ct, created: created))
    }

    func create(_ title: String = "From Claude", text: String = "Body", tags: [String] = ["inbox"]) -> AIAccessInboxPayload {
        AIAccessInboxPayload(op: "create", client: "Claude", title: title, text: text, tags: tags)
    }

    func append(to id: String, base: String, block: String) -> AIAccessInboxPayload {
        AIAccessInboxPayload(op: "append", client: "Claude", noteId: id, baseText: base, newText: base + "\n\n" + block)
    }

    @Test func threeWayMergeKeepsAnInsertionBothSidesMadeOnce() {
        let base = "# T\nline1\nline2\nline3\nline4"
        let x = "\n\nAdded block"
        #expect(ThreeWayMerge.merge(base: base, local: base + x, remote: base + x) == .clean(base + x))
        let editedElsewhere = base.replacingOccurrences(of: "line1", with: "line1 edited") + x
        #expect(ThreeWayMerge.merge(base: base, local: editedElsewhere, remote: base + x) == .clean(editedElsewhere))
    }

    @Test func createItemMakesOneNoteWithTheDerivedIdAndTheGivenTags() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac")
        try await enqueue(server, id: "item-1", create(tags: ["inbox", "ai/claude"]))
        #expect(try await mac.inbox(server).apply() == 1)
        let id = AIAccessKeys.inboxNoteID(inboxId: "item-1")
        let note = try #require(try mac.store.note(id: id))
        #expect(note.title == "From Claude")
        #expect(note.text.contains("Body"))
        let tags = try await mac.db.pool.read { try String.fetchAll($0, sql: "SELECT t.pathKey FROM note_tag nt JOIN tag t ON t.id = nt.tagId WHERE nt.noteId = ? AND nt.isDirect = 1 ORDER BY 1", arguments: [id]) }
        #expect(tags == ["ai/claude", "inbox"])
        #expect(await server.count == 0)
    }

    @Test func appendItemAppendsToTheCurrentText() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac")
        let n = try mac.device.note("# Plan\nstep one")
        try await enqueue(server, id: "item-2", append(to: n.id, base: n.text, block: "step two"))
        #expect(try await mac.inbox(server).apply() == 1)
        #expect(try mac.store.note(id: n.id)?.text == "# Plan\nstep one\n\nstep two")
    }

    @Test func twoDevicesOnlineEachItemIsAppliedByExactlyOne() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac"), phone = try InboxPeer("phone")
        for i in 1...6 { try await enqueue(server, id: "item-\(i)", created: Self.t0 + i, create("Note \(i)")) }
        let a = try await mac.inbox(server).apply(), b = try await phone.inbox(server).apply()
        #expect(a + b == 6)
        #expect(a == 6 || b == 6, "the lease gives the whole batch to the device that claimed first")
        let all = try mac.texts().count + phone.texts().count
        #expect(all == 6)
    }

    @Test(arguments: [false, true])
    func aDeviceThatDiesBeforeTheAckLeavesOneNoteAndOneBlock(syncInBetween: Bool) async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac"), phone = try InboxPeer("phone"), sync = SyncBetween()
        let n = try mac.device.note("# Plan\nstep one")
        try sync.step(mac, phone)
        try await enqueue(server, id: "item-c", create("Created"))
        try await enqueue(server, id: "item-a", created: Self.t0 + 1, append(to: n.id, base: n.text, block: "step two"))
        struct Died: Error {}
        await #expect(throws: Died.self) { try await mac.inbox(server, beforeAck: { throw Died() }).apply() }
        #expect(await server.count == 2, "not acknowledged, still waiting")
        await server.advance(121)
        if syncInBetween { try sync.step(mac, phone) }
        #expect(try await phone.inbox(server).apply() == 2)
        try sync.step(mac, phone)
        #expect(await server.count == 0)
        let derived = AIAccessKeys.inboxNoteID(inboxId: "item-c")
        for peer in [mac, phone] {
            let texts = try peer.texts()
            #expect(texts.count == 2)
            #expect(texts[derived] != nil)
            #expect(texts[n.id] == "# Plan\nstep one\n\nstep two")
        }
    }

    @Test func anAppendAppliedOnBothDevicesThenSyncedAppearsOnce() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac"), phone = try InboxPeer("phone"), sync = SyncBetween()
        let n = try mac.device.note("# Plan\nstep one")
        try sync.step(mac, phone)
        try await enqueue(server, id: "item-a", append(to: n.id, base: n.text, block: "step two"))
        _ = try? await mac.inbox(server, beforeAck: { struct Died: Error {}; throw Died() }).apply()
        await server.advance(121)
        _ = try await phone.inbox(server).apply()
        try sync.step(mac, phone)
        #expect(try mac.store.note(id: n.id)?.text == "# Plan\nstep one\n\nstep two")
        #expect(try phone.store.note(id: n.id)?.text == "# Plan\nstep one\n\nstep two")
    }

    @Test func anAppendToANoteEditedMeanwhileOnTheOtherDeviceKeepsTheEditAndTheBlockOnce() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac"), phone = try InboxPeer("phone"), sync = SyncBetween()
        let n = try mac.device.note("# Plan\nline1\nline2\nline3\nline4")
        try sync.step(mac, phone)
        let phoneNote = try #require(try phone.store.note(id: n.id))
        _ = try phone.store.updateText(id: n.id, text: phoneNote.text.replacingOccurrences(of: "line1", with: "line1 edited"), expectedRevision: phoneNote.revision, now: Date(timeIntervalSince1970: 1_800_000_500))
        try await enqueue(server, id: "item-a", append(to: n.id, base: n.text, block: "added by Claude"))
        _ = try await mac.inbox(server).apply()
        try sync.step(mac, phone)
        for peer in [mac, phone] {
            let text = try #require(try peer.store.note(id: n.id)?.text)
            #expect(text.contains("line1 edited"))
            #expect(text.components(separatedBy: "added by Claude").count == 2, "the block appears once")
        }
        // The same append applied on the phone itself, which holds the edit but not the block.
        let server2 = FakeInboxServer(), phone2 = try InboxPeer("phone2")
        let edited = try phone2.device.note("# Plan\nline1 edited\nline2\nline3\nline4")
        try await enqueue(server2, id: "item-b", append(to: edited.id, base: "# Plan\nline1\nline2\nline3\nline4", block: "added by Claude"))
        _ = try await phone2.inbox(server2).apply()
        let merged = try #require(try phone2.store.note(id: edited.id)?.text)
        #expect(merged.contains("line1 edited") && merged.components(separatedBy: "added by Claude").count == 2)
    }

    @Test func theSameDeviceRestartedAppliesNothingTwice() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac")
        let n = try mac.device.note("# Plan\nstep one")
        try await enqueue(server, id: "item-a", append(to: n.id, base: n.text, block: "step two"))
        struct Died: Error {}
        _ = try? await mac.inbox(server, beforeAck: { throw Died() }).apply()
        let after = try #require(try mac.store.note(id: n.id))
        _ = try mac.store.updateText(id: n.id, text: "# Plan\nstep one\nmy own text", expectedRevision: after.revision, now: .now)
        await server.advance(121)
        let restarted = mac.inbox(server)                      // a new object on the same library
        #expect(try await restarted.apply() == 0)
        #expect(try mac.store.note(id: n.id)?.text == "# Plan\nstep one\nmy own text", "not appended a second time")
        #expect(await server.count == 0, "but acknowledged")
    }

    @Test func theAckIsSentOnlyAfterTheLocalWriteCommitted() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac")
        try await enqueue(server, id: "item-1", create())
        let id = AIAccessKeys.inboxNoteID(inboxId: "item-1")
        let db = mac.db
        let seen = SeenBox()
        _ = try await mac.inbox(server, beforeAck: {
            let exists = try await db.pool.read { try Bool.fetchOne($0, sql: "SELECT EXISTS (SELECT 1 FROM note WHERE id = ?)", arguments: [id]) } ?? false
            await seen.set(exists)
        }).apply()
        #expect(await seen.value == true)
    }

    @Test func anAppendToADeletedNoteCreatesANoteTitledAddedByTheClient() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac")
        try await enqueue(server, id: "item-a", append(to: "0194a000-0000-8000-8000-00000000dead", base: "old", block: "step two"))
        #expect(try await mac.inbox(server).apply() == 1)
        let note = try #require(try mac.store.note(id: AIAccessKeys.inboxNoteID(inboxId: "item-a")))
        #expect(note.title == "Added by Claude" && note.text.contains("step two"))
    }

    @Test func aStopBetweenTheNoteAndItsMarkerCannotBringARemovedBlockBack() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac")
        let n = try mac.device.note("# Plan\nold")
        try await enqueue(server, id: "item-atomic", append(to: n.id, base: "# Plan\nold", block: "added by the AI"))
        // The device stops right before the commit: note change and marker are one transaction, so neither stays.
        struct Stop: Error {}
        let stopping = mac.store.guarded(by: { _, stage in if stage == .beforeCommit { throw Stop() } })
        await #expect(throws: Stop.self) { _ = try await mac.inbox(server, store: stopping).apply() }
        #expect(try mac.texts()[n.id] == "# Plan\nold", "the note change was rolled back with the marker")
        #expect(try await mac.db.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM ai_inbox_applied") } == 0)
        await server.advance(121)   // the lease of the stopped device ran out
        // Restart: the item is applied once; the person removes the block; a second delivery must not add it again.
        #expect(try await mac.inbox(server).apply() == 1)
        let applied = try #require(try mac.store.note(id: n.id))
        #expect(applied.text.contains("added by the AI"))
        _ = try mac.store.updateText(id: n.id, text: "# Plan\nold", expectedRevision: applied.revision, now: Date(timeIntervalSince1970: 1_800_000_500))
        await server.add(AIAccessInboxItem(id: "item-atomic", iv: Data(), ct: Data(), created: Self.t0))   // the lease ran out and it came again
        #expect(try await mac.inbox(server).drain() == AIAccessInboxResult(applied: 0, skipped: 0))
        #expect(try mac.texts()[n.id] == "# Plan\nold")
    }

    @Test func anAppendToAReadOnlyNoteLeavesItUntouchedAndKeepsTheTextAsANewNote() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac")
        let n = try mac.device.note("# Fixed\nold")
        try await mac.db.pool.write { try $0.execute(sql: "UPDATE note SET isReadOnly = 1 WHERE id = ?", arguments: [n.id]) }
        try await enqueue(server, id: "item-r", append(to: n.id, base: "# Fixed\nold", block: "step two"))
        #expect(try await mac.inbox(server).apply() == 1)
        #expect(try #require(try mac.store.note(id: n.id)).text == "# Fixed\nold")
        #expect(try #require(try mac.store.note(id: AIAccessKeys.inboxNoteID(inboxId: "item-r"))).text.contains("step two"))
    }

    @Test func anItemThatCannotBeOpenedIsAcknowledgedAndNeverChangesANote() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac")
        let n = try mac.device.note("# Keep\nme")
        await server.add(AIAccessInboxItem(id: "bad", iv: Data(repeating: 1, count: 12), ct: Data(repeating: 2, count: 40), created: Self.t0))
        let result = try await mac.inbox(server).drain()
        #expect(result == AIAccessInboxResult(applied: 0, skipped: 1))
        #expect(await server.count == 0)
        #expect(try mac.texts() == [n.id: "# Keep\nme"])
    }

    @Test func anItemThatCannotBeOpenedIsNotAcknowledgedWhenTheServiceMovedToAnotherEpoch() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac")
        await server.setServiceEpoch(2)
        await server.add(AIAccessInboxItem(id: "other-epoch", iv: Data(repeating: 1, count: 12), ct: Data(repeating: 2, count: 40), created: Self.t0))
        await #expect(throws: AIAccessTransportError.epochMismatch) { try await mac.inbox(server).drain() }
        #expect(await server.count == 1)
    }

    @Test func aKeyChangeRefusedForWaitingItemsAppliesThemAgainAndRetries() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac")
        let clock = FakeClock()
        try await enqueue(server, id: "item-1", create("First"))
        let service = RefusingKeyService(refuse: 2) { try await self.enqueue(server, id: "late-\($0)", self.create("Late \($0)")) }
        let epoch = try await mac.inbox(server, clock: clock).changeKey(using: service)
        #expect(epoch == 2)
        #expect(clock.sleeps == [10, 10])
        #expect(try mac.texts().count == 3, "the entry that arrived while refused was applied before the next try")
        #expect(await server.count == 0)
    }

    @Test func aKeyChangeThatStaysRefusedStopsAfterAboutOneHundredFiftySeconds() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac")
        let clock = FakeClock()
        let service = RefusingKeyService(refuse: 1000) { _ in }
        await #expect(throws: AIAccessInboxError.tryAgainInAFewMinutes) { _ = try await mac.inbox(server, clock: clock).changeKey(using: service) }
        #expect(clock.elapsed >= 150 && clock.elapsed <= 160)
        #expect(AIAccessInboxError.tryAgainInAFewMinutes.errorDescription?.contains("Try again in a few minutes") == true)
    }

    @Test func aKeyChangeAppliesWaitingItemsFirstAndStopsIfThatFails() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac")
        try await enqueue(server, id: "item-1", create())
        await server.setFailClaims(true)
        let inbox = mac.inbox(server)
        await #expect(throws: AIAccessTransportError.network) { _ = try await inbox.changeKey(using: FakeInboxTransport(server: server)) }
        #expect(await server.epochCalls == 0, "no new epoch was asked for")
        #expect(await server.count == 1, "nothing lost")
        await server.setFailClaims(false)
        let epoch = try await inbox.changeKey(using: FakeInboxTransport(server: server))
        let written = try mac.texts().count, waiting = await server.count
        #expect(epoch == 2 && written == 1 && waiting == 0)
    }

    @Test func aCreatedNoteHasTheSameTimestampsOnEveryDevice() async throws {
        let server = FakeInboxServer(), mac = try InboxPeer("mac"), phone = try InboxPeer("phone")
        try await enqueue(server, id: "item-1", created: Self.t0, create())
        _ = try? await mac.inbox(server, beforeAck: { struct Died: Error {}; throw Died() }).apply()
        await server.advance(121)
        _ = try await phone.inbox(server).apply()
        let id = AIAccessKeys.inboxNoteID(inboxId: "item-1")
        let a = try #require(try mac.store.note(id: id)), b = try #require(try phone.store.note(id: id))
        #expect(a.createdAt == b.createdAt && a.modifiedAt == b.modifiedAt && a.text == b.text)
    }
}

actor SeenBox {
    private(set) var value = false
    func set(_ v: Bool) { value = v }
}
