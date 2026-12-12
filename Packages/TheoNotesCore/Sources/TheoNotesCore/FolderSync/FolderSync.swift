// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// What a run did (or, for a dry run or a stopped run, would do).
public struct FolderSyncReport: Codable, Equatable, Sendable {
    public var filesCreated = 0
    public var filesUpdated = 0
    public var notesCreated = 0
    public var notesUpdated = 0
    /// Both sides changed: the file's text became a new note.
    public var conflicts = 0
    public var notesTrashed = 0
    public var filesTrashed = 0
    public var warnings: [String] = []
    /// Set when the run stopped before changing anything; run again allowing large changes to go ahead.
    public var needsConfirmation: String?
    public var dryRun = false

    public init() {}

    public var changes: Int { filesCreated + filesUpdated + notesCreated + notesUpdated + conflicts + notesTrashed + filesTrashed }
}

public enum FolderSyncError: Error, Equatable, LocalizedError {
    case notConfigured
    case folderMissing(String)
    case folderNotAllowed(String)
    case busy

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "No folder is chosen for folder sync"
        case let .folderMissing(path): "The sync folder is not there: \(path). Connect its disk, or choose the folder again."
        case let .folderNotAllowed(path): "This folder cannot be synced: \(path). Choose a folder of its own, outside the Theo Notes library and not your whole home folder."
        case .busy: "Another folder sync is running. Try again when it is done."
        }
    }
}

/// Two-way sync between the library and a folder of Markdown files (docs/roadmap/obsidian-folder-sync.md).
/// Each side is compared only with its own state from the last run, so a run right after a run changes
/// nothing; nothing is hard-deleted, a file is overwritten only while it holds the bytes the last run saw,
/// and when both sides changed both texts are kept.
public struct FolderSync: Sendable {
    /// Obsidian's trash folder: files of removed notes go here.
    public static let trashFolder = ".trash"
    /// A run that would go past one of these stops and asks (safety rule 5).
    static let maxNotesTrashed = 25, maxFilesTrashed = 25, maxNotesCreated = 200

    let store: NoteStore
    let folder: URL

    public init(store: NoteStore, folder: URL) {
        self.store = store
        self.folder = folder.standardizedFileURL
    }

    /// The configured folder of `store`'s library, enabled or not; nil without one.
    public static func configured(store: NoteStore) -> FolderSync? {
        FolderSyncConfig.load(store.paths).folder.map { FolderSync(store: store, folder: URL(fileURLWithPath: $0, isDirectory: true)) }
    }

    /// The report of the last run that changed or tried something, and when it ran.
    public func lastRun() -> (date: Date?, report: FolderSyncReport?) {
        let state = FolderSyncState.load(store.paths, folder: folder.path)
        return (state.lastRun, state.lastReport)
    }

    /// One run. `dryRun` plans and reports without changing anything.
    public func run(dryRun: Bool = false, allowingLargeChanges: Bool = false) throws -> FolderSyncReport {
        try validateFolder()
        guard let lock = try FolderSyncFiles.lock(store.paths) else { throw FolderSyncError.busy }
        defer { FolderSyncFiles.release(lock) }
        var state = FolderSyncState.load(store.paths, folder: folder.path)
        var run = Run(sync: self, state: state)
        var report = try run.plan()
        report.dryRun = dryRun
        if !allowingLargeChanges, let reason = run.largeChange() {
            report.needsConfirmation = reason
            return report
        }
        guard !dryRun else { return report }
        report = run.execute()
        state.entries = run.entries
        state.lastRun = Date()
        if report.changes > 0 || !report.warnings.isEmpty || state.lastReport == nil { state.lastReport = report }
        try state.save(store.paths)
        return report
    }

    private func validateFolder() throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw FolderSyncError.folderMissing(folder.path)
        }
        let target = folder.resolvingSymlinksInPath().pathComponents
        let library = store.paths.root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().pathComponents
        let overlaps = target.starts(with: library) || library.starts(with: target)
        guard !overlaps, target.count > 1, target != home else { throw FolderSyncError.folderNotAllowed(folder.path) }
    }
}

/// One file of the folder as read at the start of the run.
struct ScannedFile {
    var path: String
    var hash: String
    var id: String?
    var body: String
}

private struct Run {
    typealias Entry = FolderSyncState.Entry

