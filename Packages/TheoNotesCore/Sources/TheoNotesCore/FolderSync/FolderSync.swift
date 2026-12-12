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
    /// Set when the run held back a large change (the rest was synced); run again allowing large changes
    /// to go ahead with it.
    public var needsConfirmation: String?
    /// Files that changed seconds ago or while being read: left for a run a moment later.
    public var deferred = 0
    public var dryRun = false

    public init() {}

    public var changes: Int { filesCreated + filesUpdated + notesCreated + notesUpdated + conflicts + notesTrashed + filesTrashed }
}

public enum FolderSyncError: Error, Equatable, LocalizedError {
    case notConfigured
    case folderMissing(String)
    case folderNotAllowed(String)
    case folderUnreadable(String)
    case otherOwner(String)
    case busy

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "No folder is chosen for folder sync"
        case let .folderMissing(path): "The sync folder is not there: \(path). Connect its disk, or choose the folder again."
        case let .folderNotAllowed(path): "This folder cannot be synced: \(path). Choose a folder of its own, such as an Obsidian vault, not the Theo Notes library and not a whole home, Documents, Desktop, Downloads, iCloud Drive or disk folder."
        case let .folderUnreadable(path): "The sync folder cannot be read: \(path). Nothing was changed. Give Theo Notes access to it (System Settings > Privacy & Security > Files and Folders), or choose the folder again."
        case let .otherOwner(path): "Another Mac or library already syncs this folder: \(path). Nothing was changed. Turn folder sync off there, or delete the hidden file .theo-sync.json in the folder to sync it from here."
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
    /// Marks the folder as synced by one library on one Mac (hidden, so Obsidian and the scan skip it).
    static let markerName = ".theo-sync.json"
    /// A run that would go past one of these holds that part back and asks (safety rule 5).
    static let maxNotesTrashed = 25, maxFilesTrashed = 25, maxNotesCreated = 200

    let store: NoteStore
    let folder: URL
    /// A changed file modified less than this many seconds ago may still be being written: it waits.
    let settle: TimeInterval

