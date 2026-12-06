// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CoreGraphics
import Foundation
import GRDB
import ImageIO
import Network
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import TheoNotesCore

/// An HTTP server on 127.0.0.1 that answers each path with a fixed response and keeps the requests.
private final class LocalServer: Sendable {
    private let listener: NWListener
    private let routes: [String: Data?]
    private let log = Mutex<[String]>([])
    let base: URL

    var requests: [String] { log.withLock { $0 } }

    /// `routes`: path → whole response; nil never answers.
    init(_ routes: [String: Data?]) async throws {
        self.routes = routes
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        let box = Box()
        self.box = box
        let connections = Connections()
        listener.newConnectionHandler = { connection in
            connections.held.withLock { $0.append(connection) }
            connection.start(queue: .global())
            box.server.withLock { $0 }?.receive(connection, Data())
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let resumed = Mutex(false)
            listener.stateUpdateHandler = { state in
                let first = resumed.withLock { done in
                    if case .ready = state { defer { done = true }; return !done }
                    if case .failed = state { defer { done = true }; return !done }
                    return false
                }
                guard first else { return }
                if case .failed(let error) = state { continuation.resume(throwing: error) } else { continuation.resume() }
            }
            listener.start(queue: .global())
        }
        base = URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!
        box.server.withLock { $0 = self }
    }

    private final class Connections: Sendable { let held = Mutex<[NWConnection]>([]) }
    private final class Box: Sendable { let server = Mutex<LocalServer?>(nil) }
    private let box: Box

    func stop() {
        box.server.withLock { $0 = nil }
        listener.cancel()
    }

    private func receive(_ connection: NWConnection, _ soFar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            let all = soFar + (data ?? Data())
            let text = String(decoding: all, as: UTF8.self)
            guard text.contains("\r\n\r\n") else {
                if !done, error == nil { self.receive(connection, all) }
                return
            }
            self.log.withLock { $0.append(text) }
            let path = String(text.split(separator: " ").dropFirst().first ?? "")
            guard let route = self.routes[path] else {
                return Self.send(Self.response(status: "404 Not Found", body: Data()), on: connection)
            }
            if let route { Self.send(route, on: connection) }
        }
    }

    private static func send(_ data: Data, on connection: NWConnection) {
        connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
    }

    static func response(status: String = "200 OK", type: String = "text/html; charset=utf-8", headers: [String] = [], body: Data) -> Data {
        let head = (["HTTP/1.1 \(status)", "Content-Type: \(type)", "Content-Length: \(body.count)", "Connection: close"] + headers)
            .joined(separator: "\r\n") + "\r\n\r\n"
        return Data(head.utf8) + body
    }

    static func page(_ html: String, headers: [String] = []) -> Data { response(headers: headers, body: Data(html.utf8)) }

    static func redirect(to path: String) -> Data { response(status: "302 Found", headers: ["Location: \(path)", "Set-Cookie: seen=1; Path=/"], body: Data()) }
}

private func png(side: Int) -> Data {
    let context = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.45, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: side, height: side))
    let output = NSMutableData()
    let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return output as Data
}

private func localFetcher() -> LinkPreviewFetcher {
    var fetcher = LinkPreviewFetcher()
    fetcher.timeout = 20
    fetcher.allows = { $0.host() == "127.0.0.1" }
    fetcher.resolvesPublic = { _ in true }
    fetcher.peerIsPublic = { _ in true }
    fetcher.upgradesToHTTPS = false
    return fetcher
}

@Suite struct LinkPreviewFetcherTests {
    @Test func readsTitleDescriptionAndPictureWithoutCookies() async throws {
        let server = try await LocalServer([
            "/start": LocalServer.redirect(to: "/page"),
            "/page": LocalServer.page("""
                <html><head><title>Plain title</title>
                <meta property="og:title" content="Tea &amp; Notes &#8211; &#x41;">
                <meta content='About "tea"' property='og:description'>
                <meta property="og:image" content="/picture.png"></head></html>
                """, headers: ["Set-Cookie: id=7; Path=/"]),
            "/picture.png": LocalServer.response(type: "image/png", body: png(side: 900)),
        ])
        defer { server.stop() }
        let preview = try #require(await localFetcher().preview(of: server.base.appendingPathComponent("start")))
        #expect(preview.title == "Tea & Notes – A")
        #expect(preview.summary == "About \"tea\"")
        let image = try #require(preview.image)
        let source = try #require(CGImageSourceCreateWithData(image as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == LinkPreviewFetcher.maxImageSide)
        #expect(server.requests.count == 3)
        #expect(server.requests.allSatisfy { !$0.lowercased().contains("\r\ncookie:") && !$0.lowercased().contains("\r\nauthorization:") })
        #expect(server.requests.allSatisfy { $0.contains("User-Agent: \(LinkPreviewFetcher.userAgent)\r\n") })
    }

