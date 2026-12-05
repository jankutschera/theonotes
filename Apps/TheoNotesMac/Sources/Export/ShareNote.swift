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

    /// The files to hand to the share targets: loose files one by one (a note's attachments sit in
    /// a folder beside it), file packages (TextBundle, RTFD) whole. Empty when nothing was exported.
    static func items(
        noteId: String, format: ExportFormat, keepTags: Bool, environment: AppEnvironment, root: URL = root
    ) async throws -> [URL] {
        removeCopies(in: root, olderThan: keptFor)
        // What was typed is part of what is shared.
        environment.flushAll()
        let plan = ExportPlan.selection(try environment.store.exportCandidates(ids: [noteId]))
        guard !plan.items.isEmpty else { return [] }
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let report = await ExportJob(environment: environment, renderer: environment.renderer).run(
            plan, settings: settings(format: format, keepTags: keepTags), destination: folder,
            progress: { _, _ in }, isCancelled: { Task.isCancelled })
        guard report.exported > 0 else {
            try? FileManager.default.removeItem(at: folder)
            return []
        }
        return files(in: folder)
    }

    static func files(in folder: URL) -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        return entries.sorted { $0.lastPathComponent < $1.lastPathComponent }.flatMap { url -> [URL] in
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            return isFolder && !["textbundle", "rtfd"].contains(url.pathExtension.lowercased()) ? files(in: url) : [url]
        }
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
            if urls.isEmpty { failed() } else { present(urls, window) }
        }
        running = task
        return task
    }
}
