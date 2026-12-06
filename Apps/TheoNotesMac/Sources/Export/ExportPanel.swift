// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import TheoNotesCore

/// The folder panel of an export: an open panel for directories with an accessory view for the
/// format and its options ("Convert note links to HTML links" and "Embed images" for HTML
/// only, a theme for PDF and JPG; A9: "Include attachments" for Markdown, TextBundle, HTML, Rich
/// Text (pictures make an RTFD package) and Word, "Put images inside the file" for Markdown only;
/// B1: "Merge into one file" when there are several notes, which as ePub are always one book).
///
/// One note asks the other way round (W1): the same options in a small chooser first, then a
/// plain folder panel.
@MainActor
enum ExportPanel {
    static func choose(
        title: String, settings: ExportSettings, lightThemeName: String = "Default",
        completion: @escaping @MainActor (URL, ExportSettings) -> Void, cancelled: @escaping @MainActor () -> Void = {}
    ) {
        let (panel, accessory) = folderPanel(
            title: title, settings: settings, lightThemeName: lightThemeName, formatChosen: false)
        run(panel, settings: { accessory?.settings ?? settings }, completion: completion, cancelled: cancelled)
    }

    /// The folder of a one-note export; `settings` already carry the chosen format.
    static func chooseFolder(
        title: String, settings: ExportSettings,
        completion: @escaping @MainActor (URL, ExportSettings) -> Void, cancelled: @escaping @MainActor () -> Void
    ) {
        let (panel, _) = folderPanel(title: title, settings: settings, lightThemeName: "Default", formatChosen: true)
        run(panel, settings: { settings }, completion: completion, cancelled: cancelled)
    }

    static func folderPanel(
        title: String, settings: ExportSettings, lightThemeName: String, formatChosen: Bool
    ) -> (NSOpenPanel, ExportPanelAccessory?) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = "Export"
        panel.message = formatChosen
            ? "Choose the folder for the \(settings.format.title) export." : "Choose the folder to export into."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard !formatChosen else { return (panel, nil) }
        let accessory = ExportPanelAccessory(settings: settings, lightThemeName: lightThemeName)
        panel.accessoryView = accessory.view
        return (panel, accessory)
    }

    /// The chooser of a one-note export: format and that format's options.
    static func formatAlert(title: String, settings: ExportSettings, lightThemeName: String) -> (NSAlert, ExportPanelAccessory) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "Choose a format. You pick the folder next."
        // The alert has its own margin: a small inset lines the options up with its text.
        let accessory = ExportPanelAccessory(settings: settings, lightThemeName: lightThemeName, sideInset: 6)
        alert.accessoryView = accessory.view
        alert.addButton(withTitle: "Choose Folder…")
        alert.addButton(withTitle: "Cancel")
        return (alert, accessory)
    }

    static func chooseFormat(
        title: String, settings: ExportSettings, lightThemeName: String,
        completion: @escaping @MainActor (ExportSettings) -> Void, cancelled: @escaping @MainActor () -> Void
    ) {
        let (alert, accessory) = formatAlert(title: title, settings: settings, lightThemeName: lightThemeName)
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            MainActor.assumeIsolated {
                let chosen = accessory.settings
                // The next turn: this sheet is gone before the folder panel asks for the window.
                Task { @MainActor in
                    if response == .alertFirstButtonReturn { completion(chosen) } else { cancelled() }
                }
            }
        }
        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(alert.runModal())
        }
    }

    private static func run(
        _ panel: NSOpenPanel, settings: @escaping @MainActor () -> ExportSettings,
        completion: @escaping @MainActor (URL, ExportSettings) -> Void, cancelled: @escaping @MainActor () -> Void
    ) {
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            MainActor.assumeIsolated {
                // The accessory is read before the panel goes away.
                let chosen = settings()
                if response == .OK, let url = panel.url { completion(url, chosen) } else { cancelled() }
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }
}

extension ExportPanel {
    /// The name the PDF theme popup shows for its default item: the theme of the light slot.
    static func lightThemeName(_ snapshot: TheoNotesCore.Settings.Snapshot) -> String {
        let id = ThemePicker.selection(stored: snapshot.lightTheme, appearance: .light)
        return ThemeCatalog.theme(id: id)?.name ?? id
    }
}

