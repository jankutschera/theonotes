// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppIntents
import CoreSpotlight
import Foundation
import TheoNotesCore
import UniformTypeIdentifiers

/// The Mac's Shortcuts and Siri actions. Type names match the iPhone app's, so a synced shortcut finds them.
@MainActor enum MacShortcutRuntime {
    /// Replaced by tests, which have no launched app.
    static var app: () -> AppModel? = { AppDelegate.live?.app }

    static func requireService() throws -> MacShortcutService {
        guard let app = app() else { throw MacShortcutService.Failure.accessDenied }
        return MacShortcutService(app: app)
    }
}

struct ShortcutNote: AppEntity, IndexedEntity, Sendable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Note"
    static let defaultQuery = ShortcutNoteQuery()
    let id: String
    let title: String

    init(_ note: Note) { self.init(id: note.id, title: note.title) }
    init(id: String, title: String) { self.id = id; self.title = title }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title.isEmpty ? "Untitled Note" : title)")
    }
}

struct ShortcutNoteQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [String]) async throws -> [ShortcutNote] {
        guard let service = try? MacShortcutRuntime.requireService() else { return [] }
        // Resolve saved identifiers against current privacy/deletion state, never cached titles.
        return identifiers.prefix(100).compactMap { (try? service.note(id: $0)).map(ShortcutNote.init) }
    }

    @MainActor func suggestedEntities() async throws -> [ShortcutNote] {
        (try? MacShortcutRuntime.requireService().find(query: "").map(ShortcutNote.init)) ?? []
    }

    @MainActor func entities(matching string: String) async throws -> [ShortcutNote] {
        try MacShortcutRuntime.requireService().find(query: string).map(ShortcutNote.init)
    }
}

struct CreateShortcutNote: AppIntent {
    static let title: LocalizedStringResource = "Create Note"
    static let description = IntentDescription("Save text as a new Theo Notes note and return the note for use in other actions. Protected notes are not exposed.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true)) var text: String
    @Parameter(title: "Title") var noteTitle: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Create a note with \(\.$text)") { \.$noteTitle }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<ShortcutNote> {
        let note = try MacShortcutRuntime.requireService().create(text: text, title: noteTitle)
        return .result(value: ShortcutNote(note))
    }
}

