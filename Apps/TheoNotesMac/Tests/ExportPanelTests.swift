// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import Foundation
import Testing
@testable import TheoNotes

/// The format chooser of "Export Note…" (W1) and the folder panel behind it. Nothing is shown:
/// the alert and the panel are only built.
@MainActor
@Suite(.serialized) struct ExportPanelTests {
    private func controls(in view: NSView) -> [NSControl] {
        view.subviews.flatMap { sub -> [NSControl] in
            if sub.isHidden { return [] }
            return ((sub as? NSControl).map { [$0] } ?? []) + controls(in: sub)
        }
    }

    /// Hidden ones too.
    private func every(in view: NSView) -> [NSControl] {
        view.subviews.flatMap { sub in ((sub as? NSControl).map { [$0] } ?? []) + every(in: sub) }
    }

    private func titles(_ view: NSView) -> [String] {
        controls(in: view).compactMap { $0 as? NSButton }.filter { !($0 is NSPopUpButton) }.map(\.title)
    }

    private func popup(_ view: NSView, label: String) -> NSPopUpButton? {
        controls(in: view).compactMap { $0 as? NSPopUpButton }
            .first { ($0.accessibilityTitleUIElement() as? NSTextField)?.stringValue == label }
    }

    @Test(arguments: ExportFormat.allCases)
    func theChooserShowsOnlyItsFormatsOptions(_ format: ExportFormat) throws {
        let (alert, accessory) = ExportPanel.formatAlert(
            title: "Export Note", settings: ExportSettings(format: format, keepTags: true), lightThemeName: "Default")
        #expect(alert.messageText == "Export Note")
        #expect(alert.buttons.map(\.title) == ["Choose Folder…", "Cancel"])
        #expect(alert.accessoryView === accessory.view)
        let formats = try #require(popup(accessory.view, label: "Format:"))
        #expect(formats.itemTitles == ExportFormat.allCases.map(\.title))
        #expect(formats.titleOfSelectedItem == format.title)
        let expected: [String] = switch format {
        case .markdown: ["Include attachments", "Put images inside the file"]
        case .html: ["Include attachments", "Convert note links to HTML links", "Put images inside the file"]
        case .textBundle: ["Include attachments"]
        case .rtf, .docx: ["Include pictures"]
        case .pdf, .plainText, .jpeg, .epub: []
        }
        #expect(titles(accessory.view) == expected)
        #expect((popup(accessory.view, label: "Theme:") != nil) == (format == .pdf || format == .jpeg))
    }

    @Test func severalNotesAreOfferedAsOneFileAndOneFileHasNoNoteLinks() throws {
        let alone = ExportPanelAccessory(settings: ExportSettings(format: .html, keepTags: true), lightThemeName: "Default")
        #expect(!titles(alone.view).contains("Merge into one file"))
        let several = ExportPanelAccessory(
            settings: ExportSettings(format: .html, keepTags: true, offersMerge: true), lightThemeName: "Default")
        let merge = try #require(controls(in: several.view).compactMap { $0 as? NSButton }.first { $0.title == "Merge into one file" })
        let links = try #require(controls(in: several.view).compactMap { $0 as? NSButton }.first { $0.title == "Convert note links to HTML links" })
        #expect(links.isEnabled && !several.settings.mergeIntoOneFile)
        merge.performClick(nil)
        #expect(several.settings.mergeIntoOneFile && !links.isEnabled)
    }

    /// Several notes as ePub are always one book (C1): the box says so, and the choice for the
    /// other formats comes back with them.
    @Test func severalNotesAsEPubAreOneBook() throws {
        let accessory = ExportPanelAccessory(
            settings: ExportSettings(format: .epub, keepTags: true, offersMerge: true), lightThemeName: "Default")
        let box = try #require(every(in: accessory.view).compactMap { $0 as? NSButton }.first { $0.title == "Merge into one file" })
        let note = try #require(every(in: accessory.view).compactMap { $0 as? NSTextField }.first { $0.stringValue == "One book, a chapter for each note" })
        #expect(box.isHidden && !note.isHidden)
        #expect(!accessory.settings.mergeIntoOneFile)
        let formats = try #require(popup(accessory.view, label: "Format:"))
        formats.selectItem(withTitle: "Markdown")
        _ = formats.target?.perform(formats.action, with: formats)
        #expect(!box.isHidden && note.isHidden && box.state == .off)
    }

