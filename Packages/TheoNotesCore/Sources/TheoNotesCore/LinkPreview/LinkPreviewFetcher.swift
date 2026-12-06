// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Synchronization
import ImageIO
import UniformTypeIdentifiers

/// Reads one page's title, description and picture. https only (a pasted `http` link is asked for
/// over https), an ephemeral session without cookies, cache or credentials, at most
/// `maxRedirects` redirects, `timeout` for each of the page and the picture, at most
/// `maxHTMLBytes` of the page and `maxImageBytes` of the picture, which is re-encoded here.
struct LinkPreviewFetcher: Sendable {
    static let maxHTMLBytes = 512 * 1024
    static let maxImageBytes = 2 * 1024 * 1024
    static let maxRedirects = 3
    static let maxImageSide = 480
    static let maxImagePixels = 40_000_000
    static let userAgent = "Mozilla/5.0 (compatible; LinkPreview/1.0)"

    var timeout: TimeInterval = 5
    var maxHTMLBytes = Self.maxHTMLBytes
    var maxImageBytes = Self.maxImageBytes
    /// What may be asked for, checked for the URL, the picture and every redirect target.
    var allows: @Sendable (URL) -> Bool = Self.isPublicHTTPS
    /// Off only for the tests' local server.
    var upgradesToHTTPS = true

    /// Whether a host name resolves only to public addresses; checked before every request,
    /// redirect target and picture. Off only for the tests' local server.
    var resolvesPublic: @Sendable (String) async -> Bool = { await Self.resolvesToPublic($0) }

    /// The text of a URL alone: https, no credentials, no literal local name or address.
    static func isPublicHTTPS(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              var host = url.host(percentEncoded: false)?.lowercased() else { return false }
        while host.hasSuffix(".") { host.removeLast() }
        // No dot: a bare local name, `localhost`, or an IPv6 literal.
        guard host.contains("."), !host.contains(":"), !host.hasSuffix(".local"), !host.hasSuffix(".localhost") else { return false }
        var v4 = in_addr()
        guard inet_aton(host, &v4) != 0 else { return true }
        let bytes = withUnsafeBytes(of: v4) { Array($0) }
        return isPublicIPv4(bytes)
    }

    private static func isPublicIPv4(_ bytes: [UInt8]) -> Bool {
        switch (bytes[0], bytes[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (192, 168), (172, 16...31), (100, 64...127), (224..., _): return false
        default: return true
        }
    }

    private static func isPublicIPv6(_ b: [UInt8]) -> Bool {
        if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff { return isPublicIPv4(Array(b[12..<16])) }
        if b.allSatisfy({ $0 == 0 }) || b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return false }
        return !(b[0] & 0xfe == 0xfc || (b[0] == 0xfe && b[1] & 0xc0 == 0x80) || b[0] == 0xff)
    }

    /// Whether the address a connection really went to (`URLSessionTaskTransactionMetrics.remoteAddress`)
    /// is public. Judged once the transfer is done, so a name that changed its answer after the DNS
    /// check still gets its page thrown away; the request itself had already been sent (URLSession
    /// has no hook before the connect).
    var peerIsPublic: @Sendable (String) -> Bool = { Self.isPublicAddress($0) }

