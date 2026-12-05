// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import UniformTypeIdentifiers

/// What "Put images inside the file" may turn into a `data:` URI.
public enum ImageEmbedding {
    /// The largest file embedded; a bigger one stays next to the document.
    public static let limit = 10 * 1024 * 1024

    private static let markdownTypes: [UTType: String] = [
        .png: "image/png", .jpeg: "image/jpeg", .gif: "image/gif", .webP: "image/webp", .svg: "image/svg+xml",
    ]

    /// The MIME type of a file a Markdown reader shows from a `data:` URI (HEIC and the rest stay files).
    static func markdownType(of filename: String) -> String? {
        UTType(filenameExtension: (filename as NSString).pathExtension).flatMap { markdownTypes[$0] }
    }
}