    @Test func imagesInsideTheFileIsGreyWhileAttachmentsAreOff() {
        for format in [ExportFormat.markdown, .html] {
            let accessory = ExportPanelAccessory(
                settings: ExportSettings(format: format, keepTags: true, includeAttachments: false), lightThemeName: "Default")
            let embed = controls(in: accessory.view).compactMap { $0 as? NSButton }.first { $0.title == "Put images inside the file" }
            #expect(embed?.isEnabled == false)
        }
    }

    @Test func thePDFThemeDefaultSaysItFollowsLightMode() {
        #expect(ExportPanelAccessory.defaultThemeTitle("Default") == "Same as Light mode")
        #expect(ExportPanelAccessory.defaultThemeTitle("Paper") == "Same as Light mode (Paper)")
    }

    @Test func theFolderPanelAfterTheChooserHasNoFormatPopup() {
        let (panel, accessory) = ExportPanel.folderPanel(
            title: "Export Note", settings: ExportSettings(format: .pdf, keepTags: true), lightThemeName: "Default",
            formatChosen: true)
        #expect(accessory == nil && panel.accessoryView == nil)
        #expect(panel.message == "Choose the folder for the PDF export.")
        #expect(panel.canChooseDirectories && !panel.canChooseFiles)
        let (full, options) = ExportPanel.folderPanel(
            title: "Export 2 Notes", settings: ExportSettings(format: .pdf, keepTags: true), lightThemeName: "Default",
            formatChosen: false)
        #expect(options != nil && full.accessoryView === options?.view)
        #expect(full.message == "Choose the folder to export into.")
    }

    /// Design pass: offscreen renders of the chooser, light and dark.
    /// `TEST_RUNNER_THEONOTES_SNAPSHOT_DIR=<dir> xcodebuild … test`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["THEONOTES_SNAPSHOT_DIR"] != nil))
    func renderTheFormatChooser() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["THEONOTES_SNAPSHOT_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for format in ExportFormat.allCases {
                let (alert, _) = ExportPanel.formatAlert(
                    title: "Export Note", settings: ExportSettings(format: format, keepTags: true), lightThemeName: "Default")
                alert.window.appearance = NSAppearance(named: appearance)
                alert.layout()
                let view = try #require(alert.window.contentView)
                try Self.write(view, appearance: appearance, to: directory.appendingPathComponent("export-chooser-\(format.rawValue)-\(name).png"))
            }
            let accessory = ExportPanelAccessory(
                settings: ExportSettings(format: .markdown, keepTags: true, mergeIntoOneFile: true, offersMerge: true),
                lightThemeName: "Default")
            let host = NSWindow(contentRect: accessory.view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.appearance = NSAppearance(named: appearance)
            host.contentView = accessory.view
            try Self.write(accessory.view, appearance: appearance, to: directory.appendingPathComponent("export-accessory-merge-\(name).png"))
            host.contentView = nil
            host.close()
            let book = ExportPanelAccessory(
                settings: ExportSettings(format: .epub, keepTags: true, offersMerge: true), lightThemeName: "Default")
            let bookHost = NSWindow(contentRect: book.view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            bookHost.isReleasedWhenClosed = false
            bookHost.appearance = NSAppearance(named: appearance)
            bookHost.contentView = book.view
            try Self.write(book.view, appearance: appearance, to: directory.appendingPathComponent("export-accessory-epub-\(name).png"))
            bookHost.contentView = nil
            bookHost.close()
        }
    }

    private static func write(_ view: NSView, appearance: NSAppearance.Name, to url: URL) throws {
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        // The window background is not part of the content view: without it dark text on nothing.
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: view.bounds.size).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
    }
}
