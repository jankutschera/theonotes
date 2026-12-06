// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import TheoNotesCore

/// Share ▸ <format> for one note: the note is exported with its attachments into a temporary
/// folder and the files go to the system's share targets. A locked note is never shared (the
/// export leaves it out).
@MainActor
enum ShareNote {
    static let menuTitle = "Share"

    /// Exports are plain copies of note text, so none outlives the next launch or an older share.
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent("TheoNotesShare", isDirectory: true)
    /// A share target may still be reading the files of the share before.
    static let keptFor: TimeInterval = 3600

    static func removeCopies(in root: URL = root, olderThan age: TimeInterval = 0, now: Date = .now) {
        let fm = FileManager.default
        for folder in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            let made = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if now.timeIntervalSince(made) >= age { try? fm.removeItem(at: folder) }
        }
    }

    static func settings(format: ExportFormat, keepTags: Bool) -> ExportSettings {
        // One self-contained HTML file travels better than a file beside a folder.
        ExportSettings(format: format, keepTags: keepTags, htmlEmbedImages: true, includeAttachments: true)
    }

    /// The files to hand to the share targets: the exported files (file packages such as TextBundle
    /// whole), or one zip when the note's attachments sit in a folder the document links to.
    /// Empty when nothing was exported.
    static func items(
        noteId: String, format: ExportFormat, keepTags: Bool, environment: AppEnvironment, root: URL = root
    ) async throws -> [URL] {
        removeCopies(in: root, olderThan: keptFor)
        // What was typed is part of what is shared.
        environment.flushAll()
        let plan = ExportPlan.selection(try environment.store.exportCandidates(ids: [noteId]))
        guard !plan.items.isEmpty else { return [] }
        let copy = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = copy.appendingPathComponent("export", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let report = await ExportJob(environment: environment, renderer: environment.renderer).run(
            plan, settings: settings(format: format, keepTags: keepTags), destination: folder,
            progress: { _, _ in }, isCancelled: { Task.isCancelled })
        guard report.exported > 0 else {
            try? FileManager.default.removeItem(at: copy)
            return []
        }
        return try await Task.detached { try shareable(folder) }.value
    }

    /// Share targets take files, not a hierarchy, so a folder of attachments travels with its
    /// document in one archive, which keeps the document's links working.
    nonisolated static func shareable(_ folder: URL) throws -> [URL] {
        let fm = FileManager.default
        let entries = try fm.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        func isAttachmentFolder(_ url: URL) -> Bool {
            (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                && !["textbundle", "rtfd"].contains(url.pathExtension.lowercased())
        }
        guard entries.contains(where: isAttachmentFolder),
              let document = entries.first(where: { !isAttachmentFolder($0) }) else { return entries }
        // The archive's top folder and file carry the document's name.
        let name = document.deletingPathExtension().lastPathComponent
        let copy = folder.deletingLastPathComponent()
        let named = copy.appendingPathComponent("zip", isDirectory: true).appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: named.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: folder, to: named)
        defer { try? fm.removeItem(at: named.deletingLastPathComponent()) }
        let archive = copy.appendingPathComponent(name + ".zip")
        var coordination: NSError?
        var failure: Error?
        // `.forUploading` is the system's way to zip a folder; its file lives only inside the block.
        NSFileCoordinator().coordinate(readingItemAt: named, options: .forUploading, error: &coordination) { zipped in
            do { try fm.copyItem(at: zipped, to: archive) } catch { failure = error }
        }
        if let error = coordination ?? failure { throw error }
        return [archive]
    }

    /// The note may have been locked or removed while its export ran: its plain copy is then
    /// deleted instead of offered.
    static func offerable(_ urls: [URL], noteId: String, environment: AppEnvironment) -> [URL] {
        if let note = (try? environment.store.note(id: noteId)) ?? nil, !note.isLocked { return urls }
        for url in urls { try? FileManager.default.removeItem(at: url) }
        return []
    }

    private static var running: Task<Void, Never>?
    private static var picker: NSSharingServicePicker?

    /// Shows the system's share targets (a test's own presenter, never the picker).
    static var present: @MainActor ([URL], NSWindow?) -> Void = { urls, window in
        guard let view = window?.contentView else { return NSSound.beep() }
        let picker = NSSharingServicePicker(items: urls)
        ShareNote.picker = picker
        // Under the toolbar's trailing end, where the ⋯ button is.
        let top = view.isFlipped ? view.bounds.minY : view.bounds.maxY - 1
        picker.show(relativeTo: NSRect(x: view.bounds.maxX - 40, y: top, width: 1, height: 1), of: view, preferredEdge: .minY)
    }

    /// Exports and shows the share targets over `window`; a newer share replaces one still rendering.
    @discardableResult
    static func start(
        noteId: String, format: ExportFormat, keepTags: Bool, environment: AppEnvironment, window: NSWindow?,
        root: URL = root, failed: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        running?.cancel()
        let generation = environment.appLock.generation
        let task = Task { @MainActor [weak window] in
            let urls: [URL]
            do {
                urls = try await items(
                    noteId: noteId, format: format, keepTags: keepTags, environment: environment, root: root)
            } catch {
                appLogger.error("share export failed: \(error)")
                urls = []
            }
            // App Lock engaged meanwhile: nothing is offered.
            guard !Task.isCancelled, environment.appLock.isCurrent(generation) else { return }
            let offered = offerable(urls, noteId: noteId, environment: environment)
            if offered.isEmpty { failed() } else { present(offered, window) }
        }
        running = task
        return task
    }
}
