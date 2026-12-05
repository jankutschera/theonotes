// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import TheoNotesCore
import Observation
import SwiftUI

// MARK: - Paste From

/// Edit ▸ Paste From ▸ Code / Rich Text / HTML.
enum PasteFrom: CaseIterable, Identifiable {
    case code, richText, html

    static let menuTitle = "Paste From"

    var id: Self { self }

    var title: String {
        switch self {
        case .code: "Code"
        case .richText: "Rich Text"
        case .html: "HTML"
        }
    }

    /// The pasteboard's rich text or HTML as Markdown with its embedded pictures; nil when the
    /// pasteboard has nothing of that kind. HTML also takes HTML source copied as plain text.
    @MainActor
    func markdown(from pasteboard: NSPasteboard) -> HTMLToMarkdown.Result? {
        switch self {
        case .code:
            return nil
        case .richText:
            let types: [(NSPasteboard.PasteboardType, NSAttributedString.DocumentType)] = [(.rtfd, .rtfd), (.rtf, .rtf)]
            for (type, document) in types {
                if let data = pasteboard.data(forType: type),
                   let text = try? NSAttributedString(data: data, options: [.documentType: document], documentAttributes: nil) {
                    return AttributedStringToMarkdown.convert(text)
                }
            }
            return nil
        case .html:
            guard let source = pasteboard.string(forType: .html) ?? pasteboard.string(forType: .string) else { return nil }
            return HTMLToMarkdown.convert(
                source, imageLimits: HTMLToMarkdown.ImageLimits(each: 32 << 20, total: 128 << 20), makesTitle: false)
        }
    }
}

extension EditorBridgeController {
    /// Pastes the pasteboard over the selection of the editable note shown; beeps when the
    /// pasteboard has nothing of the asked kind.
    func paste(from source: PasteFrom, pasteboard: NSPasteboard = .general, beep: () -> Void = { NSSound.beep() }) {
        guard source != .code else { return pasteAsCode(pasteboard) }
        guard status.isEditable, let noteId = session?.noteId else { return }
        guard let result = source.markdown(from: pasteboard),
              !result.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return beep() }
        if result.images.isEmpty {
            apply(.insertText, args: ["text": .string(result.markdown.trimmingCharacters(in: .newlines))])
        } else {
            attachments.paste(markdown: result.markdown.trimmingCharacters(in: .newlines), images: result.images, noteId: noteId)
        }
    }

    /// Edit ▸ End Editing: the keyboard leaves the editor (the text is already saved).
    func endEditing() {
        guard let window = webView.window else { return }
        window.makeFirstResponder(nil)
    }
}

// MARK: - Tag Quick Open

extension AppModel {
    /// View ▸ Tag Quick Open… (⌥⌘O): Quick Open with the field on `#`, so it lists tags.
    func showTagQuickOpen(main: MainWindowState?, noteWindow: NoteWindowState?) {
        guard !isLocked else { return }
        if quickOpen.isShown {
            quickOpen.model?.query = "#"
            quickOpen.focusField()
        } else {
            let model = QuickOpenModel(index: nil)
            model.query = "#"
            present(model, in: quickOpen, main: main, noteWindow: noteWindow)
        }
        // A focused field selects its text, and the next key would replace the `#`.
        DispatchQueue.main.async {
            if let field = NSApp.keyWindow?.firstResponder as? NSTextView {
                field.selectedRange = NSRange(location: (field.string as NSString).length, length: 0)
            }
        }
    }
}

// MARK: - Copy As ▸ Highlighted Parts Only

/// Copies the highlighted parts of the selection, or of the selected notes, one per line, as
/// plain text. Locked notes are left out and counted; with nothing to copy the app beeps.
@MainActor
enum CopyHighlights {
    static let title = "Highlighted Parts Only"

