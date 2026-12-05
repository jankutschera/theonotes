// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import PDFKit

/// The PDF outline of an exported or printed note: one entry per heading, nested by level.
/// An extension of PDFKit's `PDFOutline` rather than a type of the same name, which would shadow
/// PDFKit's class in this module.
extension PDFOutline {
    /// Replaces `document`'s outline. Each heading's destination is the first match of its text
    /// after the previous heading's match (`PDFDocument.findString(_:fromSelection:withOptions:)`)
    /// that is a line of its own, else the first match at all, at the top left of the
    /// match; a heading whose text is not found is skipped. A heading nests under the nearest
    /// earlier one of a lower level.
    public static func add(_ headings: [RenderedHeading], to document: PDFDocument) {
        let root = PDFOutline()
        var parents: [(level: Int, outline: PDFOutline)] = []
        var previous: PDFSelection?
        for heading in headings {
            let label = heading.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty,
                  let match = Self.match(label, in: document, after: previous),
                  let page = match.pages.first else { continue }
            previous = match
            let bounds = match.bounds(for: page)
            let entry = PDFOutline()
            entry.label = label
            entry.destination = PDFDestination(page: page, at: CGPoint(x: bounds.minX, y: bounds.maxY))
            while let last = parents.last, last.level >= heading.level { parents.removeLast() }
            let parent = parents.last?.outline ?? root
            parent.insertChild(entry, at: parent.numberOfChildren)
            parents.append((heading.level, entry))
        }
        document.outlineRoot = root.numberOfChildren > 0 ? root : nil
    }

    /// The first match of `label` after `previous` whose line is exactly `label` (the heading,
    /// not a mention of it in the text before), else the first match.
    private static func match(_ label: String, in document: PDFDocument, after previous: PDFSelection?) -> PDFSelection? {
        var first: PDFSelection?
        var from = previous
        while let found = document.findString(label, fromSelection: from, withOptions: []) {
            if first == nil { first = found }
            if let line = found.copy() as? PDFSelection {
                line.extendForLineBoundaries()
                if line.string?.trimmingCharacters(in: .whitespacesAndNewlines) == label { return found }
            }
            from = found
        }
        return first
    }
}

extension PDFDocument {
    /// The pages of `printed` moved into a new `PDFDocument`, with its attributes. PDFKit (macOS 27
    /// and iOS) writes no outline for a document it read from a file or data, only for one it
    /// built. The moved pages keep their link annotations, but an in-document destination does
    /// not reliably follow its page (observed: sometimes page 1 instead of 3), so each one is set
    /// again by page index.
    public static func rebuilt(_ printed: PDFDocument) -> PDFDocument {
        struct Target {
            var page: Int
            var annotation: Int
            var destinationPage: Int
            var point: CGPoint
            var isAction: Bool
        }
        var targets: [Target] = []
        for index in 0..<printed.pageCount {
            guard let page = printed.page(at: index) else { continue }
            for (n, annotation) in page.annotations.enumerated() {
                let action = annotation.action as? PDFActionGoTo
                guard let destination = annotation.destination ?? action?.destination,
                      let target = destination.page else { continue }
                targets.append(Target(
                    page: index, annotation: n, destinationPage: printed.index(for: target), point: destination.point,
                    isAction: annotation.destination == nil))
            }
        }
        let document = PDFDocument()
        document.documentAttributes = printed.documentAttributes
        let pages = (0..<printed.pageCount).compactMap { printed.page(at: $0) }
        for (index, page) in pages.enumerated() { document.insert(page, at: index) }
        for target in targets {
            guard let page = document.page(at: target.page), target.annotation < page.annotations.count,
                  let destinationPage = document.page(at: target.destinationPage) else { continue }
            let destination = PDFDestination(page: destinationPage, at: target.point)
            let annotation = page.annotations[target.annotation]
            if target.isAction {
                annotation.action = PDFActionGoTo(destination: destination)
            } else {
                annotation.destination = destination
            }
        }
        return document
    }
}