    public init(store: NoteStore, folder: URL, settle: TimeInterval = 2) {
        self.store = store
        self.folder = folder.standardizedFileURL
        self.settle = settle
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

    /// One run. `dryRun` plans and reports without changing anything. A large change is held back and
    /// the rest is synced; `allowingLargeChanges` goes ahead with it only when it is no larger than what
    /// the last run that held it back reported (what the person saw and confirmed).
    public func run(dryRun: Bool = false, allowingLargeChanges: Bool = false) throws -> FolderSyncReport {
        try validateFolder()
        guard let lock = try FolderSyncFiles.lock(store.paths) else { throw FolderSyncError.busy }
        defer { FolderSyncFiles.release(lock) }
        try checkOwner(claim: !dryRun)
        var state = FolderSyncState.load(store.paths, folder: folder.path)
        var run = Run(sync: self, state: state)
        var report = try run.plan()
        report.dryRun = dryRun
        let held = run.largeChange()
        if dryRun {
            if !allowingLargeChanges { report.needsConfirmation = held.map { $0.reason + " A run holds this back and syncs everything else." } }
            return report
        }
        var hold: Set<Run.Kind> = []
        if let held {
            let confirmed = allowingLargeChanges && state.held.map { held.counts.isWithin($0) } == true
            if !confirmed { hold = held.kinds }
        }
        report = run.execute(holding: hold)
        state.entries = run.entries
        state.lastRun = Date()
        state.held = hold.isEmpty ? nil : held?.counts
        report.needsConfirmation = hold.isEmpty ? nil : held.map { $0.reason + " This was held back; everything else was synced." }
        if report.changes > 0 || !report.warnings.isEmpty || report.needsConfirmation != nil || state.lastReport == nil {
            state.lastReport = report
        }
        try state.save(store.paths)
        return report
    }

    /// Removes this library's mark from the folder, so another Mac or library may sync it. Called when
    /// folder sync is turned off.
    public func releaseFolder() {
        let marker = folder.appendingPathComponent(Self.markerName)
        guard let owner = try? FolderSyncFiles.owner(store.paths),
              let data = try? Data(contentsOf: marker),
              (try? JSONDecoder().decode(FolderSyncMarker.self, from: data))?.owner == owner else { return }
        try? FileManager.default.removeItem(at: marker)
    }

    /// Whether a change at `relativePath` inside the folder (as a file watcher reports it) can matter to a
    /// run: Markdown files and folders (also `2026.12/`), not other files (`isFile`: a regular file is
    /// there now), hidden items (`.obsidian`, `.trash`) or the attachments folder.
    public static func watches(_ relativePath: String, isFile: Bool) -> Bool {
        let parts = relativePath.split(separator: "/")
        guard let last = parts.last else { return true }
        if parts.contains(where: { $0.hasPrefix(".") }) || parts.first == Substring(FolderSyncFormat.attachmentsFolder) { return false }
        let ext = (String(last) as NSString).pathExtension.lowercased()
        return ext.isEmpty || ext == "md" || !isFile
    }

    /// One folder, one library on one Mac (safety rule 8): a marker of another owner stops the run.
    private func checkOwner(claim: Bool) throws {
        let owner = try FolderSyncFiles.owner(store.paths)
        let marker = folder.appendingPathComponent(Self.markerName)
        let placeholder = folder.appendingPathComponent("." + Self.markerName + ".icloud")
        if let data = try? Data(contentsOf: marker) {
            guard (try? JSONDecoder().decode(FolderSyncMarker.self, from: data))?.owner == owner else {
                throw FolderSyncError.otherOwner(folder.path)
            }
        } else if FileManager.default.fileExists(atPath: marker.path) || FileManager.default.fileExists(atPath: placeholder.path) {
            throw FolderSyncError.otherOwner(folder.path)
        } else if claim {
            try JSONEncoder().encode(FolderSyncMarker(owner: owner)).write(to: marker, options: .withoutOverwriting)
        }
    }

    private func validateFolder() throws {
        let target = folder.resolvingSymlinksInPath().pathComponents
        let library = store.paths.root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath()
        let broad = ["", "Documents", "Desktop", "Downloads", "Library/Mobile Documents", "Library/Mobile Documents/com~apple~CloudDocs", "Library/CloudStorage"]
            .map { ($0.isEmpty ? home : home.appendingPathComponent($0)).pathComponents }
        let overlaps = target.starts(with: library) || library.starts(with: target)
        let cloudRoot = target.count == home.pathComponents.count + 3 && target.starts(with: broad.last!)  // ~/Library/CloudStorage/<provider>
        let diskRoot = target.count <= 3 && target.starts(with: ["/", "Volumes"])
        guard !overlaps, target.count > 2, !broad.contains(target), !cloudRoot, !diskRoot else {
            throw FolderSyncError.folderNotAllowed(folder.path)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw FolderSyncError.folderMissing(folder.path)
        }
        guard (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil else {
            throw FolderSyncError.folderUnreadable(folder.path)
        }
    }
}

struct FolderSyncMarker: Codable {
    var owner: String
}

/// One file of the folder as read at the start of the run.
struct ScannedFile {
    var path: String
    var hash: String
    var id: String?
    var body: String
    /// Not modified in the last seconds and not while it was read: no writer is in the middle of it.
    var settled = true

    var isBlank: Bool { body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// The large changes of a run, by kind.
struct FolderSyncHeld: Codable, Equatable {
    var notesTrashed = 0
    var filesTrashed = 0
    var notesCreated = 0

    func isWithin(_ confirmed: FolderSyncHeld) -> Bool {
        notesTrashed <= confirmed.notesTrashed && filesTrashed <= confirmed.filesTrashed && notesCreated <= confirmed.notesCreated
    }
}

private struct Run {
    typealias Entry = FolderSyncState.Entry

    /// The kinds of action a large change holds back.
    enum Kind { case trashNote, trashFile, importNew }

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
    var deferred = 0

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
        var away: Set<String> = []
        var skipped: [String] = []
        try scan(into: &files, unreadable: &unreadable, away: &away, skipped: &skipped)
        // A file in a folder the scan could not list or does not read is not known to be gone (rule 6).
        func inSkippedFolder(_ path: String) -> Bool { skipped.contains { path == $0 || path.hasPrefix($0 + "/") } }
        var byId: [String: [String]] = [:]
        for path in files.keys.sorted() { if let id = files[path]!.id { byId[id, default: []].append(path) } }
        var claimed: Set<String> = []

        for (id, entry) in entries.sorted(by: { $0.key < $1.key }) {
            let note = notes[id].flatMap { Self.eligible($0) ? $0 : nil }
            var file: ScannedFile?
            if let at = files[entry.path], at.id == nil || at.id == id, !claimed.contains(entry.path) {
                file = at
            } else if let moved = byId[id]?.first(where: { !claimed.contains($0) }) {
                // The id decides: a file carrying this id is this note's, whichever path an entry last had.
                file = files[moved]
            }
            if let file { claimed.insert(file.path) }
            let noteChanged = note.map { FolderSyncFormat.hash($0.text) != entry.noteHash } ?? false
            var unavailable = file == nil
                && (unreadable.contains(entry.path) || away.contains(entry.path) || inSkippedFolder(entry.path) || isPlaceholder(entry.path))
            if unavailable, noteChanged {
                warnings.append("\(entry.path): not available (not downloaded, not readable or a link), skipped")
            }
            // A changed file that is still being written, or reads as empty, never replaces its note's text (rule 2).
            if let file, file.hash != entry.fileHash {
                if !file.settled {
                    deferred += 1
                    unavailable = true
                    if noteChanged { warnings.append("\(file.path): being written; synced on a later run") }
                } else if file.isBlank {
                    if let note, noteChanged {
                        // The note's newer text may replace a blank file (the write still checks the file's bytes).
                        actions.append(.writeFile(note, entry, file))
                        continue
                    }
                    warnings.append("\(file.path): the file is empty; its note keeps its text. Undo the change in the file, or delete the file to move the note to the trash.")
                    unavailable = true
                }
            }
            if unavailable {
                claimed.insert(entry.path)
                continue
            }
            if file == nil { missingKnownFiles += 1 }
            let fileChanged = file.map { $0.hash != entry.fileHash } ?? false
            switch (note, file) {
            case let (note?, file?):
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
                    if notes[id]?.isLocked == true {
                        warnings.append("\(file.path): its note was locked, so the file moves to the folder's .trash with the text it had. Empty that trash to remove the copy.")
                    }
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
            guard file.settled else {
                deferred += 1
                continue
            }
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
            guard !file.isBlank else { continue }
            actions.append(.importNew(file, origin: nil))
        }
        for path in unreadable.sorted() where !claimed.contains(path) {
            warnings.append("\(path): not readable as UTF-8 text, skipped")
        }
        for note in notes.values.sorted(by: { $0.id < $1.id })
        where Self.eligible(note) && entries[note.id] == nil && !adopted.contains(note.id) {
            actions.append(.exportNew(note))
        }
        return counts()
    }

    private func sameText(_ note: Note, _ file: ScannedFile) -> Bool {
        Self.same(FolderSyncFormat.noteText(body: file.body, id: note.id, titles: titles), note.text)
    }

    /// Equal apart from line endings (notes are stored with LF; a file may have CRLF).
    private static func same(_ a: String, _ b: String) -> Bool {
        TextNormalization.normalizeLineEndings(a) == TextNormalization.normalizeLineEndings(b)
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
        report.deferred = deferred
        return report
    }

    /// The large changes of the plan (safety rule 5), why they wait, and the kinds of action to hold back.
    func largeChange() -> (reason: String, counts: FolderSyncHeld, kinds: Set<Kind>)? {
        let report = counts()
        var reasons: [String] = []
        var held = FolderSyncHeld()
        var kinds: Set<Kind> = []
        // The folder was listed (an unreadable one stops the run), so these files are really not there.
        if report.notesTrashed > 0, missingKnownFiles == entries.count {
            reasons.append("Every synced file is missing from the folder, so \(report.notesTrashed) notes would move to the trash.")
        } else if report.notesTrashed > FolderSync.maxNotesTrashed {
            reasons.append("\(report.notesTrashed) files were deleted from the folder, so their notes would move to the trash.")
        }
        if !reasons.isEmpty {
            held.notesTrashed = report.notesTrashed
            kinds.insert(.trashNote)
        }
        if report.filesTrashed > FolderSync.maxFilesTrashed {
            reasons.append("\(report.filesTrashed) files would move to the folder's .trash.")
            held.filesTrashed = report.filesTrashed
            kinds.insert(.trashFile)
        }
        if report.notesCreated > FolderSync.maxNotesCreated {
            reasons.append("\(report.notesCreated) Markdown files would be imported as new notes, and each gets a theo-id line.")
            held.notesCreated = report.notesCreated
            kinds.insert(.importNew)
        }
        guard !kinds.isEmpty else { return nil }
        return (reasons.joined(separator: " "), held, kinds)
    }

    // MARK: Scan

    /// Reads every Markdown file. `unreadable`: files that could not be read as text; `away`: files whose
    /// contents are not on this Mac (iCloud or another file provider evicted them), left unread so a run
    /// never downloads the vault; `skipped`: folders not listed (unreadable, a nested git repository,
    /// `node_modules`, too deep). The run stops when the folder itself cannot be listed.
    private mutating func scan(
        into files: inout [String: ScannedFile], unreadable: inout Set<String>, away: inout Set<String>, skipped: inout [String]
    ) throws {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let base = root.resolvingSymlinksInPath().pathComponents
        func relative(_ url: URL) -> String? {
            let parts = url.resolvingSymlinksInPath().pathComponents
            guard parts.starts(with: base) else { return nil }
            return parts.dropFirst(base.count).joined(separator: "/")
        }
        var failed: [URL] = []
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, _ in
                failed.append(url)
                return true
            })
        else { throw FolderSyncError.folderUnreadable(root.path) }
        let now = Date()
        for case let url as URL in walker {
            guard let path = relative(url), !path.isEmpty else { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                skipped.append(path)
                continue
            }
            if values.isSymbolicLink == true {
                skipped.append(path)  // not followed, and not taken as deleted either
                continue
            }
            if values.isDirectory == true {
                if path == FolderSyncFormat.attachmentsFolder { walker.skipDescendants() }
                else if url.lastPathComponent == "node_modules" || path.split(separator: "/").count >= 32
                    || FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) {
                    walker.skipDescendants()
                    skipped.append(path)
                }
                continue
            }
            guard values.isRegularFile == true, url.pathExtension.lowercased() == "md" else { continue }
            if Self.isDataless(url) {
                away.insert(path)
                continue
            }
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
                unreadable.insert(path)
                continue
            }
            let after = try? FileManager.default.attributesOfItem(atPath: url.path)
            let age = now.timeIntervalSince(values.contentModificationDate ?? .distantPast)
            // A date in the future (a skewed clock on a share or another device) says nothing about a writer:
            // such a file settles on the read check alone, or it would wait forever.
            let settled = data.count == values.fileSize && (after?[.size] as? Int) == data.count
                && (after?[.modificationDate] as? Date) == values.contentModificationDate
                && (age >= sync.settle || age < 0)
            let split = FolderSyncFormat.split(text)
            files[path] = ScannedFile(path: path, hash: FolderSyncFormat.hash(data), id: split.id, body: split.body, settled: settled)
        }
        for url in failed {
            guard let path = relative(url), !path.isEmpty else { throw FolderSyncError.folderUnreadable(root.path) }
            skipped.append(path)
            warnings.append("\(path): cannot be read; its files are left as they are")
        }
    }

