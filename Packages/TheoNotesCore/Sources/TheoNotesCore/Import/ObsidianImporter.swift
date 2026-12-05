// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// An Obsidian vault (a folder of Markdown files, or that folder zipped), read by the vault's
/// documented rules:
///
/// - The file name is the note's title (`# <name>` is added unless the note starts with it), so
///   `[[Name]]` links keep working. Notes sharing a name are told apart by their folder.
/// - Folders become nested tags; YAML `tags` become tags.
/// - `[[folder/Name]]` → `[[Name]]`, `[[Name#Heading]]` → `[[Name/Heading]]`, block references
///   (`#^id`) are dropped, `![[Name]]` becomes a plain link, Markdown links to other notes become
///   wiki links, `![[file.png|300]]` embeds copy the file.
/// - Hidden folders (`.obsidian`, `.trash`) are not read; files no note links are not imported.
extension FileImporter {
    public func importObsidianVaults(
        _ urls: [URL], options: FileImportOptions = FileImportOptions(),
        progress: (Int, Int) -> Void = { _, _ in }, isCancelled: () -> Bool = { false }
    ) throws -> FileImportReport {
        var options = options
        options.titleFromFilename = true
        options.titleFromFirstLine = false
        return try runImport { work, report in
            var titles: Set<String> = []
            let vaults = urls.enumerated().compactMap { n, url in
                ObsidianVault(url, work: work.appendingPathComponent("\(n)", isDirectory: true), titles: &titles, report: &report)
            }
            let total = vaults.reduce(0) { $0 + $1.notes.count }
            var done = 0, copiedBytes = 0
            progress(0, total)
            for vault in vaults {
                var indexes: [String: VaultIndex] = [:]
                for note in vault.notes {
                    if isCancelled() {
                        report.wasCancelled = true
                        return
                    }
                    do {
                        let decoded = try TextDecoding.decode(try Data(contentsOf: note.url))
                        var warnings: [String] = []
                        if decoded.usedFallback { warnings.append("\(note.label): not valid UTF-8, read as Windows-1252") }
                        let folders = note.folders.isEmpty ? [] : [note.folders.joined(separator: "/")]
                        let tags = ImportTags.tokens(folders, label: note.label, warnings: &warnings)
                        let dates = fileDates(note.url)
                        try importText(
                            decoded.text, name: note.title, label: note.label,
                            noteDir: note.url.deletingLastPathComponent(), root: vault.root, searchable: true,
                            created: dates.created, modified: dates.modified, info: nil, options: options,
                            warnings: warnings, indexes: &indexes, copiedBytes: &copiedBytes, report: &report,
                            noteLinks: { vault.respell($0, embed: $1, from: note.folders) }, trailingTags: tags)
                    } catch {
                        report.errors.append("\(note.label): \(Self.describe(error))")
                    }
                    done += 1
                    progress(done, total)
                }
            }
        }
    }
}

struct ObsidianVault {
    struct NoteFile {
        var url: URL
        var name: String
        /// Folders between the vault root and the file.
        var folders: [String]
        var label: String
        /// The file name, made distinct when another note of the import has it too.
        var title: String
    }

    var root: URL
    var notes: [NoteFile] = []
    /// Note titles by the ways a link names them: file name, or any trailing part of its path.
    private var names: [String: String] = [:]
    /// Note titles by the path from the vault root, for links written relative to a note's folder.
    private var paths: [String: String] = [:]