struct AppendToShortcutNote: AppIntent {
    static let title: LocalizedStringResource = "Append Text to Note"
    static let description = IntentDescription("Append exact text to an editable Theo Notes note. Include a line break in the text if needed.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true)) var text: String
    @Parameter(title: "Note") var note: ShortcutNote

    static var parameterSummary: some ParameterSummary { Summary("Append \(\.$text) to \(\.$note)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<ShortcutNote> {
        let updated = try MacShortcutRuntime.requireService().append(text: text, to: note.id)
        return .result(value: ShortcutNote(updated))
    }
}

struct FindShortcutNotes: AppIntent {
    static let title: LocalizedStringResource = "Find Notes"
    static let description = IntentDescription("Find up to 50 unprotected notes using Theo Notes search, including tags and search operators. Searches Notes and Archive across workspaces.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Search") var query: String
    static var parameterSummary: some ParameterSummary { Summary("Find notes matching \(\.$query)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[ShortcutNote]> {
        let notes = try MacShortcutRuntime.requireService().find(query: query, limit: 50)
        return .result(value: notes.map(ShortcutNote.init))
    }
}

struct ReadShortcutNote: AppIntent {
    static let title: LocalizedStringResource = "Get Note Markdown"
    static let description = IntentDescription("Return the exact Markdown text of an unprotected note for the next shortcut action.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Note") var note: ShortcutNote
    static var parameterSummary: some ParameterSummary { Summary("Get Markdown from \(\.$note)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let current = try MacShortcutRuntime.requireService().note(id: note.id)
        return .result(value: current.text)
    }
}

struct OpenShortcutNote: AppIntent {
    static let title: LocalizedStringResource = "Open Note"
    static let description = IntentDescription("Open an unprotected note in Theo Notes.")
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Note") var note: ShortcutNote
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$note)") }

    @MainActor func perform() async throws -> some IntentResult {
        try MacShortcutRuntime.requireService().open(id: note.id)
        return .result()
    }
}

struct OpenTheoNotesShortcut: AppIntent {
    static let title: LocalizedStringResource = "Open Theo Notes"
    static let description = IntentDescription("Open your Theo Notes library.")
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        try MacShortcutRuntime.requireService().showApp()
        return .result()
    }
}

struct TrashShortcutNote: AppIntent {
    static let title: LocalizedStringResource = "Trash Note"
    static let description = IntentDescription("Move an unprotected note to the Trash.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Note") var note: ShortcutNote
    static var parameterSummary: some ParameterSummary { Summary("Move \(\.$note) to the Trash") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<ShortcutNote> {
        let changed = try MacShortcutRuntime.requireService().trash(id: note.id)
        return .result(value: ShortcutNote(changed))
    }
}

struct ArchiveShortcutNote: AppIntent {
    static let title: LocalizedStringResource = "Archive Note"
    static let description = IntentDescription("Move an unprotected note to the Archive.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Note") var note: ShortcutNote
    static var parameterSummary: some ParameterSummary { Summary("Archive \(\.$note)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<ShortcutNote> {
        let changed = try MacShortcutRuntime.requireService().archive(id: note.id)
        return .result(value: ShortcutNote(changed))
    }
}

struct PinShortcutNote: AppIntent {
    static let title: LocalizedStringResource = "Pin Note"
    static let description = IntentDescription("Pin an unprotected note to the top of the note list, or unpin it.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Note") var note: ShortcutNote
    @Parameter(title: "Pinned", default: true) var pinned: Bool
    static var parameterSummary: some ParameterSummary { Summary("Set pinned of \(\.$note) to \(\.$pinned)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<ShortcutNote> {
        let changed = try MacShortcutRuntime.requireService().setPinned(pinned, id: note.id)
        return .result(value: ShortcutNote(changed))
    }
}

struct AddTagsToShortcutNote: AppIntent {
    static let title: LocalizedStringResource = "Add Tags to Note"
    static let description = IntentDescription("Add tags to an editable note. Tags the note already has are left as they are.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Tags") var tags: [String]
    @Parameter(title: "Note") var note: ShortcutNote
    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$tags) to \(\.$note)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<ShortcutNote> {
        let changed = try MacShortcutRuntime.requireService().addTags(tags, to: note.id)
        return .result(value: ShortcutNote(changed))
    }
}

struct AppendFileToShortcutNote: AppIntent {
    static let title: LocalizedStringResource = "Append File to Note"
    static let description = IntentDescription("Attach a file to an editable note and add its link at the end.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "File", supportedContentTypes: [.item], inputConnectionBehavior: .connectToPreviousIntentResult) var file: IntentFile
    @Parameter(title: "Note") var note: ShortcutNote
    static var parameterSummary: some ParameterSummary { Summary("Append \(\.$file) to \(\.$note)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<ShortcutNote> {
        let data = file.data
        let changed = try MacShortcutRuntime.requireService().appendFile(data: data, filename: file.filename, to: note.id)
        return .result(value: ShortcutNote(changed))
    }
}

struct OpenShortcutTag: AppIntent {
    static let title: LocalizedStringResource = "Open Tag"
    static let description = IntentDescription("Show the notes of a tag in Theo Notes.")
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Tag") var tag: String
    static var parameterSummary: some ParameterSummary { Summary("Open the tag \(\.$tag)") }

    @MainActor func perform() async throws -> some IntentResult {
        try MacShortcutRuntime.requireService().openTag(tag)
        return .result()
    }
}

struct OpenShortcutWorkspace: AppIntent {
    static let title: LocalizedStringResource = "Open Workspace"
    static let description = IntentDescription("Narrow Theo Notes to one tag and its subtags.")
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Tag") var tag: String
    static var parameterSummary: some ParameterSummary { Summary("Open the workspace \(\.$tag)") }

    @MainActor func perform() async throws -> some IntentResult {
        try MacShortcutRuntime.requireService().openWorkspace(tag)
        return .result()
    }
}

struct CloseShortcutWorkspace: AppIntent {
    static let title: LocalizedStringResource = "Close Workspace"
    static let description = IntentDescription("Show the whole library again.")
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    static var parameterSummary: some ParameterSummary { Summary("Close the workspace") }

    @MainActor func perform() async throws -> some IntentResult {
        try MacShortcutRuntime.requireService().closeWorkspace()
        return .result()
    }
}

struct LastViewedShortcutNote: AppIntent {
    static let title: LocalizedStringResource = "Get Last Viewed Note"
    static let description = IntentDescription("Return the unprotected note you viewed most recently on this device.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    static var parameterSummary: some ParameterSummary { Summary("Get the last viewed note") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<ShortcutNote> {
        return .result(value: ShortcutNote(try MacShortcutRuntime.requireService().lastViewedNote()))
    }
}

struct ExportShortcutNote: AppIntent {
    static let title: LocalizedStringResource = "Export Note"
    static let description = IntentDescription("Return an unprotected note as a Markdown, HTML, PDF, rich text or plain text file.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Note") var note: ShortcutNote
    @Parameter(title: "Format", default: .markdown) var format: ShortcutExportFormat
    static var parameterSummary: some ParameterSummary { Summary("Export \(\.$note) as \(\.$format)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let file = try await MacShortcutRuntime.requireService().export(id: note.id, format: format.format)
        return .result(value: IntentFile(data: file.data, filename: file.filename, type: format.type))
    }
}

struct BackUpShortcutLibrary: AppIntent {
    static let title: LocalizedStringResource = "Back Up Library"
    static let description = IntentDescription("Make a backup of the whole library and return it as a file.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    static var parameterSummary: some ParameterSummary { Summary("Back up the library") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let file = try await MacShortcutRuntime.requireService().backup()
        return .result(value: IntentFile(data: file.data, filename: file.filename))
    }
}

enum ShortcutExportFormat: String, CaseIterable, AppEnum {
    case markdown, html, pdf, rtf, plainText
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Export Format")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .markdown: "Markdown", .html: "HTML", .pdf: "PDF", .rtf: "Rich Text", .plainText: "Plain Text",
    ]
    var format: ExportFormat {
        switch self {
        case .markdown: .markdown
        case .html: .html
        case .pdf: .pdf
        case .rtf: .rtf
        case .plainText: .plainText
        }
    }
    var type: UTType {
        switch self {
        case .markdown: UTType("net.daringfireball.markdown") ?? .plainText
        case .html: .html
        case .pdf: .pdf
        case .rtf: .rtf
        case .plainText: .plainText
        }
    }
}

struct TheoNotesMacShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CreateShortcutNote(), phrases: ["Create a note in \(.applicationName)"],
                    shortTitle: "New Note", systemImageName: "square.and.pencil")
        AppShortcut(intent: FindShortcutNotes(), phrases: ["Find notes in \(.applicationName)"],
                    shortTitle: "Find Notes", systemImageName: "magnifyingglass")
        AppShortcut(intent: OpenShortcutNote(), phrases: ["Open a note in \(.applicationName)"],
                    shortTitle: "Open Note", systemImageName: "doc.text")
        AppShortcut(intent: AppendToShortcutNote(), phrases: ["Append to a note in \(.applicationName)"],
                    shortTitle: "Append to Note", systemImageName: "text.append")
        AppShortcut(intent: PinShortcutNote(), phrases: ["Pin a note in \(.applicationName)"],
                    shortTitle: "Pin Note", systemImageName: "pin")
        AppShortcut(intent: OpenTheoNotesShortcut(), phrases: ["Open \(.applicationName)"],
                    shortTitle: "Open Theo Notes", systemImageName: "note.text")
    }
}