    @discardableResult
    static func run(
        target: CopyTarget, environment: AppEnvironment, pasteboard: NSPasteboard = .general,
        beep: () -> Void = { NSSound.beep() }, notifyLocked: (Int) -> Void = { _ in }
    ) -> Bool {
        guard !environment.appLock.isLocked else { return false }
        var parts: [String] = []
        var locked = 0
        do {
            switch target {
            case .selection(let noteId, let text):
                if try environment.store.note(id: noteId)?.isLocked == true { locked = 1 } else { parts = HighlightedParts.of(text) }
            case .notes(let ids):
                for id in ids {
                    try environment.existingSession(for: id)?.flush()
                    guard let note = try environment.store.note(id: id) else { continue }
                    if note.isLocked { locked += 1 } else { parts += HighlightedParts.of(note.text) }
                }
            }
        } catch {
            appLogger.error("copy highlighted parts failed: \(error)")
            beep()
            return false
        }
        if locked > 0 { notifyLocked(locked) }
        guard !parts.isEmpty else {
            beep()
            return false
        }
        pasteboard.clearContents()
        pasteboard.setString(parts.joined(separator: "\n"), forType: .string)
        return true
    }
}

/// The item of Edit ▸ Copy As. The target is resolved when it is chosen.
struct CopyHighlightsButton: View {
    let app: AppModel?
    @FocusedValue(\.mainWindow) private var mainWindow
    @FocusedValue(\.noteWindow) private var noteWindow

    var body: some View {
        Button(CopyHighlights.title) {
            guard let environment = app?.environment else { return }
            guard let target = mainWindow.flatMap(CopyAs.target(window:)) ?? noteWindow.flatMap(CopyAs.target(window:)) else {
                return NSSound.beep()
            }
            CopyHighlights.run(
                target: target, environment: environment,
                notifyLocked: { [mainWindow] in mainWindow?.model.showNotice(.notesNotCopied(locked: $0)) })
        }
    }
}

// MARK: - Menu items

enum EditorExtras {
    static let wordCountKey = "showsWordCountBar"
    static let historyBarKey = "showsHistoryBar"
    static let tagQuickOpenTitle = "Tag Quick Open…"
    static let tagQuickOpenShortcut = KeyboardShortcut("o", modifiers: [.command, .option])
    static let endEditingTitle = "End Editing"

    static func wordCountTitle(shown: Bool) -> String { shown ? "Hide Word Count" : "Show Word Count" }
    static func historyBarTitle(shown: Bool) -> String { shown ? "Hide History Bar" : "Show History Bar" }
}

/// View ▸ Show Word Count / Show History Bar / Tag Quick Open…, Edit ▸ End Editing.
struct EditorExtrasCommands: Commands {
    let app: AppModel?

    @FocusedValue(\.mainWindow) private var mainWindow
    @FocusedValue(\.noteWindow) private var noteWindow
    @FocusedValue(\.editorMenuState) private var editorMenuState
    @AppStorage(EditorExtras.wordCountKey) private var showsWordCount = false
    @AppStorage(EditorExtras.historyBarKey) private var showsHistoryBar = false

    private var editor: EditorBridgeController? { FormatRouting.target(mainWindow: mainWindow, noteWindow: noteWindow)?.editor }

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Button(EditorExtras.endEditingTitle) { editor?.endEditing() }
                .disabled(editorMenuState?.canOpenLink != true)
        }
        CommandGroup(after: .sidebar) {
            Button(EditorExtras.tagQuickOpenTitle) { app?.showTagQuickOpen(main: mainWindow, noteWindow: noteWindow) }
                .keyboardShortcut(EditorExtras.tagQuickOpenShortcut)
                .disabled(app == nil || app?.isLocked == true)
            Button(EditorExtras.wordCountTitle(shown: showsWordCount)) { showsWordCount.toggle() }
            Button(EditorExtras.historyBarTitle(shown: showsHistoryBar)) { showsHistoryBar.toggle() }
            Divider()
        }
    }
}

// MARK: - Bars

/// A window with an editor and a history of the notes it showed: a main window or a note window.
@MainActor
protocol EditorExtrasTarget: FormatTarget {
    var canGoBack: Bool { get }
    var canGoForward: Bool { get }
    func goBack()
    func goForward()
}