    enum Action {
        case exportNew(Note)
        case writeFile(Note, Entry, ScannedFile?)
        case writeNote(Note, ScannedFile)
        case conflict(Note, ScannedFile)
        case record(Note, ScannedFile)
        case importNew(ScannedFile, origin: Note?)
        case trashNote(Note)
        case trashFile(id: String, ScannedFile?)
        case forget(String)
    }

    let sync: FolderSync
    var entries: [String: Entry]
    var actions: [Action] = []
    var warnings: [String] = []
    var titles: Set<String> = []
    var reservedNames: Set<String> = []
    var missingKnownFiles = 0

    init(sync: FolderSync, state: FolderSyncState) {
        self.sync = sync
        entries = state.entries
    }

    private var store: NoteStore { sync.store }
    private var root: URL { sync.folder }

    static func eligible(_ note: Note) -> Bool { note.location == .notes && !note.isLocked && note.deletedAt == nil }

    // MARK: Plan

    mutating func plan() throws -> FolderSyncReport {
        var notes: [String: Note] = [:]
        for location in [NoteLocation.notes, .archive, .trash] {
            for note in try store.allNotes(location: location) { notes[note.id] = note }
        }
        titles = Set(notes.values.filter(Self.eligible).map { TitleKey.make($0.title) })
        var files: [String: ScannedFile] = [:]
        var unreadable: Set<String> = []
        scan(into: &files, unreadable: &unreadable)
        var byId: [String: [String]] = [:]
        for path in files.keys.sorted() { if let id = files[path]!.id { byId[id, default: []].append(path) } }
        var claimed: Set<String> = []

        for (id, entry) in entries.sorted(by: { $0.key < $1.key }) {
            let note = notes[id].flatMap { Self.eligible($0) ? $0 : nil }
            var file: ScannedFile?
            if let at = files[entry.path], at.id == nil || at.id == id, !claimed.contains(entry.path) {
                file = at
            } else if let moved = byId[id]?.first(where: { !claimed.contains($0) && !Self.isKnown($0, in: entries, besides: id) }) {
                file = files[moved]
            }
            if let file { claimed.insert(file.path) }
            let unavailable = file == nil && (unreadable.contains(entry.path) || isPlaceholder(entry.path))
            if unavailable {
                claimed.insert(entry.path)
                if let note, FolderSyncFormat.hash(note.text) != entry.noteHash {
                    warnings.append("\(entry.path): not available (not downloaded or not readable), skipped")
                }
                continue
            }
            if file == nil { missingKnownFiles += 1 }
            let fileChanged = file.map { $0.hash != entry.fileHash } ?? false
            switch (note, file) {
            case let (note?, file?):
                let noteChanged = FolderSyncFormat.hash(note.text) != entry.noteHash
                switch (noteChanged, fileChanged) {
                case (false, false): if file.path != entry.path { actions.append(.record(note, file)) }
                case (false, true): actions.append(.writeNote(note, file))
                case (true, false): actions.append(.writeFile(note, entry, file))
                case (true, true): actions.append(sameText(note, file) ? .record(note, file) : .conflict(note, file))
                }
            case let (note?, nil):
                actions.append(FolderSyncFormat.hash(note.text) == entry.noteHash ? .trashNote(note) : .writeFile(note, entry, nil))
            case let (nil, file?):
                if !fileChanged {
                    actions.append(.trashFile(id: id, file))
                } else if notes[id]?.isLocked == true {
                    warnings.append("\(file.path): edited after its note was locked; left as it is, not imported")
                    actions.append(.forget(id))
                } else {
                    actions.append(.importNew(file, origin: notes[id]))
                }
            case (nil, nil):
                actions.append(.forget(id))
            }
        }

        var adopted: Set<String> = []
        for path in files.keys.sorted() where !claimed.contains(path) {
            let file = files[path]!
            if let id = file.id, let note = notes[id] {
                if note.isLocked {
                    warnings.append("\(path): belongs to a locked note, not imported")
                    continue
                }
                if Self.eligible(note), entries[id] == nil, adopted.insert(id).inserted {
                    actions.append(sameText(note, file) ? .record(note, file) : .conflict(note, file))
                    continue
                }
            }
            guard !file.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            actions.append(.importNew(file, origin: nil))
        }
        for path in unreadable where !claimed.contains(path) {
            warnings.append("\(path): not readable as UTF-8 text, skipped")
        }
        for note in notes.values.sorted(by: { $0.id < $1.id })
        where Self.eligible(note) && entries[note.id] == nil && !adopted.contains(note.id) {
            actions.append(.exportNew(note))
        }
        return counts()
    }