/// The accessory view's controls and the settings they hold. `keepTags` is not offered here: it
/// is a Settings toggle and travels through unchanged.
@MainActor
final class ExportPanelAccessory: NSObject {
    private(set) var settings: ExportSettings
    let view = NSView()

    private let formatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let linksCheckbox = NSButton(
        checkboxWithTitle: "Convert note links to HTML links", target: nil, action: nil)
    private let embedCheckbox = NSButton(checkboxWithTitle: "Put images inside the file", target: nil, action: nil)
    private let attachmentsCheckbox = NSButton(checkboxWithTitle: "Include attachments", target: nil, action: nil)
    private let markdownEmbedCheckbox = NSButton(
        checkboxWithTitle: "Put images inside the file", target: nil, action: nil)
    private let themeLabel = NSTextField(labelWithString: "Theme:")
    private let themePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let mergeCheckbox = NSButton(checkboxWithTitle: "Merge into one file", target: nil, action: nil)
    /// Stands where the merge box is for ePub: there is nothing to choose.
    private let bookNote = NSTextField(labelWithString: "One book, a chapter for each note")
    private let optionsStack = NSStackView()

    /// The popup's first item: the light-slot theme, which is also what a nil id means.
    static func defaultThemeTitle(_ lightThemeName: String) -> String {
        lightThemeName == "Default" ? "Same as Light mode" : "Same as Light mode (\(lightThemeName))"
    }