    static func isPublicAddress(_ text: String) -> Bool {
        let address = text.split(separator: "%").first.map(String.init) ?? text  // an IPv6 scope id
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 { return isPublicIPv4(withUnsafeBytes(of: v4) { Array($0) }) }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, address, &v6) == 1 { return isPublicIPv6(withUnsafeBytes(of: v6) { Array($0) }) }
        return false
    }

    static func resolvesToPublic(_ host: String, timeout: TimeInterval = 5) async -> Bool {
        var v4 = in_addr()
        if inet_aton(host, &v4) != 0 { return true }  // A literal: `isPublicHTTPS` judged it.
        return await withCheckedContinuation { continuation in
            let done = Mutex(false)
            let finish = { @Sendable (answer: Bool) in
                let first = done.withLock { was in defer { was = true }; return !was }
                if first { continuation.resume(returning: answer) }
            }
            DispatchQueue(label: "com.truebrewbirdie.theonotes.linkpreview.dns").async {
                var hints = addrinfo()
                hints.ai_family = AF_UNSPEC
                hints.ai_socktype = SOCK_STREAM
                var head: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, nil, &hints, &head) == 0 else { return finish(false) }
                defer { freeaddrinfo(head) }
                var found = false
                var next = head
                while let entry = next?.pointee {
                    var ok = false
                    if let raw = entry.ai_addr, entry.ai_family == AF_INET {
                        ok = raw.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                            isPublicIPv4(withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) })
                        }
                    } else if let raw = entry.ai_addr, entry.ai_family == AF_INET6 {
                        ok = raw.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                            isPublicIPv6(withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) })
                        }
                    }
                    if !ok { return finish(false) }
                    found = true
                    next = entry.ai_next
                }
                finish(found)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }

    func preview(of url: URL) async -> LinkPreview? {
        var target = url
        if upgradesToHTTPS, target.scheme?.lowercased() == "http", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.scheme = "https"
            if parts.port == 80 { parts.port = nil }
            target = parts.url ?? url
        }
        guard let page = await get(target, limit: maxHTMLBytes, truncate: true, accept: "text/html,application/xhtml+xml",
                                   types: ["text/html", "application/xhtml+xml"]) else { return nil }
        let meta = PageMetadata(html: Self.text(page.data, encoding: page.encoding))
        guard let title = meta.title else { return nil }
        var preview = LinkPreview(title: title, summary: meta.summary)
        if let source = meta.image, let imageURL = URL(string: source, relativeTo: page.url)?.absoluteURL,
           let picture = await get(imageURL, limit: maxImageBytes, truncate: false, accept: "image/*", types: nil) {
            preview.image = Self.thumbnail(picture.data)
        }
        return preview
    }

    private struct Body {
        var data: Data
        var url: URL
        var encoding: String?
    }

    /// nil for anything but a 200 of an expected type within the limits. `truncate`: a longer body
    /// is cut at `limit` and used; otherwise it is refused.
    private func get(_ url: URL, limit: Int, truncate: Bool, accept: String, types: Set<String>?) async -> Body? {
        guard allows(url), let host = url.host(percentEncoded: false), await resolvesPublic(host) else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        let redirects = Redirects(allows: allows, resolvesPublic: resolvesPublic, peerIsPublic: peerIsPublic)
        let session = URLSession(configuration: configuration, delegate: redirects, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        // One deadline for the whole transfer: a server that trickles bytes is cut off too.
        let deadline = Task { [timeout] in
            try await Task.sleep(for: .seconds(timeout))
            session.invalidateAndCancel()
        }
        defer { deadline.cancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  types.map({ $0.contains(http.mimeType?.lowercased() ?? "") }) ?? true,
                  truncate || http.expectedContentLength <= Int64(limit) else { return nil }
            var data = Data()
            for try await byte in bytes {
                if data.count == limit {
                    guard truncate else { return nil }
                    bytes.task.cancel()  // the metrics are delivered for a cancelled task too
                    break
                }
                data.append(byte)
            }
            // Nothing is used before the connection's peer was seen: a cut-off page waits for the metrics.
            guard await redirects.peerWasPublic() else { return nil }
            return Body(data: data, url: http.url ?? url, encoding: http.textEncodingName)
        } catch {
            return nil
        }
    }

    /// Follows at most `maxRedirects` redirects, each only to an allowed URL and never from https
    /// to http. A refused redirect ends as its own 3xx answer, which `get` rejects.
    private final class Redirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let allows: @Sendable (URL) -> Bool
        private var count = 0  // Only the serial delegate queue touches it.
        let resolvesPublic: @Sendable (String) async -> Bool
        let peerIsPublic: @Sendable (String) -> Bool
        private let refused = Mutex(false)
        private let seen = Mutex(false)

        /// True once the metrics arrived (at most 2 s are waited for) and every connection went to a public address.
        func peerWasPublic() async -> Bool {
            for _ in 0..<100 {
                if seen.withLock({ $0 }) { return !refused.withLock { $0 } }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return false
        }

        init(
            allows: @escaping @Sendable (URL) -> Bool, resolvesPublic: @escaping @Sendable (String) async -> Bool,
            peerIsPublic: @escaping @Sendable (String) -> Bool
        ) {
            self.allows = allows
            self.resolvesPublic = resolvesPublic
            self.peerIsPublic = peerIsPublic
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            for transaction in metrics.transactionMetrics where transaction.resourceFetchType == .networkLoad {
                if !(transaction.remoteAddress.map(peerIsPublic) ?? false) { refused.withLock { $0 = true } }
            }
            seen.withLock { $0 = true }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            count += 1
            guard count <= LinkPreviewFetcher.maxRedirects, let target = request.url, allows(target),
                  !(response.url?.scheme?.lowercased() == "https" && target.scheme?.lowercased() != "https"),
                  let host = target.host(percentEncoded: false), await resolvesPublic(host)
            else { return nil }
            return request
        }
    }

    static func text(_ data: Data, encoding: String?) -> String {
        if let encoding {
            let cf = CFStringConvertIANACharSetNameToEncoding(encoding as CFString)
            if cf != kCFStringEncodingInvalidId,
               let text = String(data: data, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))) { return text }
        }
        // A page cut mid-character still decodes this way.
        let utf8 = String(decoding: data, as: UTF8.self)
        return utf8.prefix(4096).lowercased().contains("charset=iso-8859-1")
            ? String(data: data, encoding: .isoLatin1) ?? utf8 : utf8
    }

    /// The picture as a PNG at most `maxImageSide` wide or high; nil for anything that is no still
    /// bitmap of a known type, or too large to decode.
    static func thumbnail(_ data: Data) -> Data? {
        let allowed: [UTType] = [.png, .jpeg, .gif, .webP, .heic]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), allowed.contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maxImagePixels / height,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxImageSide,
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}

