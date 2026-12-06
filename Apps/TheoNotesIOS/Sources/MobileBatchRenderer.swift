// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import TheoNotesCore
import Foundation
import WebKit

/// A batch renderer has no editor session, attachment database, clipboard or bridge handler.
@MainActor final class MobileBatchRenderer: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private var failure: (any Error)?
    /// The export page, which alone offers the document model of Word export.
    static let exportPage = URL(string: "\(AssetSchemeHandler.scheme)://\(AssetSchemeHandler.host)/export.html")!

    init(page: URL = AssetSchemeHandler.indexURL) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(AssetSchemeHandler(), forURLScheme: AssetSchemeHandler.scheme)
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.load(URLRequest(url: page))
    }
    func cancel() { webView.stopLoading(); webView.loadHTMLString("", baseURL: nil) }
    func render(source: String, attachments: [String: String], keepTags: Bool, wikiLinks: [String: String], foreground: String = "#000000") async throws -> MobileRenderedNote {
        return try await withTaskCancellationHandler {
            try await renderPrepared(source: source, attachments: attachments, keepTags: keepTags, wikiLinks: wikiLinks, foreground: foreground)
        } onCancel: { Task { @MainActor in self.cancel() } }
    }
    private func renderPrepared(source: String, attachments: [String: String], keepTags: Bool, wikiLinks: [String: String], foreground: String) async throws -> MobileRenderedNote {
        try await wait(for: "window.__baerchen?.renderNote")
        let result = try await webView.callAsyncJavaScript("return window.__baerchen.renderNote(source, {attachments, keepTags, wikiLinks, foreground})",
            arguments: ["source": source, "attachments": attachments, "keepTags": keepTags, "wikiLinks": wikiLinks, "foreground": foreground], in: nil, contentWorld: .page)
        guard let value = result as? [String: String], let html = value["html"], let text = value["text"] else { throw CocoaError(.fileReadCorruptFile) }
        return MobileRenderedNote(html: html, text: text)
    }
    private func wait(for function: String) async throws {
        for _ in 0..<200 {
            try Task.checkCancellation()
            if let failure { throw failure }
            let ready = try? await webView.evaluateJavaScript("typeof \(function) === 'function'") as? Bool
            if ready == true { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
    }

    /// `source` as a Word file: the export page renders it, the writer both apps share builds the
    /// document (spec 5.4). `images` are the note's pictures as `data:` URIs by filename; empty leaves
    /// them out.
    static func word(note: Note, source: String, keepTags: Bool, images: [String: String]) async throws -> Data {
        let text = keepTags ? source : ExportText.removingTags(source)
        let request = RenderRequest(noteId: note.id, title: note.title, text: text, mode: .richText, attachmentSources: images,
            wikiLinks: NoteParser.metadata(for: text).wikiLinks.map { _ in nil })
        let renderer = MobileBatchRenderer(page: exportPage)
        defer { renderer.cancel() }
        let model = try await withTaskCancellationHandler {
            try await renderer.docModel(request)
        } onCancel: { Task { @MainActor in renderer.cancel() } }
        return DocxWriter.data(model) { picture in
            picture.range(of: ";base64,").flatMap { Data(base64Encoded: String(picture[$0.upperBound...])) }
        }
    }

    /// One e-book (C1): the export page renders every chapter, the writer both apps share builds the
    /// book. `mayContinue` is asked before each chapter and again before the book is put together.
    static func book(_ export: EpubExport, title: String, mayContinue: () throws -> Void) async throws -> Data {
        // The book is put together in memory.
        let bytes = export.requests.reduce(0) { total, request in
            request.attachmentSources.keys.reduce(total) { $0 + (request.attachmentSizes?[$1] ?? 0) }
        }
        guard bytes <= 256 * 1024 * 1024 else {
            throw CocoaError(.fileReadTooLarge, userInfo: [NSLocalizedDescriptionKey: "These pictures are too large for one e-book. Export fewer notes at a time."])
        }
        let renderer = MobileBatchRenderer(page: exportPage)
        defer { renderer.cancel() }
        var pages: [EpubWriter.Page] = []
        for request in export.requests {
            try mayContinue()
            pages.append(try await withTaskCancellationHandler {
                try await renderer.epubPage(request)
            } onCancel: { Task { @MainActor in renderer.cancel() } })
        }
        try mayContinue()
        let made = try await Task.detached(priority: .userInitiated) { [pages] in try export.data(title: title, pages: pages) }.value
        return made.data
    }

    private func docModel(_ request: RenderRequest) async throws -> DocModel {
        try await call("docModel", request)
    }

    private func epubPage(_ request: RenderRequest) async throws -> EpubWriter.Page {
        try await call("xhtml", request)
    }

    private func call<T: Decodable>(_ function: String, _ request: RenderRequest) async throws -> T {
        try await wait(for: "window.baerchenExport?.\(function)")
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request))
        let result = try await webView.callAsyncJavaScript("return await window.baerchenExport.\(function)(request)",
            arguments: ["request": json], in: nil, contentWorld: .page)
        guard let result, JSONSerialization.isValidJSONObject(result) else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: result))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { failure = error }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { failure = error }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failure = CocoaError(.fileReadUnknown) }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let url = navigationAction.request.url
        decisionHandler((url?.scheme == AssetSchemeHandler.scheme && url?.host == "editor") || url?.absoluteString == "about:blank" ? .allow : .cancel)
    }
}