    init(settings: ExportSettings, lightThemeName: String, sideInset: CGFloat = 20) {
        self.settings = settings
        super.init()

        for format in ExportFormat.allCases {
            formatPopup.addItem(withTitle: format.title)
            formatPopup.lastItem?.representedObject = format.rawValue
        }
        formatPopup.selectItem(at: ExportFormat.allCases.firstIndex(of: settings.format) ?? 0)
        formatPopup.target = self
        formatPopup.action = #selector(changed(_:))

        themePopup.addItem(withTitle: Self.defaultThemeTitle(lightThemeName))
        themePopup.lastItem?.representedObject = nil
        themePopup.menu?.addItem(.separator())
        // Menu items, not `addItem(withTitle:)`, which would drop an item with an equal title.
        for theme in ThemeCatalog.themes(.light) + ThemeCatalog.themes(.dark) {
            let item = NSMenuItem(title: theme.name, action: nil, keyEquivalent: "")
            item.representedObject = theme.id
            themePopup.menu?.addItem(item)
        }
        if let id = settings.pdfThemeId, let index = themePopup.itemArray.firstIndex(where: { $0.representedObject as? String == id }) {
            themePopup.selectItem(at: index)
        }
        themePopup.target = self
        themePopup.action = #selector(changed(_:))

        for box in [linksCheckbox, embedCheckbox, attachmentsCheckbox, markdownEmbedCheckbox, mergeCheckbox] {
            box.target = self
            box.action = #selector(changed(_:))
        }
        linksCheckbox.state = settings.htmlLinksBetweenNotes ? .on : .off
        embedCheckbox.state = settings.htmlEmbedImages ? .on : .off
        attachmentsCheckbox.state = settings.includeAttachments ? .on : .off
        markdownEmbedCheckbox.state = settings.markdownEmbedImages ? .on : .off
        mergeCheckbox.state = settings.mergeIntoOneFile ? .on : .off

        let formatLabel = NSTextField(labelWithString: "Format:")
        // VoiceOver reads the visible label as the popup's name.
        formatPopup.setAccessibilityTitleUIElement(formatLabel)
        themePopup.setAccessibilityTitleUIElement(themeLabel)
        // One label column and one popup column for Format and Theme.
        for views in [[formatLabel, themeLabel], [formatPopup, themePopup]] {
            let width = views.map(\.intrinsicContentSize.width).max() ?? 0
            for view in views { view.widthAnchor.constraint(equalToConstant: ceil(width)).isActive = true }
        }
        formatLabel.alignment = .right
        themeLabel.alignment = .right
        let formatRow = NSStackView(views: [formatLabel, formatPopup])
        formatRow.spacing = 8
        let themeRow = NSStackView(views: [themeLabel, themePopup])
        themeRow.spacing = 8
        themeRow.identifier = NSUserInterfaceItemIdentifier("themeRow")

        optionsStack.orientation = .vertical
        optionsStack.alignment = .leading
        optionsStack.spacing = 6
        let markdownEmbedRow = Self.indented(markdownEmbedCheckbox)
        let embedRow = Self.indented(embedCheckbox)
        markdownEmbedRow.identifier = NSUserInterfaceItemIdentifier("markdownEmbedRow")
        embedRow.identifier = NSUserInterfaceItemIdentifier("embedRow")
        bookNote.textColor = .secondaryLabelColor
        // One row for both, so the fixed height counts it once.
        bookNote.isHidden = true
        let offered: [NSView] = settings.offersMerge ? [NSStackView(views: [mergeCheckbox, bookNote])] : []
        optionsStack.setViews([formatRow, attachmentsCheckbox, markdownEmbedRow, linksCheckbox, embedRow, themeRow] + offered, in: .top)
        optionsStack.edgeInsets = NSEdgeInsets(top: 10, left: sideInset, bottom: 10, right: sideInset)
        optionsStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(optionsStack)
        // Top and sides only: the height is fixed below, so hidden rows leave their space empty.
        NSLayoutConstraint.activate([
            optionsStack.topAnchor.constraint(equalTo: view.topAnchor),
            optionsStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            optionsStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        // One height for every format: measured with every row shown, then kept.
        for row in optionsStack.arrangedSubviews { row.isHidden = false }
        view.layoutSubtreeIfNeeded()
        let fixed = optionsStack.fittingSize
        view.frame.size = NSSize(width: fixed.width, height: fixed.height)
        refresh()
    }

    /// A checkbox that sits under "Include attachments" because it depends on it.
    private static func indented(_ box: NSButton) -> NSView {
        let row = NSStackView(views: [box])
        row.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 0, right: 0)
        return row
    }

    /// The options only their format uses are hidden for the others.
    private func refresh() {
        let format = selectedFormat
        linksCheckbox.isHidden = format != .html
        attachmentsCheckbox.isHidden = ![.markdown, .textBundle, .html, .rtf, .docx].contains(format)
        // Rich Text and Word carry the pictures only.
        attachmentsCheckbox.title = format == .rtf || format == .docx ? "Include pictures" : "Include attachments"
        // Several notes as ePub are always one book (C1).
        let isBook = format == .epub
        mergeCheckbox.isHidden = isBook
        bookNote.isHidden = !isBook
        markdownEmbedCheckbox.superview?.isHidden = format != .markdown
        embedCheckbox.superview?.isHidden = format != .html
        // Nothing to put inside the file while attachments are left out.
        let hint = "Turn on Include attachments to use this."
        for box in [markdownEmbedCheckbox, embedCheckbox] {
            box.isEnabled = attachmentsCheckbox.state == .on
            box.toolTip = box.isEnabled ? nil : hint
        }
        themeLabel.superview?.isHidden = format != .pdf && format != .jpeg
        // One file has no other note's file to link to.
        linksCheckbox.isEnabled = !(settings.offersMerge && mergeCheckbox.state == .on)
        linksCheckbox.toolTip = linksCheckbox.isEnabled ? nil : "Turn off Merge into one file to use this."
    }

    private var selectedFormat: ExportFormat {
        (formatPopup.selectedItem?.representedObject as? String).flatMap(ExportFormat.init(rawValue:)) ?? settings.format
    }

    @objc private func changed(_ sender: Any?) {
        settings.format = selectedFormat
        settings.htmlLinksBetweenNotes = linksCheckbox.state == .on
        settings.htmlEmbedImages = embedCheckbox.state == .on
        settings.includeAttachments = attachmentsCheckbox.state == .on
        settings.markdownEmbedImages = markdownEmbedCheckbox.state == .on
        settings.pdfThemeId = themePopup.selectedItem?.representedObject as? String
        if settings.offersMerge { settings.mergeIntoOneFile = mergeCheckbox.state == .on }
        refresh()
    }
}
