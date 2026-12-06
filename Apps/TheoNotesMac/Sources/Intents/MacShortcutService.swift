// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import TheoNotesAutomation
import TheoNotesCore
import UniformTypeIdentifiers

/// What the Mac's Shortcuts actions do. They use the running app's library, never a second store, and the
/// commands of the CLI. A locked app reads, changes and shows nothing.
@MainActor
struct MacShortcutService {
    enum Failure: LocalizedError, Equatable {
        case accessDenied, exportFailed, notShown
        var errorDescription: String? {
            switch self {
            case .accessDenied: "Open and unlock Theo Notes before running this shortcut."
            case .exportFailed: "The note could not be exported."
            case .notShown: "Theo Notes could not show this yet. Try again."
            }
        }
    }

    let app: AppModel
    private var environment: AppEnvironment { app.environment }

    func note(id: String) throws -> Note { try prepare().note(id: id) }
    func find(query: String, limit: Int = 50) throws -> [Note] { try prepare().find(query: query, limit: limit) }
    func lastViewedNote() throws -> Note { try prepare().lastViewedNote() }
    func create(text: String, title: String?) throws -> Note { try prepare().create(text: text, title: title) }
    func append(text: String, to id: String) throws -> Note { try prepare().append(text: text, to: id) }
    func appendFile(data: Data, filename: String, to id: String) throws -> Note {
        try prepare().appendFile(data: data, filename: filename, to: id)
    }
    func addTags(_ tags: [String], to id: String) throws -> Note { try prepare().addTags(tags, to: id) }
    func trash(id: String) throws -> Note { try prepare().trash(id: id) }
    func archive(id: String) throws -> Note { try prepare().archive(id: id) }
    func setPinned(_ pinned: Bool, id: String) throws -> Note { try prepare().setPinned(pinned, id: id) }

    func open(id: String) throws {
        let note = try prepare().note(id: id)
        guard app.openNote(OpenNoteRequest(noteId: note.id)) else { throw Failure.notShown }
    }

    func openTag(_ tag: String) throws {
        let path = try prepare().tagPath(tag)
        XCallbackUIRouter(app: app).perform(.select(.tag(path), search: nil, showWindow: true))
    }

    func openWorkspace(_ tag: String) throws {
        let path = try prepare().tagPath(tag)
        XCallbackUIRouter(app: app).perform(.openWorkspace(path))
    }

    func closeWorkspace() throws {
        _ = try prepare()
        XCallbackUIRouter(app: app).perform(.closeWorkspace)
    }

    func showApp() throws {
        _ = try prepare()
        app.showMainWindowFromAnywhere()
    }

    /// One note as a single file in `format`, without its attachment files; HTML carries its images.
    func export(id: String, format: ExportFormat) async throws -> (data: Data, filename: String) {
        let note = try prepare().note(id: id)
        let generation = environment.appLock.generation
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TheoNotesShortcut-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let plan = ExportPlan.selection(try environment.store.exportCandidates(ids: [note.id]))
        let settings = ExportSettings(
            format: format, keepTags: app.settings.snapshot.keepTagsOnExport, htmlEmbedImages: true, includeAttachments: false)
        let report = await ExportJob(environment: environment, renderer: environment.renderer).run(
            plan, settings: settings, destination: folder, progress: { _, _ in }, isCancelled: { Task.isCancelled })
        // The note may have been locked, or the app, while the export ran.
        try requireAccess(generation)
        _ = try prepare().note(id: note.id)
        let files = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
        guard report.exported == 1, let file = files.first(where: { $0.pathExtension == format.fileExtension }) else {
            throw Failure.exportFailed
        }
        return (try Data(contentsOf: file), file.lastPathComponent)
    }

    /// A fresh, verified backup of the library under its export name.
    func backup() async throws -> (data: Data, filename: String) {
        _ = try prepare()
        let generation = environment.appLock.generation
        let archive = try await environment.makeBackup()
        try requireAccess(generation)
        return (try Data(contentsOf: archive, options: .mappedIfSafe), BackupModel.defaultFileName(.now))
    }

    private func requireAccess(_ generation: Int) throws {
        guard environment.appLock.isCurrent(generation) else { throw Failure.accessDenied }
    }

    private func prepare() throws -> IntentLibrary {
        guard !app.isLocked, !environment.editsFrozen else { throw Failure.accessDenied }
        // What was typed a moment ago is in the store before an action reads or changes the note.
        environment.flushAll()
        return IntentLibrary(library: AutomationLibrary(
            paths: environment.paths, database: environment.database, store: environment.store))
    }
}
