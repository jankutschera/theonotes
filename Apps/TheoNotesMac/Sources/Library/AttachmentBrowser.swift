// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import GRDB
import SwiftUI
import TheoNotesCore
import UniformTypeIdentifiers

/// The words and row facts of the attachment browser.
enum AttachmentBrowserText {
    static let title = "Attachments"
    static let openNote = "Open Note"
    static let searchPrompt = "File or note name"
    static let emptyTitle = "No Attachments"
    static let emptyMessage = "Files you add to notes appear here. Files in locked notes and the Trash are not listed."
    static let failedTitle = "Attachments Could Not Be Loaded"

    static func count(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }

    /// The note, the size (once the file has been read) and the day the note got the file.
    static func detail(_ file: LibraryAttachment) -> String {
        [
            file.noteTitle.isEmpty ? "Untitled" : file.noteTitle,
            file.byteSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) },
            file.createdAt.formatted(date: .abbreviated, time: .omitted),
        ].compactMap { $0 }.joined(separator: " · ")
    }

    static func symbol(_ file: LibraryAttachment) -> String {
        let type = file.uti.flatMap { UTType($0) } ?? UTType(filenameExtension: (file.filename as NSString).pathExtension)
        guard let type else { return "doc" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .audio) { return "waveform" }
        if type.conforms(to: .audiovisualContent) { return "film" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .archive) { return "doc.zipper" }
        return "doc"
    }

    /// The files whose name or note title holds `query`; all of them for a blank query.
    static func matching(_ files: [LibraryAttachment], query: String) -> [LibraryAttachment] {
        let wanted = query.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return files }
        return files.filter { $0.filename.localizedStandardContains(wanted) || $0.noteTitle.localizedStandardContains(wanted) }
    }
}

/// The files the browser lists. `follow` hears this process's writes, `followOtherProcesses` those
/// of the command-line tool and other writers (the database observation does not see them).
@MainActor
@Observable
final class AttachmentList {
    /// Nil until the first read.
    private(set) var files: [LibraryAttachment]?
    private(set) var failed = false

    func follow(_ database: AppDatabase) async {
        do {
            for try await list in ValueObservation.tracking(LibraryQueries.libraryAttachments(db:)).values(in: database.pool) {
                files = list
            }
        } catch {
            fail(error)
        }
    }

    func followOtherProcesses(_ environment: AppEnvironment) async {
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let token = environment.notifier.observe { continuation.yield() }
        defer { token.cancel() }
        for await _ in changes {
            do {
                files = try await environment.database.pool.read(LibraryQueries.libraryAttachments(db:))
            } catch {
                fail(error)
            }
        }
    }

    private func fail(_ error: any Error) {
        guard !(error is CancellationError) else { return }
        appLogger.error("attachment list could not be read: \(error)")
        failed = true
    }
}

/// Sidebar ▸ Attachments: every file of the library's readable notes, newest first, and the way
/// to its note. Follows the library while open (a note locked or trashed meanwhile drops out).
struct AttachmentBrowser: View {
    static let size = CGSize(width: 560, height: 460)

    let environment: AppEnvironment
    let open: (String) -> Void
    let close: () -> Void

    @State private var list = AttachmentList()
    @State private var query = ""
    @State private var selection: String?

    var body: some View {
        let shown = AttachmentBrowserText.matching(list.files ?? [], query: query)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(AttachmentBrowserText.title).font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                TextField(AttachmentBrowserText.searchPrompt, text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .accessibilityLabel("Search Attachments")
            }
            .padding(12)
            Divider()
            content(shown)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                // The empty states speak for themselves.
                if !shown.isEmpty { Text(AttachmentBrowserText.count(shown.count)).foregroundStyle(.secondary) }
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
                Button(AttachmentBrowserText.openNote) { openSelected(in: shown) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!shown.contains { $0.id == selection })
            }
            .padding(12)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .task { await list.follow(environment.database) }
        .task { await list.followOtherProcesses(environment) }
    }

    @ViewBuilder
    private func content(_ shown: [LibraryAttachment]) -> some View {
        if list.failed {
            ContentUnavailableView(AttachmentBrowserText.failedTitle, systemImage: "exclamationmark.triangle")
        } else if list.files == nil {
            ProgressView()
        } else if list.files?.isEmpty == true {
            ContentUnavailableView(
                AttachmentBrowserText.emptyTitle, systemImage: "paperclip",
                description: Text(AttachmentBrowserText.emptyMessage))
        } else if shown.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            List(shown, selection: $selection) { file in
                AttachmentRow(file: file)
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: String.self) { ids in
                if let id = ids.first { Button(AttachmentBrowserText.openNote) { open(id: id, in: shown) } }
            } primaryAction: { ids in
                if let id = ids.first { open(id: id, in: shown) }
            }
        }
    }

    private func openSelected(in shown: [LibraryAttachment]) {
        if let selection { open(id: selection, in: shown) }
    }

    private func open(id: String, in shown: [LibraryAttachment]) {
        if let file = shown.first(where: { $0.id == id }) { open(file.noteId) }
    }
}

private struct AttachmentRow: View {
    let file: LibraryAttachment

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: AttachmentBrowserText.symbol(file))
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.filename).lineLimit(1).truncationMode(.middle)
                Text(AttachmentBrowserText.detail(file))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .help(file.filename)
        .accessibilityElement(children: .combine)
    }
}