    private func sameText(_ note: Note, _ file: ScannedFile) -> Bool {
        FolderSyncFormat.noteText(body: file.body, id: note.id, titles: titles) == note.text
    }

    /// A path another entry still owns (so a file with a copied id there is not this entry's).
    private static func isKnown(_ path: String, in entries: [String: Entry], besides id: String) -> Bool {
        entries.contains { $0.key != id && $0.value.path == path }
    }

    private func counts() -> FolderSyncReport {
        var report = FolderSyncReport()
        for action in actions {
            switch action {
            case .exportNew: report.filesCreated += 1
            case .writeFile: report.filesUpdated += 1
            case .writeNote: report.notesUpdated += 1
            case .conflict: report.conflicts += 1
            case .importNew: report.notesCreated += 1
            case .trashNote: report.notesTrashed += 1
            case .trashFile: report.filesTrashed += 1
            case .record, .forget: break
            }
        }
        report.warnings = warnings
        return report
    }

    func largeChange() -> String? {
        let report = counts()
        if report.notesTrashed > 0, missingKnownFiles == entries.count {
            return "Every synced file is gone from the folder. If it was emptied on purpose, sync anyway to move \(report.notesTrashed) notes to the trash."
        }
        if report.notesTrashed > FolderSync.maxNotesTrashed {
            return "\(report.notesTrashed) files were deleted from the folder; their notes would move to the trash."
        }
        if report.filesTrashed > FolderSync.maxFilesTrashed {
            return "\(report.filesTrashed) files would move to the folder's .trash."
        }
        if report.notesCreated > FolderSync.maxNotesCreated {
            return "\(report.notesCreated) Markdown files would be imported as new notes, and each gets a theo-id line."
        }
        return nil
    }

    // MARK: Scan

