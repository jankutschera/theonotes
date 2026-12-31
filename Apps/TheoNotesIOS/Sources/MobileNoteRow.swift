// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import TheoNotesCore
import SwiftUI
import ImageIO

struct MobileNoteRow: View {
    let note: NoteListItem
    let preferences: MobilePreferences
    let paths: AppPaths
    var searchTerms: [String] = []
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    /// `.increased` while the row sits on the selection fill.
    @Environment(\.backgroundProminence) private var prominence
    @State private var thumbnail: UIImage?

    // The default secondary style measures 4:1 on white.
    static func metadataColor(selectionFill: ThemeColor?, increasedContrast: Bool) -> Color {
        guard let selectionFill else { return .primary.opacity(increasedContrast ? 1 : 0.65) }
        return selectedTextColor(on: selectionFill)
    }

    /// White or black, whichever reads better on the accent: the dark themes' accents are light.
    static func selectedTextColor(on fill: ThemeColor) -> Color {
        let resolved = Color.Resolved(colorSpace: .sRGB, red: Float(fill.red), green: Float(fill.green), blue: Float(fill.blue))
        let luminance = 0.2126 * resolved.linearRed + 0.7152 * resolved.linearGreen + 0.0722 * resolved.linearBlue
        // The luminance at which black and white contrast equally.
        return luminance > 0.179 ? .black : .white
    }

    /// The list paints a selected row with the accent (the split view's tint); nil on any other row.
    private var selectionFill: ThemeColor? {
        guard prominence == .increased else { return nil }
        return preferences.theme(dark: colorScheme == .dark, increasedContrast: contrast == .increased).color(.accent)
    }
    private var selectedText: AnyShapeStyle? { selectionFill.map { AnyShapeStyle(Self.selectedTextColor(on: $0)) } }
    private var metadata: Color { Self.metadataColor(selectionFill: selectionFill, increasedContrast: contrast == .increased) }

    private func highlighted(_ text: String) -> AttributedString {
        var value = AttributedString(text)
        guard !note.isLocked else { return value }
        for range in SearchOffsets.sourceRanges(for: searchTerms, in: text) {
            guard let native = Range(NSRange(location: range.lowerBound, length: range.count), in: text),
                  let attributed = Range(native, in: value) else { continue }
            // A tinted highlight over the selection fill carries neither black nor white everywhere.
            let selected = selectionFill != nil
            value[attributed].backgroundColor = .yellow.opacity(selected ? 1 : 0.35)
            value[attributed].foregroundColor = selected ? .black : .primary
        }
        return value
    }

    private var date: some View {
        Text(note.modifiedAt, format: .dateTime.month(.abbreviated).day())
            .font(.caption)
            .foregroundStyle(metadata)
            .fixedSize(horizontal: true, vertical: true)
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(highlighted(note.title.isEmpty ? "Untitled" : note.title))
                        .font(.headline)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if note.isPinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(selectedText ?? AnyShapeStyle(.tint)).accessibilityLabel("Pinned") }
                    if note.captureSource != nil { Image(systemName: "tray.and.arrow.down").font(.caption).accessibilityLabel("Captured") }
                    if let type = note.noteType {
                        Image(systemName: type == .idea ? "lightbulb" : type == .log ? "clock" : "bookmark")
                            .font(.caption).accessibilityLabel("Type: \(type.displayName)")
                    }
                    if note.isLocked { Image(systemName: "lock.fill").font(.caption).accessibilityLabel("Locked") }
                    if note.isReadOnly { Image(systemName: "pencil.slash").font(.caption).accessibilityLabel("Read-only") }
                    if dynamicTypeSize <= .xLarge { date }
                }
                if preferences.previewLines > 0, note.isLocked || !note.subtitle.isEmpty {
                    Text(highlighted(note.isLocked ? "Locked note" : note.subtitle))
                        .font(.subheadline)
                        .foregroundStyle(metadata)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : preferences.previewLines)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if dynamicTypeSize > .xLarge { date }
            }
            // Title and icons; preview and date set `metadata` themselves.
            .foregroundStyle(selectedText ?? AnyShapeStyle(.foreground))
            if preferences.showThumbnails, !note.isLocked, let thumbnail {
                Image(uiImage: thumbnail).resizable().scaledToFill().frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 6)).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .task(id: note.firstImageFilename) {
            guard !note.isLocked, preferences.showThumbnails, let name = note.firstImageFilename,
                  !name.contains("/"), name != ".", name != ".." else { thumbnail = nil; return }
            let url = paths.attachments.appendingPathComponent(note.id).appendingPathComponent(name)
            // Decode a bounded thumbnail, not a full-resolution photograph on the main actor.
            thumbnail = await Task.detached {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 156, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil as UIImage? }
                return UIImage(cgImage: image)
            }.value
        }
    }
}
