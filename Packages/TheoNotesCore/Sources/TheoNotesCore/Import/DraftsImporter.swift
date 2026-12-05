// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// A Drafts export or backup (`.draftsExport`, or Export ▸ JSON): a JSON array of drafts with
/// `content`, `created_at`, `modified_at`, `tags`, `flagged` and `folder` (0 inbox, 1 archive).
/// The content is kept as written, tags go on a last line, a flagged draft is pinned, an archived
/// one is archived; other folder values land in Notes, so nothing is hidden by a guess.
extension FileImporter {
    public func importDrafts(
        _ urls: [URL], options: FileImportOptions = FileImportOptions(),
        progress: (Int, Int) -> Void = { _, _ in }, isCancelled: () -> Bool = { false }
    ) throws -> FileImportReport {
        var options = options
        options.titleFromFilename = false
        return try runImport { _, report in
            var drafts: [(record: [String: Any], file: URL, label: String)] = []
            for url in urls {
                let file = url.lastPathComponent
                do {
                    guard let list = try JSONImport.read(url) as? [[String: Any]] else { throw ForeignImportError.notDrafts }
                    drafts += list.enumerated().map { ($0.element, url, "\(file) #\($0.offset + 1)") }
                } catch {
                    report.errors.append("\(file): \(Self.describe(error))")
                }
            }
            var indexes: [String: VaultIndex] = [:]
            var copiedBytes = 0
            progress(0, drafts.count)
            for (position, draft) in drafts.enumerated() {
                if isCancelled() {
                    report.wasCancelled = true
                    return
                }
                do {
                    let record = draft.record
                    guard let content = record["content"] as? String else { throw ForeignImportError.noText }
                    var warnings: [String] = []
                    let tags = ImportTags.tokens(record["tags"] as? [String] ?? [], label: draft.label, warnings: &warnings)
                    let modified = JSONImport.date(record["modified_at"]) ?? now()
                    var info = BundleInfo()
                    info.isPinned = record["flagged"] as? Bool
                    info.isArchived = (record["folder"] as? Int) == 1
                    try importText(
                        content, name: draft.label, label: draft.label, noteDir: draft.file.deletingLastPathComponent(),
                        root: draft.file.deletingLastPathComponent(), searchable: false,
                        created: JSONImport.date(record["created_at"]) ?? modified, modified: modified, info: info,
                        options: options, warnings: warnings, indexes: &indexes, copiedBytes: &copiedBytes,
                        report: &report, rewritesLinks: false, readsFrontMatterTags: false, trailingTags: tags)
                } catch {
                    report.errors.append("\(draft.label): \(Self.describe(error))")
                }
                progress(position + 1, drafts.count)
            }
        }
    }
}

enum ForeignImportError: Error, CustomStringConvertible {
    case notDrafts, notDayOne, noText

    var description: String {
        switch self {
        case .notDrafts: "not a Drafts export"
        case .notDayOne: "no Day One journal found"
        case .noText: "entry has no text"
        }
    }
}

/// Reading the JSON exports of other apps.
enum JSONImport {
    static let maxBytes = 128 << 20

    static func read(_ url: URL) throws -> Any {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, (values.fileSize ?? 0) <= maxBytes else { throw FileImportError.tooLarge }
        return try JSONSerialization.jsonObject(with: try Data(contentsOf: url))
    }

    /// ISO 8601, with or without fractions of a second.
    static func date(_ value: Any?) -> Date? {
        guard let string = value as? String else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return ISO8601DateFormatter().date(from: string) ?? fractional.date(from: string)
    }
}