    @Test func pageIsCutAtTheCapAndOversizePicturesAreDropped() async throws {
        let filler = String(repeating: "x", count: 4096)
        let server = try await LocalServer([
            "/early": LocalServer.page("<title>Early</title><meta property=og:image content=/big.png>" + filler),
            "/late": LocalServer.page(filler + "<title>Late</title>"),
            "/big.png": LocalServer.response(type: "image/png", body: png(side: 64) + Data(count: 4096)),
        ])
        defer { server.stop() }
        var fetcher = localFetcher()
        fetcher.maxHTMLBytes = 1024
        fetcher.maxImageBytes = 1024
        #expect(await fetcher.preview(of: server.base.appendingPathComponent("early")) == LinkPreview(title: "Early"))
        #expect(await fetcher.preview(of: server.base.appendingPathComponent("late")) == nil)
    }

    @Test func refusesOtherTypesErrorsAndSilentServers() async throws {
        let server = try await LocalServer([
            "/text": LocalServer.response(type: "text/plain", body: Data("<title>No</title>".utf8)),
            "/gone": LocalServer.response(status: "410 Gone", body: Data("<title>No</title>".utf8)),
            "/silent": Data?.none,
        ])
        defer { server.stop() }
        var fetcher = localFetcher()
        #expect(await fetcher.preview(of: server.base.appendingPathComponent("text")) == nil)
        #expect(await fetcher.preview(of: server.base.appendingPathComponent("gone")) == nil)
        fetcher.timeout = 0.5
        let started = ContinuousClock.now
        #expect(await fetcher.preview(of: server.base.appendingPathComponent("silent")) == nil)
        #expect(ContinuousClock.now - started < .seconds(15))
    }

    @Test func followsThreeRedirectsAndNoMoreAndNoneToARefusedHost() async throws {
        let server = try await LocalServer([
            "/a": LocalServer.redirect(to: "/b"), "/b": LocalServer.redirect(to: "/c"), "/c": LocalServer.redirect(to: "/end"),
            "/end": LocalServer.page("<title>End</title>"),
            "/four": LocalServer.redirect(to: "/a"),
            "/away": LocalServer.redirect(to: "http://localhost:1/x"),
        ])
        defer { server.stop() }
        #expect(await localFetcher().preview(of: server.base.appendingPathComponent("a"))?.title == "End")
        let before = server.requests.count
        #expect(await localFetcher().preview(of: server.base.appendingPathComponent("four")) == nil)
        #expect(server.requests.count == before + 4)
        #expect(await localFetcher().preview(of: server.base.appendingPathComponent("away")) == nil)
    }

    @Test(arguments: [
        ("https://example.org/a", true), ("https://93.184.216.34/", true), ("http://example.org/", false),
        ("https://localhost/", false), ("https://printer.local/", false), ("https://router/", false),
        ("https://127.0.0.1/", false), ("https://10.1.2.3/", false), ("https://192.168.0.1./", false),
        ("https://172.20.0.1/", false), ("https://169.254.1.1/", false), ("https://[::1]/", false),
        ("https://user:pw@example.org/", false), ("file:///etc/hosts", false),
    ])
    func onlyPublicHTTPSIsAsked(url: String, allowed: Bool) throws {
        #expect(LinkPreviewFetcher.isPublicHTTPS(try #require(URL(string: url))) == allowed)
    }

    @Test func aNameThatResolvesIntoTheLocalNetworkIsNeverAsked() async throws {
        let server = try await LocalServer([
            "/page": LocalServer.page("<title>Page</title>"),
            "/hop": LocalServer.redirect(to: "/page"),
        ])
        defer { server.stop() }
        var fetcher = localFetcher()
        fetcher.resolvesPublic = { _ in false }
        #expect(await fetcher.preview(of: server.base.appendingPathComponent("page")) == nil)
        #expect(server.requests.isEmpty)
        // Allowed at first, refused at the redirect target.
        let hosts = Mutex<[String]>([])
        fetcher.resolvesPublic = { host in hosts.withLock { $0.append(host) }; return hosts.withLock { $0.count } == 1 }
        #expect(await fetcher.preview(of: server.base.appendingPathComponent("hop")) == nil)
        #expect(hosts.withLock { $0 }.count == 2)
        #expect(server.requests.count == 1)
    }

