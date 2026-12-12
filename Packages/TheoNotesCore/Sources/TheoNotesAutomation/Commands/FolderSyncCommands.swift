// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import TheoNotesCore

/// `sync-folder status` and `sync-folder run` (docs/roadmap/obsidian-folder-sync.md). The folder and the
/// on/off switch are set in the app.
enum FolderSyncCommands {
    static let handlers: [[String]: CommandHandler] = [
        ["sync-folder", "status"]: status,
        ["sync-folder", "run"]: run,
    ]

    static let fields = [
        "enabled", "folder", "lastRun", "filesCreated", "filesUpdated", "notesCreated", "notesUpdated", "conflicts",
        "notesTrashed", "filesTrashed", "deferred", "needsConfirmation", "warnings",
    ]

    private static func status(_ parsed: ParsedCommand, _ env: CommandEnvironment) throws(AutomationError) {
        let selected = try NoteFields.parse(parsed.fieldsArgument, spec: parsed.spec)
        let library = try env.library()
        let config = FolderSyncConfig.load(library.paths)
        guard let sync = FolderSync.configured(store: library.store) else {
            return write(selected, config: config, lastRun: nil, report: FolderSyncReport(), parsed: parsed, env: env)
        }
        let report = try perform { try sync.run(dryRun: true) }
        write(selected, config: config, lastRun: sync.lastRun().date, report: report, parsed: parsed, env: env)
    }

    private static func run(_ parsed: ParsedCommand, _ env: CommandEnvironment) throws(AutomationError) {
        let selected = try NoteFields.parse(parsed.fieldsArgument, spec: parsed.spec)
        let library = try env.library()
        let config = FolderSyncConfig.load(library.paths)
        guard config.enabled, let sync = FolderSync.configured(store: library.store) else {
            throw AutomationError(code: .notFound, message: "Folder sync is off. Turn it on in the app: Settings > Folder Sync")
        }
        let report = try perform { try sync.run(allowingLargeChanges: parsed.flag("--yes")) }
        if let reason = report.needsConfirmation {
            throw AutomationError(code: .usage, message: reason + " Run again with --yes to go ahead with it.")
        }
        write(selected, config: config, lastRun: sync.lastRun().date, report: report, parsed: parsed, env: env)
    }

    private static func perform(_ body: () throws -> FolderSyncReport) throws(AutomationError) -> FolderSyncReport {
        do {
            return try body()
        } catch FolderSyncError.busy {
            throw AutomationError(code: .busy, message: FolderSyncError.busy.localizedDescription)
        } catch {
            throw AutomationError(code: .notFound, message: error.localizedDescription)
        }
    }

    private static func write(
        _ selected: [String], config: FolderSyncConfig, lastRun: Date?, report: FolderSyncReport,
        parsed: ParsedCommand, env: CommandEnvironment
    ) {
        let row = selected.map { field -> FieldValue in
            switch field {
            case "enabled": .flag(config.enabled)
            case "folder": config.folder.map(FieldValue.string) ?? .null
            case "lastRun": lastRun.map { .string(ISO8601DateFormatter().string(from: $0)) } ?? .null
            case "filesCreated": .int(report.filesCreated)
            case "filesUpdated": .int(report.filesUpdated)
            case "notesCreated": .int(report.notesCreated)
            case "notesUpdated": .int(report.notesUpdated)
            case "conflicts": .int(report.conflicts)
            case "notesTrashed": .int(report.notesTrashed)
            case "filesTrashed": .int(report.filesTrashed)
            case "deferred": .int(report.deferred)
            case "needsConfirmation": report.needsConfirmation.map(FieldValue.string) ?? .null
            default: .list(report.warnings)
            }
        }
        switch parsed.format {
        case .json: env.io.write(Data((RecordWriter.jsonObject(Array(zip(selected, row))).serialized(sortedKeys: false) + "\n").utf8))
        case .csv: env.io.write(Data(RecordWriter.csv(header: selected, [row]).utf8))
        case .tsv: env.io.write(Data(RecordWriter.tsv([row]).utf8))
        }
    }
}
