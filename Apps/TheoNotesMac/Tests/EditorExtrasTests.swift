// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import TheoNotesCore
import SwiftUI
import Testing
@testable import TheoNotes

/// The editor extras: Paste From, Copy As ▸ Highlighted Parts Only, the word count and history
/// bars, Use Selection for Find, Jump to Selection and Insert Front Matter.
@MainActor
@Suite(.serialized) struct EditorExtrasTests {
    private func pasteboard() -> NSPasteboard { NSPasteboard(name: NSPasteboard.Name(UUID().uuidString)) }

    @Test func theNewItemsAreInTheirMenusWithTheirKeys() throws {
        #expect(FindMenu.items.suffix(2).map(\.title) == ["Use Selection for Find", "Jump to Selection"])
        #expect(FindMenu.items.suffix(2).compactMap(\.shortcutDisplay) == ["⌘E", "⌘J"])
        #expect(FormatMenu.items.contains { $0.command == .insertFrontMatter && $0.shortcut == nil })
        #expect(PasteFrom.allCases.map(\.title) == ["Code", "Rich Text", "HTML"])
        // ⌥⌘O is Tag Quick Open's alone among the Format and Find shortcuts.
        #expect(!(FormatMenu.items + FindMenu.items).contains { $0.shortcutDisplay == "⌥⌘O" })
        let find = EditorMenuState(enabled: false, format: .plain, canFind: true)
        for item in FindMenu.items { #expect(item.isEnabled(in: find), "\(item.title)") }
    }

    @Test func pasteFromHTMLInsertsMarkdown() throws {
        let env = try FormatCommandsTests.Env()
        let board = pasteboard()
        defer { board.releaseGlobally() }
        board.setString("<h2>Plan</h2><p>Some <b>bold</b> text</p>", forType: .html)
        env.editor.paste(from: .html, pasteboard: board)
        guard case .applyCommand(.insertText, let args?)? = env.commands.last, case .string(let text)? = args["text"] else {
            Issue.record("nothing pasted: \(env.commands)")
            return
        }
        #expect(text.contains("## Plan") && text.contains("**bold**"))
    }

    @Test func pasteFromRichTextInsertsMarkdownAndBeepsWithoutRichText() throws {
        let env = try FormatCommandsTests.Env()
        let board = pasteboard()
        defer { board.releaseGlobally() }
        var beeps = 0
        board.setString("plain", forType: .string)
        env.editor.paste(from: .richText, pasteboard: board) { beeps += 1 }
        #expect(beeps == 1 && env.commands.isEmpty)
        let rich = NSAttributedString(string: "strong", attributes: [.font: NSFont.boldSystemFont(ofSize: 12)])
        board.clearContents()
        board.setData(try rich.data(from: NSRange(location: 0, length: rich.length),
                                    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]), forType: .rtf)
        env.editor.paste(from: .richText, pasteboard: board) { beeps += 1 }
        #expect(env.commands == [.applyCommand(name: .insertText, args: ["text": .string("**strong**")])])
    }

    @Test func pastedPicturesBecomeAttachmentsUnderFreeNames() async throws {
        let env = try FormatCommandsTests.Env()
        let store = AttachmentStore(paths: env.environment.paths, database: env.environment.database)
        _ = try store.add(data: Data([9]), filename: "image.png", to: env.noteId)
        let board = pasteboard()
        defer { board.releaseGlobally() }
        board.setString("<p>a</p><img src=\"data:image/png;base64,AQID\"><img src=\"data:image/png;base64,BAUG\">", forType: .html)
        env.editor.paste(from: .html, pasteboard: board)
        await env.editor.attachments.pendingWork?.value
        guard case .applyCommand(.insertText, let args?)? = env.commands.last, case .string(let text)? = args["text"] else {
            Issue.record("nothing pasted: \(env.commands)")
            return
        }
        let names = NoteParser.attachmentLinks(in: text).map(\.filename)
        #expect(names.count == 2 && Set(names).count == 2 && !names.contains("image.png"), "\(text)")
        for (name, bytes) in zip(names, [Data([1, 2, 3]), Data([4, 5, 6])]) {
            #expect(try Data(contentsOf: #require(store.url(for: name, noteId: env.noteId))) == bytes)
        }
    }

    @Test func pasteFromIsIgnoredInAReadOnlyNote() throws {
        let env = try FormatCommandsTests.Env(readOnly: true)
        let board = pasteboard()
        defer { board.releaseGlobally() }
        board.setString("<p>x</p>", forType: .html)
        env.editor.paste(from: .html, pasteboard: board)
        #expect(env.commands.isEmpty)
    }

    @Test func highlightedPartsAreCopiedOnePerLine() throws {
        let env = try FormatCommandsTests.Env()
        let a = try env.environment.store.create(text: "==one== and ==🔴two==").id
        let b = try env.environment.store.create(text: "no highlight").id
        let board = pasteboard()
        defer { board.releaseGlobally() }
        var beeps = 0
        #expect(CopyHighlights.run(target: .notes([a, b]), environment: env.environment, pasteboard: board) { beeps += 1 })
        #expect(board.string(forType: .string) == "one\ntwo")
        #expect(!CopyHighlights.run(target: .notes([b]), environment: env.environment, pasteboard: board) { beeps += 1 })
        #expect(beeps == 1 && board.string(forType: .string) == "one\ntwo")
        #expect(CopyHighlights.run(target: .selection(noteId: a, text: "==🔴two=="), environment: env.environment, pasteboard: board))
        #expect(board.string(forType: .string) == "two")
    }

    @Test func theWordCountFollowsTheSelection() async {
        #expect(await WordCount.of("one two three", selection: nil).label == "3 words · 13 characters")
        let selected = await WordCount.of("one two three", selection: SelectionRange(anchor: 0, head: 3))
        #expect(selected.label == "Selection: 1 word · 3 characters")
    }

    @Test func theTextRevisionCountsLoads() throws {
        let env = try FormatCommandsTests.Env()
        let before = env.editor.status.textRevision
        env.editor.reloadShownNote()
        #expect(env.editor.status.textRevision == before + 1)
    }

    @Test(arguments: [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)])
    func theBarsRender(scheme: String, appearance: NSAppearance.Name) async throws {
        let theme = try #require(ThemeCatalog.all().first { $0.id == (scheme == "dark" ? "baerchen-dark" : "baerchen-red") })
        let palette = ShellPalette.resolve(
            ResolvedAppearance(theme: theme, reduceMotion: false, reduceTransparency: false, increaseContrast: false))
        let bars = VStack(spacing: 0) {
            HistoryBar(canGoBack: true, canGoForward: false, goBack: {}, goForward: {})
            Spacer()
            WordCountLine(label: "Selection: 1,204 words · 7,310 characters")
        }
        try await UISnapshot.write(bars.background(palette.background).environment(\.shellPalette, palette), size: CGSize(width: 420, height: 120), name: "editor-extra-bars-\(scheme)", appearance: appearance)
    }
}