    @Test func aPageFromANonPublicPeerIsThrownAway() async throws {
        let server = try await LocalServer(["/page": LocalServer.page("<title>Page</title>")])
        defer { server.stop() }
        // The name passed the DNS check, but the connection really went to 127.0.0.1.
        var fetcher = localFetcher()
        fetcher.peerIsPublic = { LinkPreviewFetcher.isPublicAddress($0) }
        #expect(await fetcher.preview(of: server.base.appendingPathComponent("page")) == nil)
        #expect(server.requests.count == 1)
        fetcher.peerIsPublic = { _ in true }
        #expect(await fetcher.preview(of: server.base.appendingPathComponent("page"))?.title == "Page")
        // A page cut at the size limit is judged by its peer too.
        let long = try await LocalServer(["/page": LocalServer.page("<title>Page</title>" + String(repeating: "x", count: 5000))])
        defer { long.stop() }
        fetcher.maxHTMLBytes = 200
        fetcher.peerIsPublic = { LinkPreviewFetcher.isPublicAddress($0) }
        #expect(await fetcher.preview(of: long.base.appendingPathComponent("page")) == nil)
        fetcher.peerIsPublic = { _ in true }
        #expect(await fetcher.preview(of: long.base.appendingPathComponent("page"))?.title == "Page")
    }

    @Test func peerAddressesAreJudgedLikeResolvedOnes() {
        for text in ["127.0.0.1", "10.1.2.3", "192.168.0.9", "::1", "fe80::1%en0", "fd00::2", "::ffff:10.0.0.1", "nonsense"] {
            #expect(LinkPreviewFetcher.isPublicAddress(text) == false, "\(text)")
        }
        for text in ["93.184.216.34", "2606:2800:220:1:248:1893:25c8:1946"] { #expect(LinkPreviewFetcher.isPublicAddress(text), "\(text)") }
    }

    @Test func theSystemResolverJudgesNamesAndLiterals() async {
        #expect(await LinkPreviewFetcher.resolvesToPublic("localhost") == false)
        #expect(await LinkPreviewFetcher.resolvesToPublic("nothing.invalid") == false)
        #expect(await LinkPreviewFetcher.resolvesToPublic("93.184.216.34") == true)
    }

    @Test func metadataIsOnePlainLine() {
        let meta = PageMetadata(html: "<script>var a = '<title>No</title>'</script><!-- <title>No</title> --><title>\n  Two\u{202E}\n lines </title>")
        #expect(meta.title == "Two lines")
        #expect(PageMetadata(html: "<title>\(String(repeating: "a", count: 900))</title>").title?.count == 200)
        #expect(PageMetadata(html: "<p>none</p>").title == nil)
    }

    @Test func anEscapedTitleMakesNoTagAndKeepsTheLink() {
        // What the editor writes for "Learn #swift [now]" (link-cards.ts escapeTitle).
        let parsed = NoteParser.metadata(for: "# T\n\n[Learn \\#swift \\[now\\]](https://example.org)")
        #expect(parsed.tags.isEmpty)
    }
}

@Suite struct LinkPreviewsTests {
    private struct Library {
        let db: AppDatabase
        let note: String
        let previews: LinkPreviews
        let asked: Asked

        final class Asked: Sendable {
            let urls = Mutex<[String]>([])
            let answer = Mutex<LinkPreview?>(LinkPreview(title: "Fetched"))
        }

        init() throws {
            let tmp = try TempPaths()
            db = try AppDatabase.inMemory()
            note = try NoteStore(db: db, notifier: nil, paths: tmp.paths).create(text: "# N").id
            let asked = Asked()
            self.asked = asked
            previews = LinkPreviews(db: db) { url in
                asked.urls.withLock { $0.append(url.absoluteString) }
                return asked.answer.withLock { $0 }
            }
        }

        func ask(_ mode: LinkPreviewMode, note id: String? = nil, url: String = "https://example.org/a") async -> LinkPreview? {
            await previews.preview(for: LinkPreviewRequest(noteId: id ?? note, requestId: "r", url: url, mode: mode))
        }
    }

