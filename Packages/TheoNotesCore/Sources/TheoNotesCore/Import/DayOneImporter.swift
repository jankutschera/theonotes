// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// A Day One JSON export: the zip, the folder it unpacks to, or one journal's `.json` beside its
/// media folders. Each entry becomes a note; its tags and `day-one/<journal>` go on a last line,
/// a starred or pinned entry is pinned. `dayone-moment:` references point at the files in
/// `photos/`, `videos/`, `audios/` and `pdfs/` (named by the item's MD5), which are copied as
/// attachments; media an entry lists but never references is appended to it.
extension FileImporter {
    public func importDayOne(
        _ urls: [URL], options: FileImportOptions = FileImportOptions(),
        progress: (Int, Int) -> Void = { _, _ in }, isCancelled: () -> Bool = { false }
    ) throws -> FileImportReport {
        var options = options
        options.titleFromFilename = false
        return try runImport { work, report in
            var entries: [DayOneEntry] = []
            for (n, url) in urls.enumerated() {
                do {
                    entries += try DayOneEntry.read(url, work: work.appendingPathComponent("\(n)", isDirectory: true))
                } catch {
                    report.errors.append("\(url.lastPathComponent): \(Self.describe(error))")
                }
            }
            var indexes: [String: VaultIndex] = [:]
            var copiedBytes = 0
            progress(0, entries.count)
            for (position, entry) in entries.enumerated() {
                if isCancelled() {
                    report.wasCancelled = true
                    return
                }
                do {
                    var warnings: [String] = []
                    let text = entry.markdown(warnings: &warnings)
                    let names = ["day-one/" + entry.journal] + (entry.record["tags"] as? [String] ?? [])
                    let tags = ImportTags.tokens(names, label: entry.label, warnings: &warnings)
                    let created = JSONImport.date(entry.record["creationDate"])
                    let modified = JSONImport.date(entry.record["modifiedDate"]) ?? created ?? now()
                    var info = BundleInfo()
                    info.isPinned = (entry.record["starred"] as? Bool) == true || (entry.record["isPinned"] as? Bool) == true
                    try importText(
                        text, name: entry.label, label: entry.label, noteDir: entry.root, root: entry.root,
                        searchable: false, created: created ?? modified, modified: modified, info: info,
                        options: options, warnings: warnings, indexes: &indexes, copiedBytes: &copiedBytes,
                        report: &report, readsFrontMatterTags: false, trailingTags: tags)
                } catch {
                    report.errors.append("\(entry.label): \(Self.describe(error))")
                }
                progress(position + 1, entries.count)
            }
        }
    }
}

struct DayOneEntry {
    var record: [String: Any]
    var journal: String
    /// The folder holding the journal file and the media folders.
    var root: URL
    var label: String

    static func read(_ url: URL, work: URL) throws -> [DayOneEntry] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw ForeignImportError.notDayOne
        }
        var files: [URL] = []
        if !isDirectory.boolValue, url.pathExtension.lowercased() == "json" {
            files = [url]
        } else {
            var root = url
            if !isDirectory.boolValue {
                try SafeZip.extract(archive: url, to: work, limits: .bulkImports)
                root = FileImporter.onlyFolder(in: work).flatMap { Self.journals(in: work).isEmpty ? $0 : nil } ?? work
            }
            files = journals(in: root)
        }
        var entries: [DayOneEntry] = []
        for file in files {
            guard let top = try JSONImport.read(file) as? [String: Any],
                  let list = top["entries"] as? [[String: Any]] else { continue }
            let journal = file.deletingPathExtension().lastPathComponent
            entries += list.enumerated().map {
                DayOneEntry(
                    record: $0.element, journal: journal, root: file.deletingLastPathComponent(),
                    label: "\(file.lastPathComponent) #\($0.offset + 1)")
            }
        }
        guard !entries.isEmpty else { throw ForeignImportError.notDayOne }
        return entries
    }

    private static func journals(in dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension.lowercased() == "json" && !FileImporter.isSymbolicLink($0) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static let mediaKinds: [(key: String, folder: String)] = [
        ("photos", "photos"), ("videos", "videos"), ("audios", "audios"), ("pdfAttachments", "pdfs"),
    ]

    /// The entry text with its media references turned into relative file links.
    func markdown(warnings: inout [String]) -> String {
        var text = Self.unescaping(record["text"] as? String ?? "")
        var unreferenced: [String] = []
        for kind in Self.mediaKinds {
            let items = record[kind.key] as? [[String: Any]] ?? []
            guard !items.isEmpty else { continue }
            let folder = root.appendingPathComponent(kind.folder, isDirectory: true)
            let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for item in items {
                guard let identifier = item["identifier"] as? String, !identifier.isEmpty,
                      let md5 = item["md5"] as? String, !md5.isEmpty,
                      let file = files.sorted().first(where: { ($0 as NSString).deletingPathExtension == md5 })
                else {
                    warnings.append("\(label): a file of this entry is not in the export")
                    continue
                }
                let path = kind.folder + "/" + AttachmentLinkRewriter.encode(file)
                let pattern = #"dayone-moment:/(?:/|video/|audio/|pdfAttachment/)"# + NSRegularExpression.escapedPattern(for: identifier)
                if text.range(of: pattern, options: .regularExpression) != nil {
                    text = text.replacingOccurrences(of: pattern, with: path, options: .regularExpression)
                } else {
                    unreferenced.append("![](\(path))")
                }
            }
        }
        if !unreferenced.isEmpty {
            while text.last == "\n" { text.removeLast() }
            text += (text.isEmpty ? "" : "\n\n") + unreferenced.joined(separator: "\n")
        }
        return text
    }

    /// Day One writes ordinary punctuation with a backslash (`done\.`). The backslash goes, except
    /// where dropping it would make a list item, and in code or math (as the app's parser reads them).
    static func unescaping(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        for prose in NoteParser.proseScan(text).lines {
            var scalars = Array(lines[prose.index].unicodeScalars)
            // `\- x`, `1\. x`: keep what is at the start of a line.
            let line = lines[prose.index]
            let head = line.range(of: #"^\s*\d*\\[-+.)]"#, options: .regularExpression)
                .map { line[..<$0.upperBound].unicodeScalars.count } ?? 0
            let spans = InlineScanner.scan(prose.scalars, startsInComment: false, commentMayContinue: false).spans
            for span in spans.reversed() where span.kind == .escape && span.range.lowerBound >= head
                && ".!(){}-+".unicodeScalars.contains(scalars[span.range.lowerBound + 1]) {
                scalars.remove(at: span.range.lowerBound)
            }
            lines[prose.index] = String(String.UnicodeScalarView(scalars))
        }
        return lines.joined(separator: "\n")
    }
}
