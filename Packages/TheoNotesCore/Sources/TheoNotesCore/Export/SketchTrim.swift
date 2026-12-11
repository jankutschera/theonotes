// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A sketch is stored at its full canvas size. Exports show only the inked rows plus a margin;
/// the stored file is never changed, only the copy that goes into the export. Keep `margin` and
/// the filename rule in step with `SKETCH_MARGIN_PX` and `isSketchFilename` in attachments.ts.
public enum SketchTrim {
    public static let margin = 12

    /// App-named sketches: `Sketch.png`, `Sketch 2.png`, ...
    public static func isSketchName(_ filename: String) -> Bool {
        filename.range(of: #"^Sketch( \d+)?\.png$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The rows to keep, or nil when there is nothing to trim (no ink, or ink fills the image).
    public static func rows(inkRows: [Bool], margin: Int = margin) -> Range<Int>? {
        guard let first = inkRows.firstIndex(of: true), let last = inkRows.lastIndex(of: true) else { return nil }
        let kept = max(0, first - margin)..<min(inkRows.count, last + 1 + margin)
        return kept.count >= inkRows.count ? nil : kept
    }

    /// `data` cropped for export, or `data` itself when it is not a sketch or cannot be trimmed.
    public static func trimmed(_ data: Data, filename: String) -> Data {
        guard isSketchName(filename),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width > 0, image.height > 0, image.width <= 8192, image.height <= 8192,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                  bytesPerRow: image.width * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let pixels = context.data else { return data }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = pixels.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
        let inkRows = (0..<image.height).map { y in
            (0..<image.width).contains { x in bytes[(y * image.width + x) * 4 + 3] > 8 }
        }
        guard let kept = rows(inkRows: inkRows),
              let cropped = image.cropping(to: CGRect(x: 0, y: kept.lowerBound, width: image.width, height: kept.count)) else { return data }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return data }
        CGImageDestinationAddImage(destination, cropped, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : data
    }
}