/// `<title>` and the Open Graph tags of a page, as plain one-line text.
struct PageMetadata: Equatable {
    var title: String?
    var summary: String?
    var image: String?

    init(html: String) {
        // Scripts and comments may hold text that looks like tags.
        let clean = html.replacingOccurrences(
            of: "(?is)<!--.*?-->|<script\\b.*?</script>|<style\\b.*?</style>", with: " ", options: .regularExpression)
        var meta: [String: String] = [:]
        for tag in clean.matches(of: /(?i)<meta\b(?:[^>"']|"[^"]*"|'[^']*')*>/) {
            var attributes: [String: String] = [:]
            for pair in tag.output.matches(of: /([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/) {
                attributes[pair.1.lowercased()] = String(pair.2 ?? pair.3 ?? pair.4 ?? "")
            }
            if let key = (attributes["property"] ?? attributes["name"])?.lowercased(), let content = attributes["content"],
               meta[key] == nil { meta[key] = content }
        }
        let element = clean.firstMatch(of: /(?is)<title\b[^>]*>(.*?)<\/title>/).map { String($0.1) }
        title = Self.line(meta["og:title"], limit: 200) ?? Self.line(element, limit: 200)
        summary = Self.line(meta["og:description"] ?? meta["description"], limit: 300)
        image = meta["og:image"].map { Self.unescape($0).trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func line(_ raw: String?, limit: Int) -> String? {
        guard let raw else { return nil }
        // Control and direction-override characters never reach a note.
        let scalars = unescape(raw).unicodeScalars.filter {
            $0.properties.isWhitespace || ($0.properties.generalCategory != .control && !$0.properties.isBidiControl)
        }
        let text = String(String.UnicodeScalarView(scalars)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return nil }
        return text.count > limit ? text.prefix(limit - 1) + "…" : text
    }

    private static func unescape(_ text: String) -> String {
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—", "hellip": "…"]
        return text.replacing(/&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]{2,8});/) { match in
            let name = String(match.1)
            if name.hasPrefix("#") {
                let hex = name.dropFirst().first.map { $0 == "x" || $0 == "X" } ?? false
                let code = UInt32(name.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10)
                return code.flatMap(Unicode.Scalar.init).map(String.init) ?? String(match.0)
            }
            return named[name] ?? String(match.0)
        }
    }
}