    /// A file whose contents a file provider (iCloud Drive, Dropbox) moved off this Mac: reading it would
    /// download it.
    private static func isDataless(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
    }

    /// An iCloud Drive file that is not downloaded is `.<name>.icloud` beside where the file would be.
    private func isPlaceholder(_ path: String) -> Bool {
        let url = root.appendingPathComponent(path)
        let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
        return FileManager.default.fileExists(atPath: placeholder.path)
    }

    // MARK: Execute

    /// Carries out the plan, except actions of the `holding` kinds: their entries stay, so the next run
    /// plans them again.
    mutating func execute(holding: Set<Kind>) -> FolderSyncReport {
        var report = FolderSyncReport()
        var created: [Note] = []
        for action in actions {
            switch action {
            case .trashNote where holding.contains(.trashNote), .trashFile where holding.contains(.trashFile),
                 .importNew where holding.contains(.importNew):
                continue
            default: break
            }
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
        report.deferred = deferred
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
            // Written before the rename: a failed write leaves the old text under the old name.
            try data.write(to: url(path), options: .atomic)
            if ExportNaming.stem(forTitle: note.title) != ExportNaming.stem(forTitle: entry.title) {
                let renamed = try allocate(in: Self.directory(of: path), title: note.title)
                try FileManager.default.moveItem(at: url(path), to: url(renamed))
                path = renamed
            }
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

    /// Both changed (or a file with the note's id the state did not know): equal texts are recorded.
    /// Otherwise the file is left exactly as it is (it may be open in an editor): the note takes the file's
    /// text, and the app's text becomes a new note beside it with a file of its own. Returns the new note.
    private mutating func conflict(_ note: Note, file: ScannedFile) throws -> Note? {
        let fileVersion = FolderSyncFormat.noteText(body: file.body, id: note.id, titles: titles)
        if Self.same(fileVersion, note.text) {
            let fileHash = try stamp(file, id: note.id) ?? file.hash
            entries[note.id] = Entry(path: file.path, fileHash: fileHash, noteHash: FolderSyncFormat.hash(note.text), title: note.title)
            return nil
        }
        // The app's text is safe in its own note before the note takes the file's text.
        let copy = try store.createConflictCopy(of: note.id, text: note.text)
        let updated: Note
        do {
            updated = try store.updateText(id: note.id, text: fileVersion, expectedRevision: note.revision)
        } catch StoreError.revisionConflict {
            // Typed in meanwhile: the copy is not needed (to the trash, never deleted); the next run sees it again.
            try store.trash([copy.id])
            return nil
        }
        let fileHash = try stamp(file, id: note.id) ?? file.hash
        entries[note.id] = Entry(path: file.path, fileHash: fileHash, noteHash: FolderSyncFormat.hash(updated.text), title: updated.title)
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

    /// Writes a file that must not exist yet, whole or not at all: a temporary file renamed into place
    /// only if nothing is there.
    private func writeNewFile(_ path: String, _ data: Data) throws {
        let destination = url(path)
        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".theo-sync-\(UUID().uuidString).tmp")
        try data.write(to: temporary)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) != 0 else { return }
        let code = errno
        guard code == ENOTSUP || code == EINVAL else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        try data.write(to: destination, options: .withoutOverwriting)  // a volume without exclusive rename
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