    private func scan(into files: inout [String: ScannedFile], unreadable: inout Set<String>) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return }
        let base = root.resolvingSymlinksInPath().pathComponents
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true else { continue }
            let parts = url.resolvingSymlinksInPath().pathComponents
            guard parts.starts(with: base), parts.count > base.count else { continue }
            let path = parts.dropFirst(base.count).joined(separator: "/")
            if values.isDirectory == true {
                if path == FolderSyncFormat.attachmentsFolder || parts.count - base.count >= 32 { walker.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true, url.pathExtension.lowercased() == "md" else { continue }
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
                unreadable.insert(path)
                continue
            }
            let split = FolderSyncFormat.split(text)
            files[path] = ScannedFile(path: path, hash: FolderSyncFormat.hash(data), id: split.id, body: split.body)
        }
    }

    /// An iCloud Drive file that is not downloaded is `.<name>.icloud` beside where the file would be.
    private func isPlaceholder(_ path: String) -> Bool {
        let url = root.appendingPathComponent(path)
        let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
        return FileManager.default.fileExists(atPath: placeholder.path)
    }

    // MARK: Execute

    mutating func execute() -> FolderSyncReport {
        var report = FolderSyncReport()
        var created: [Note] = []
        for action in actions {
            do {
                switch action {
                case let .exportNew(note):
                    try exportNew(note)
                    report.filesCreated += 1
                case let .writeFile(note, entry, file):
                    if try writeFile(note, entry: entry, file: file) { report.filesUpdated += 1 }
                case let .writeNote(note, file):
                    if try writeNote(note, file: file) { report.notesUpdated += 1 }
                case let .conflict(note, file):
                    if let copy = try conflict(note, file: file) {
                        created.append(copy)
                        report.conflicts += 1
                    }
                case let .record(note, file):
                    entries[note.id] = Entry(path: file.path, fileHash: file.hash, noteHash: FolderSyncFormat.hash(note.text), title: note.title)
                case let .importNew(file, origin):
                    if let origin { entries[origin.id] = nil }
                    if try importNew(file, origin: origin) { report.notesCreated += 1 }
                case let .trashNote(note):
                    try store.trash([note.id])
                    moveAttachmentsToTrash(note.id)
                    entries[note.id] = nil
                    report.notesTrashed += 1
                case let .trashFile(id, file):
                    if try trashFile(id: id, file: file) { report.filesTrashed += 1 }
                case let .forget(id):
                    entries[id] = nil
                }
            } catch {
                warnings.append("\(Self.describe(action)): \(error.localizedDescription)")
            }
        }
        // The other side of a conflict is a new note: it gets its own file in the same run.
        for copy in created {
            do {
                try exportNew(copy)
                report.filesCreated += 1
            } catch {
                warnings.append("\(copy.title): \(error.localizedDescription)")
            }
        }
        report.warnings = warnings
        return report
    }

    private static func describe(_ action: Action) -> String {
        switch action {
        case let .exportNew(note), let .writeFile(note, _, _), let .trashNote(note): note.title
        case let .writeNote(_, file), let .conflict(_, file), let .record(_, file), let .importNew(file, _): file.path
        case let .trashFile(id, file): file?.path ?? id
        case let .forget(id): id
        }
    }

    private mutating func exportNew(_ note: Note) throws {
        let data = Data(FolderSyncFormat.fileText(noteText: note.text, id: note.id, titles: titles).utf8)
        let path = try allocate(in: "", title: note.title)
        try writeNewFile(path, data)
        copyAttachments(note)
        entries[note.id] = Entry(path: path, fileHash: FolderSyncFormat.hash(data), noteHash: FolderSyncFormat.hash(note.text), title: note.title)
    }

    /// The note changed: its file gets the new text (and a new name when the title changed). A file that
    /// changed since it was read is left for the next run, which sees a conflict.
    private mutating func writeFile(_ note: Note, entry: Entry, file: ScannedFile?) throws -> Bool {
        let data = Data(FolderSyncFormat.fileText(noteText: note.text, id: note.id, titles: titles).utf8)
        var path: String
        if let file {
            path = file.path
            guard try holds(path, file.hash) else { return skipChanged(path) }
            if ExportNaming.stem(forTitle: note.title) != ExportNaming.stem(forTitle: entry.title) {
                let renamed = try allocate(in: Self.directory(of: path), title: note.title)
                try FileManager.default.moveItem(at: url(path), to: url(renamed))
                path = renamed
            }
            try data.write(to: url(path), options: .atomic)
        } else {
            path = try allocate(in: Self.directory(of: entry.path), title: note.title)
            try writeNewFile(path, data)
        }
        copyAttachments(note)
        entries[note.id] = Entry(path: path, fileHash: FolderSyncFormat.hash(data), noteHash: FolderSyncFormat.hash(note.text), title: note.title)
        return true
    }

    /// The file changed: its text goes into the note at the revision read. Typing in the app meanwhile
    /// leaves it for the next run.
    private mutating func writeNote(_ note: Note, file: ScannedFile) throws -> Bool {
        let text = FolderSyncFormat.noteText(body: file.body, id: note.id, titles: titles)
        var updated = note
        if text != note.text {
            do {
                updated = try store.updateText(id: note.id, text: text, expectedRevision: note.revision)
            } catch StoreError.revisionConflict {
                return false
            }
        }
        let fileHash = try stamp(file, id: note.id) ?? file.hash
        entries[note.id] = Entry(path: file.path, fileHash: fileHash, noteHash: FolderSyncFormat.hash(updated.text), title: updated.title)
        return text != note.text
    }

    /// Both changed (or a file with the note's id the state did not know): equal texts are recorded;
    /// otherwise the file's text becomes a new note and the file gets the note's text. Returns the new note.
    private mutating func conflict(_ note: Note, file: ScannedFile) throws -> Note? {
        let fileVersion = FolderSyncFormat.noteText(body: file.body, id: note.id, titles: titles)
        let data = Data(FolderSyncFormat.fileText(noteText: note.text, id: note.id, titles: titles).utf8)
        if fileVersion == note.text {
            let fileHash = try stamp(file, id: note.id) ?? file.hash
            entries[note.id] = Entry(path: file.path, fileHash: fileHash, noteHash: FolderSyncFormat.hash(note.text), title: note.title)
            return nil
        }
        // The file's text is safe in the database before the file is replaced.
        let copy = try store.createConflictCopy(of: note.id, text: fileVersion)
        guard try holds(file.path, file.hash) else {
            warnings.append("\(file.path): changed while syncing; checked again next time")
            return copy
        }
        try data.write(to: url(file.path), options: .atomic)
        copyAttachments(note)
        entries[note.id] = Entry(path: file.path, fileHash: FolderSyncFormat.hash(data), noteHash: FolderSyncFormat.hash(note.text), title: note.title)
        return copy
    }

    /// A file no synced note owns becomes a new note, and its id is written into it. `origin` is the
    /// removed note it was the file of (its attachments come along).
    private mutating func importNew(_ file: ScannedFile, origin: Note?) throws -> Bool {
        let text = FolderSyncFormat.noteText(body: file.body, id: origin?.id, titles: titles)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        var note: Note
        if let origin, !origin.isLocked, origin.deletedAt == nil, try store.note(id: origin.id) != nil {
            note = try store.createConflictCopy(of: origin.id, text: text)
            if note.location != .notes {
                try store.restore([note.id])
                note = try store.note(id: note.id) ?? note
            }
        } else {
            note = try store.create(text: text)
        }
        let fileHash = try stamp(file, id: note.id) ?? file.hash
        entries[note.id] = Entry(path: file.path, fileHash: fileHash, noteHash: FolderSyncFormat.hash(note.text), title: note.title)
        return true
    }

    /// The note left Notes and its file did not change: the file goes to `.trash/`. A file changed
    /// meanwhile keeps its entry, so the next run makes it a new note.
    private mutating func trashFile(id: String, file: ScannedFile?) throws -> Bool {
        if let file {
            guard try holds(file.path, file.hash) else { return skipChanged(file.path) }
            try moveToTrash(file.path)
        }
        moveAttachmentsToTrash(id)
        entries[id] = nil
        return file != nil
    }

    // MARK: Files

    private func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    private static func directory(of path: String) -> String {
        path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : ""
    }

    /// Whether the file still has the bytes the run read (safety rule 2).
    private func holds(_ path: String, _ hash: String) throws -> Bool {
        guard let data = try? Data(contentsOf: url(path)) else { return false }
        return FolderSyncFormat.hash(data) == hash
    }

    private mutating func skipChanged(_ path: String) -> Bool {
        warnings.append("\(path): changed while syncing; checked again next time")
        return false
    }

    /// Writes the id into a file that lacks it (or holds another), keeping everything else; the new hash,
    /// or nil when the file changed meanwhile and was left alone.
    private func stamp(_ file: ScannedFile, id: String) throws -> String? {
        guard file.id != id else { return file.hash }
        let data = Data(FolderSyncFormat.join(body: file.body, id: id).utf8)
        guard try holds(file.path, file.hash) else { return nil }
        try data.write(to: url(file.path), options: .atomic)
        return FolderSyncFormat.hash(data)
    }

    /// `<title>.md`, `<title> 2.md`, … in `directory`: a name no file has and this run has not handed out.
    private mutating func allocate(in directory: String, title: String) throws -> String {
        let stem = ExportNaming.stem(forTitle: title)
        let prefix = directory.isEmpty ? "" : directory + "/"
        for n in 1...10_000 {
            let path = prefix + (n == 1 ? stem : "\(stem) \(n)") + ".md"
            let key = CanonicalKey.make(path)
            if !reservedNames.contains(key), !FileManager.default.fileExists(atPath: url(path).path),
               !isPlaceholder(path) {
                reservedNames.insert(key)
                return path
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private func writeNewFile(_ path: String, _ data: Data) throws {
        try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url(path), options: .withoutOverwriting)
    }

    /// Copies the note's attachments the folder does not have yet into `Attachments/<id>/`. A file there
    /// is never replaced.
    private func copyAttachments(_ note: Note) {
        let attachments = AttachmentStore(paths: store.paths, database: store.db)
        let target = url(FolderSyncFormat.attachmentsFolder).appendingPathComponent(note.id, isDirectory: true)
        for name in Set(NoteParser.attachmentOccurrences(in: note.text).map(\.filename)) {
            let destination = target.appendingPathComponent(name)
            guard !FileManager.default.fileExists(atPath: destination.path),
                  let source = attachments.url(for: name, noteId: note.id),
                  FileManager.default.fileExists(atPath: source.path) else { continue }
            try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: source, to: destination)
        }
    }

    private func moveAttachmentsToTrash(_ id: String) {
        let path = FolderSyncFormat.attachmentsFolder + "/" + id
        guard FileManager.default.fileExists(atPath: url(path).path) else { return }
        try? moveToTrash(path, name: FolderSyncFormat.attachmentsFolder + " " + id)
    }

    /// Moves into `.trash/` under the first free name (`name`, `name 2`, …). Never deletes.
    private func moveToTrash(_ path: String, name: String? = nil) throws {
        let trash = root.appendingPathComponent(FolderSync.trashFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let name = name ?? url(path).lastPathComponent
        for candidate in AttachmentFiles.uniqueCandidates(name).prefix(10_000) {
            let destination = trash.appendingPathComponent(candidate)
            guard !FileManager.default.fileExists(atPath: destination.path) else { continue }
            try FileManager.default.moveItem(at: url(path), to: destination)
            return
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