    init?(_ url: URL, work: URL, titles: inout Set<String>, report: inout FileImportReport) {
        let chosen = url.lastPathComponent
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            report.errors.append("\(chosen): not found")
            return nil
        }
        if isDirectory.boolValue {
            root = url
        } else if url.pathExtension.lowercased() == "zip" {
            do {
                try SafeZip.extract(archive: url, to: work, limits: .bulkImports)
            } catch {
                report.errors.append("\(chosen): \(FileImporter.describe(error))")
                return nil
            }
            root = FileImporter.onlyFolder(in: work) ?? work
        } else {
            report.skipped += 1
            report.warnings.append("\(chosen): not a vault folder or zip, skipped")
            return nil
        }
        walk(root, folders: [], label: chosen)
        // The shallowest note of a name keeps it and answers a link that names no folder.
        let order = notes.indices.sorted { (notes[$0].folders.count, $0) < (notes[$1].folders.count, $1) }
        for index in order {
            let note = notes[index]
            let title = Self.distinctTitle(note, taken: &titles)
            if title != note.name {
                notes[index].title = title
                report.warnings.append("\(note.label): another note is named \(note.name), imported as \(title)")
            }
            var parts = note.folders + [note.name]
            paths[TitleKey.make(parts.joined(separator: "/"))] = title
            while !parts.isEmpty {
                let key = TitleKey.make(parts.joined(separator: "/"))
                if names[key] == nil { names[key] = title }
                parts.removeFirst()
            }
        }
    }

    /// `Name`, else `Name (folder)`, `Name (outer - folder)`, …, else `Name 2`, `Name 3`.
    private static func distinctTitle(_ note: NoteFile, taken: inout Set<String>) -> String {
        if taken.insert(TitleKey.make(note.name)).inserted { return note.name }
        // None of these characters may be part of a title a wiki link names.
        let folders = note.folders.map { $0.components(separatedBy: CharacterSet(charactersIn: "[]|/#")).joined(separator: " ") }
        for depth in stride(from: 1, through: folders.count, by: 1) {
            let title = "\(note.name) (\(folders.suffix(depth).joined(separator: " - ")))"
            if taken.insert(TitleKey.make(title)).inserted { return title }
        }
        var n = 2
        while !taken.insert(TitleKey.make("\(note.name) \(n)")).inserted { n += 1 }
        return "\(note.name) \(n)"
    }

    private mutating func walk(_ dir: URL, folders: [String], label: String) {
        guard folders.count < 32 else { return }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let entries = ((try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? [])
            .sorted { $0.lastPathComponent.utf8.lexicographicallyPrecedes($1.lastPathComponent.utf8) }
        for entry in entries {
            let name = entry.lastPathComponent
            guard name != "__MACOSX", let values = try? entry.resourceValues(forKeys: keys),
                  values.isSymbolicLink != true else { continue }
            if values.isDirectory == true {
                walk(entry, folders: folders + [name], label: label + "/" + name)
            } else if entry.pathExtension.lowercased() == "md" {
                notes.append(NoteFile(
                    url: entry, name: entry.deletingPathExtension().lastPathComponent, folders: folders,
                    label: label + "/" + name, title: entry.deletingPathExtension().lastPathComponent))
            }
        }
    }

    private func title(relative path: String, from folders: [String]) -> String? {
        var parts = folders
        for part in path.split(separator: "/").map(String.init) {
            if part == "." { continue }
            if part != ".." { parts.append(part) } else if parts.popLast() == nil { return nil }
        }
        return paths[TitleKey.make(parts.joined(separator: "/"))]
    }

    /// `target#heading|alias` of an Obsidian link as our `[[Title/heading|alias]]`. Nil keeps the
    /// link as written.
    func respell(_ inner: String, embed: Bool, from folders: [String]) -> String? {
        var target = inner, alias: String?
        if let bar = target.firstIndex(of: "|") {
            alias = String(target[target.index(after: bar)...])
            target = String(target[..<bar])
            // A pipe inside a table cell is written `\|`.
            if target.hasSuffix("\\") { target.removeLast() }
        }
        var heading: String?
        if let hash = target.firstIndex(of: "#") {
            let rest = String(target[target.index(after: hash)...])
            target = String(target[..<hash])
            // The innermost heading of `#A#B`; a block reference has nothing to point at here.
            heading = rest.split(separator: "#").last.map(String.init).flatMap { $0.hasPrefix("^") ? nil : $0 }
        }
        target = target.trimmingCharacters(in: .whitespaces)
        if target.lowercased().hasSuffix(".md") { target.removeLast(3) }
        var name = target
        let relative = name.hasPrefix("../") || name.hasPrefix("./") ? title(relative: name, from: folders) : nil
        while name.hasPrefix("../") || name.hasPrefix("./") { name = String(name.drop { $0 != "/" }.dropFirst()) }
        if let relative {
            name = relative
        } else if !name.isEmpty {
            if let known = names[TitleKey.make(name)] {
                name = known
            } else if name.contains("/") {
                return nil
            }
        }
        if alias == name || alias?.isEmpty == true { alias = nil }
        let link = name + (heading.map { "/" + $0 } ?? "")
        guard !link.isEmpty else { return nil }
        let spelled = "[[" + link + (alias.map { "|" + $0 } ?? "") + "]]"
        return spelled == "[[\(inner)]]" && !embed ? nil : spelled
    }
}