extension NoteWindowState: EditorExtrasTarget {}

extension MainWindowState: EditorExtrasTarget {
    var canGoBack: Bool { model.canGoBack }
    var canGoForward: Bool { model.canGoForward }
    func goBack() { model.goBack() }
    func goForward() { model.goForward() }
}

extension View {
    /// The history bar above this editor view and the word count under it, each while switched on.
    /// Goes after `formattingBar`, so the count sits at the window's bottom edge.
    func editorExtraBars(_ target: any EditorExtrasTarget) -> some View {
        modifier(EditorExtraBars(target: target))
    }
}

private struct EditorExtraBars: ViewModifier {
    let target: any EditorExtrasTarget
    @AppStorage(EditorExtras.wordCountKey) private var showsWordCount = false
    @AppStorage(EditorExtras.historyBarKey) private var showsHistoryBar = false

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if showsHistoryBar {
                    HistoryBar(
                        canGoBack: target.canGoBack, canGoForward: target.canGoForward,
                        goBack: { target.goBack() }, goForward: { target.goForward() })
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsWordCount { WordCountBar(editor: target.editor) }
            }
    }
}

/// Go Back / Go Forward (⌘[ / ⌘]) as buttons above the editor.
struct HistoryBar: View {
    let canGoBack: Bool
    let canGoForward: Bool
    let goBack: () -> Void
    let goForward: () -> Void
    @Environment(\.shellPalette) private var palette

    var body: some View {
        HStack(spacing: 2) {
            button("Go Back", "chevron.backward", "⌘[", enabled: canGoBack, action: goBack)
            button("Go Forward", "chevron.forward", "⌘]", enabled: canGoForward, action: goForward)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .background(palette.background)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Note History Navigation")
    }

    private func button(_ title: String, _ symbol: String, _ key: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .help("\(title) (\(key))")
        .accessibilityLabel(title)
    }
}

/// What the word count bar says about a text, or about the selection in it.
struct WordCount: Equatable, Sendable {
    var statistics: NoteStatistics
    var isSelection: Bool

    /// Counts off the main actor.
    @MainActor
    static func of(_ text: String, selection: SelectionRange?) async -> WordCount {
        let selected = selection.flatMap { InfoPanelModel.selectedText(in: text, selection: $0) }
        let statistics = await Task.detached { NoteStatistics.of(selected ?? text) }.value
        return WordCount(statistics: statistics, isSelection: selected != nil)
    }

    var label: String {
        func count(_ n: Int, _ noun: String) -> String { "\(n.formatted()) \(noun)\(n == 1 ? "" : "s")" }
        let both = "\(count(statistics.words, "word")) · \(count(statistics.characters, "character"))"
        return isSelection ? "Selection: \(both)" : both
    }
}

/// The line under the editor: words and characters of the note, or of the selection.
struct WordCountBar: View {
    let editor: EditorBridgeController
    @State private var count: WordCount?

    private struct Key: Equatable {
        var revision: Int
        var selection: SelectionRange?
        var shows: Bool
    }

    var body: some View {
        WordCountLine(label: count?.label ?? "")
            .task(id: Key(revision: editor.status.textRevision, selection: editor.status.selection, shows: editor.status.showsNote)) {
                guard editor.status.showsNote, let text = editor.session?.text else {
                    count = nil
                    return
                }
                // Counting waits for a pause in typing and runs off the main actor.
                if count != nil { try? await Task.sleep(for: .milliseconds(200)) }
                guard !Task.isCancelled else { return }
                let result = await WordCount.of(text, selection: editor.status.selection)
                if !Task.isCancelled { count = result }
            }
    }
}

struct WordCountLine: View {
    let label: String
    @Environment(\.shellPalette) private var palette

    var body: some View {
        Text(label)
            .font(.caption.monospacedDigit())
            .foregroundStyle(palette.secondaryText)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: 22)
            .background(palette.background)
    }
}