    @Test func offByDefaultAsksNothingEvenWithACache() async throws {
        let library = try Library()
        #expect(Settings(db: library.db).loadLinkPreviews == false)
        for mode in [LinkPreviewMode.cache, .paste, .refresh] { #expect(await library.ask(mode) == nil) }
        #expect(library.asked.urls.withLock { $0 }.isEmpty)
    }

    @Test func aSwitchedOffLibrarySendsNoRequest() async throws {
        let server = try await LocalServer(["/a": LocalServer.page("<title>A</title>")])
        defer { server.stop() }
        let library = try Library()
        let previews = LinkPreviews(db: library.db) { await localFetcher().preview(of: $0) }
        let request = LinkPreviewRequest(noteId: library.note, requestId: "r", url: server.base.absoluteString + "/a", mode: .paste)
        #expect(await previews.preview(for: request) == nil)
        #expect(server.requests.isEmpty)
        Settings(db: library.db).loadLinkPreviews = true
        #expect(await previews.preview(for: request)?.title == "A")
        #expect(server.requests.count == 1)
    }

    @Test func onlyPasteAndRefreshAskThePage() async throws {
        let library = try Library()
        Settings(db: library.db).loadLinkPreviews = true
        #expect(await library.ask(.cache) == nil)
        #expect(library.asked.urls.withLock { $0 }.isEmpty)
        #expect(await library.ask(.paste)?.title == "Fetched")
        #expect(await library.ask(.paste)?.title == "Fetched")
        #expect(await library.ask(.cache)?.title == "Fetched")
        #expect(library.asked.urls.withLock { $0 }.count == 1)
        library.asked.answer.withLock { $0 = LinkPreview(title: "Newer") }
        #expect(await library.ask(.refresh)?.title == "Newer")
        library.asked.answer.withLock { $0 = nil }
        #expect(await library.ask(.refresh)?.title == "Newer")
        try library.previews.clear()
        #expect(await library.ask(.cache) == nil)
    }

    @Test func theCacheReportsWhenItIsEmptied() async throws {
        let library = try Library()
        Settings(db: library.db).loadLinkPreviews = true
        var seen = library.previews.observeEmpty().makeAsyncIterator()
        #expect(try await seen.next() == true)
        #expect(await library.ask(.paste)?.title == "Fetched")
        #expect(try await seen.next() == false)
        try library.previews.clear()
        #expect(try await seen.next() == true)
    }

    @Test func lockedAndUnknownNotesAskNothingAndLockingForgetsTheLinks() async throws {
        let library = try Library()
        Settings(db: library.db).loadLinkPreviews = true
        #expect(await library.ask(.paste, note: "nope") == nil)
        try await library.db.pool.write { db in
            try db.execute(sql: "UPDATE note SET text = '# N\nhttps://example.org/a' WHERE id = ?", arguments: [library.note])
        }
        #expect(await library.ask(.paste) != nil)
        try await library.db.pool.write { try $0.execute(sql: "UPDATE note SET isLocked = 1 WHERE id = ?", arguments: [library.note]) }
        #expect(try await library.db.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM link_preview") } == 0)
        for mode in [LinkPreviewMode.cache, .paste, .refresh] { #expect(await library.ask(mode) == nil) }
        #expect(library.asked.urls.withLock { $0 }.count == 1)
    }

    @Test func aNoteLockedWhileThePageLoadsGetsNothingStored() async throws {
        let library = try Library()
        Settings(db: library.db).loadLinkPreviews = true
        let db = library.db, note = library.note
        let previews = LinkPreviews(db: db) { _ in
            try? await db.pool.write { try $0.execute(sql: "UPDATE note SET isLocked = 1 WHERE id = ?", arguments: [note]) }
            return LinkPreview(title: "Late")
        }
        let request = LinkPreviewRequest(noteId: note, requestId: "r", url: "https://example.org/a", mode: .paste)
        #expect(await previews.preview(for: request) == nil)
        #expect(try await db.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM link_preview") } == 0)
    }

    @Test func theCacheWriteItselfRefusesALockedNote() async throws {
        let library = try Library()
        Settings(db: library.db).loadLinkPreviews = true
        let db = library.db, note = library.note
        let previews = LinkPreviews(db: db) { _ in nil }
        // The lock lands after the last `allows` read and before the write: only the write's own check can stop it.
        try await db.pool.write { try $0.execute(sql: "UPDATE note SET isLocked = 1 WHERE id = ?", arguments: [note]) }
        #expect(previews.store("https://example.org/a", LinkPreview(title: "Late"), noteId: note) == false)
        #expect(try await db.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM link_preview") } == 0)
    }

    @Test func theDailySnapshotHoldsNoPreview() async throws {
        let tmp = try TempPaths()
        let db = try AppDatabase(path: tmp.paths.database)
        try await db.pool.write {
            try $0.execute(sql: "INSERT INTO link_preview (url, title, fetched_at, status) VALUES ('https://example.org/a', 'A', 0, 'ok')")
        }
        let copy = try #require(try LibraryBackup(database: db, paths: tmp.paths).createDailyDatabaseSnapshot())
        let snapshot = try DatabaseQueue(path: copy.path)
        #expect(try await snapshot.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM link_preview") } == 0)
    }
}
