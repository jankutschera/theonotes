// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import os

private let linkLogger = Logger(subsystem: "com.truebrewbirdie.baerchen", category: "linkPreviews")

extension SettingKey where Value == Bool {
    /// "Load link previews". Off until the user turns it on: while off the app asks no website for
    /// anything. Device-local; never part of `Settings.Snapshot`.
    public static var loadLinkPreviews: SettingKey<Bool> { .init("loadLinkPreviews", default: false) }
}

extension Settings {
    public var loadLinkPreviews: Bool {
        get { (try? value(.loadLinkPreviews)) ?? false }
        nonmutating set {
            do { try set(.loadLinkPreviews, to: newValue) } catch { linkLogger.error("setting loadLinkPreviews not saved: \(error)") }
        }
    }
}

/// What a page told about itself, as cached on this device.
public struct LinkPreview: Equatable, Sendable {
    public var title: String
    public var summary: String?
    /// The re-encoded PNG thumbnail.
    public var image: Data?

    public init(title: String, summary: String? = nil, image: Data? = nil) {
        self.title = title
        self.summary = summary
        self.image = image
    }
}

/// The only way to a link preview: the switch, the locked-note rule and the cache are enforced
/// here, so a host cannot fetch around them. The cache (`link_preview`) is local to the device:
/// not synced, not in backups or exports.
public struct LinkPreviews: Sendable {
    public static let toggleTitle = "Load link previews"
    public static let caption =
        "When on, pasting a web link loads that page to show its title and a preview. "
        + "The page's site sees your IP address, like opening it in a browser. Nothing is sent to us."
    public static let clearTitle = "Clear Link Previews"

    private let db: AppDatabase
    private let load: @Sendable (URL) async -> LinkPreview?

    public init(db: AppDatabase) {
        self.init(db: db) { await LinkPreviewFetcher().preview(of: $0) }
    }

    init(db: AppDatabase, load: @escaping @Sendable (URL) async -> LinkPreview?) {
        self.db = db
        self.load = load
    }

    /// The switch, and again after every change of the setting table.
    public func observeEnabled() -> AsyncValueObservation<Bool> {
        ValueObservation.tracking { try Settings.value(.loadLinkPreviews, in: $0) }.removeDuplicates().values(in: db.pool)
    }

    /// Whether the cache holds nothing, and again after every change of it. A host that sees it turn
    /// true after being false redraws the cards of its open note (Clear Link Previews, locking a note).
    public func observeEmpty() -> AsyncValueObservation<Bool> {
        ValueObservation.tracking { try !Bool.fetchOne($0, sql: "SELECT EXISTS (SELECT 1 FROM link_preview)")! }
            .removeDuplicates().values(in: db.pool)
    }

    public func clear() throws {
        try db.pool.write { try $0.execute(sql: "DELETE FROM link_preview") }
    }

    /// Always an answer, so the editor can settle its request; empty when previews are off, the
    /// note is locked or unknown, or the page gave nothing.
    public func answer(_ request: LinkPreviewRequest) async -> HostToEditorMessage {
        let preview = await preview(for: request)
        return .linkPreview(LinkPreviewReply(
            requestId: request.requestId, url: request.url, title: preview?.title, summary: preview?.summary,
            image: preview?.image?.base64EncodedString()))
    }

    func preview(for request: LinkPreviewRequest) async -> LinkPreview? {
        guard allows(request.noteId) else { return nil }
        if request.mode != .refresh, let cached = cached(request.url) { return cached }
        guard request.mode != .cache, let url = URL(string: request.url) else { return nil }
        let loaded = await load(url)
        // The switch may have been turned off, or the note locked, while the page loaded.
        guard allows(request.noteId) else { return nil }
        // A failed refresh keeps what is already known.
        if loaded == nil, let kept = cached(request.url) { return kept }
        return store(request.url, loaded, noteId: request.noteId) ? loaded : nil
    }

    private func allows(_ noteId: String) -> Bool {
        let allowed = try? db.pool.read { db in
            try Settings.value(.loadLinkPreviews, in: db)
                && Bool.fetchOne(db, sql: "SELECT isLocked = 0 FROM note WHERE id = ?", arguments: [noteId]) == true
        }
        return allowed ?? false
    }

    private func cached(_ url: String) -> LinkPreview? {
        do {
            return try db.pool.read { db in
                try Row.fetchOne(db, sql: "SELECT title, summary, image FROM link_preview WHERE url = ? AND status = 'ok'", arguments: [url])
                    .map { LinkPreview(title: $0["title"], summary: $0["summary"], image: $0["image"]) }
            }
        } catch {
            linkLogger.error("link preview cache unreadable: \(error)")
            return nil
        }
    }

    /// The permission is read in the writing transaction itself: a lock that commits first leaves
    /// nothing to insert, one that commits after it runs `link_preview_forget_locked`.
    private func store(_ url: String, _ preview: LinkPreview?, noteId: String) -> Bool {
        do {
            return try db.pool.write { db in
                guard try Settings.value(.loadLinkPreviews, in: db),
                      try Bool.fetchOne(db, sql: "SELECT isLocked = 0 FROM note WHERE id = ?", arguments: [noteId]) == true
                else { return false }
                try db.execute(
                    sql: "INSERT OR REPLACE INTO link_preview (url, title, summary, image, fetched_at, status) VALUES (?, ?, ?, ?, ?, ?)",
                    arguments: [url, preview?.title, preview?.summary, preview?.image, Date.now, preview == nil ? "failed" : "ok"])
                return true
            }
        } catch {
            linkLogger.error("link preview not cached: \(error)")
            return false
        }
    }
}
