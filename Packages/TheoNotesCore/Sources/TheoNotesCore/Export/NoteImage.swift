// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A note as JPG (B2): both apps photograph the rendered export page tile by tile (a PDF of each
/// rect, `WKWebView.createPDF`) and this turns the tiles into pictures. A very tall note becomes
/// several numbered files.
public enum NoteImage {
    /// The tallest part, in points; at `scale` 2 that is 8000 pixels.
    public static let tileLimit: CGFloat = 4000
    public static let scale: CGFloat = 2

    /// Run in the loaded page (`callAsyncJavaScript`): its size and where it may be cut.
    public static let measureScript = """
        const bottom = (e) => Math.ceil(e.getBoundingClientRect().bottom + window.scrollY);
        const blocks = document.querySelectorAll("main :is(p, h1, h2, h3, h4, h5, h6, li, tr, pre, figure, blockquote, aside, table, hr, div)");
        return { width: document.documentElement.clientWidth, height: bottom(document.body), breaks: Array.from(blocks, bottom) };
        """

    public struct Layout: Equatable, Sendable {
        public var width: CGFloat
        public var height: CGFloat
        public var breaks: [CGFloat]

        public init(width: CGFloat, height: CGFloat, breaks: [CGFloat]) {
            self.width = width; self.height = height; self.breaks = breaks
        }

        /// The answer of `measureScript`.
        public init(measured value: Any?) throws {
            guard let value = value as? [String: Any], let width = value["width"] as? Double, let height = value["height"] as? Double,
                  width > 0, height > 0 else { throw CocoaError(.fileReadCorruptFile) }
            self.init(width: width, height: height, breaks: (value["breaks"] as? [Double] ?? []).map { CGFloat($0) })
        }

        /// The parts, top to bottom. A cut falls after a block in the lower half of a part; a block
        /// taller than that is cut at the limit.
        public func tiles(limit: CGFloat = NoteImage.tileLimit) -> [CGRect] {
            var tiles: [CGRect] = []
            var top: CGFloat = 0
            while top < height {
                var end = height
                if height - top > limit {
                    end = breaks.filter { $0 > top + limit / 2 && $0 <= top + limit }.max() ?? top + limit
                }
                tiles.append(CGRect(x: 0, y: top, width: width, height: end - top))
                top = end
            }
            return tiles
        }
    }

    /// `<stem>.jpg`, or `<stem> 1.jpg` … for a note in several parts. `taken` holds the names other
    /// notes of the export use (`AttachmentFiles.fileSystemKey`); numbered parts that would meet one
    /// of them move to `<stem> (2) 1.jpg` ….
    public static func fileNames(stem: String, count: Int, taken: Set<String> = []) -> [String] {
        guard count > 1 else { return [stem + ".jpg"] }
        var base = stem, attempt = 1
        while true {
            let names = (1...count).map { "\(base) \($0).jpg" }
            if !names.contains(where: { taken.contains(AttachmentFiles.fileSystemKey($0)) }) { return names }
            attempt += 1
            base = "\(stem) (\(attempt))"
        }
    }

    /// The first page of `pdf` at `scale` pixels per point, on white where the page paints nothing.
    public static func jpeg(fromPDF pdf: Data, scale: CGFloat = NoteImage.scale) throws -> Data {
        guard let provider = CGDataProvider(data: pdf as CFData), let document = CGPDFDocument(provider),
              let page = document.page(at: 1) else { throw CocoaError(.fileReadCorruptFile) }
        let box = page.getBoxRect(.mediaBox)
        let width = Int((box.width * scale).rounded()), height = Int((box.height * scale).rounded())
        guard width > 0, height > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        let out = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return out as Data
    }
}
