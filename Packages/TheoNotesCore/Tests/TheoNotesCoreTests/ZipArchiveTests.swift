// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
import ZIPFoundation
@testable import TheoNotesCore

@Suite struct ZipArchiveTests {
    @Test func entriesAreStoredInOrderAndReadBackByAnotherReader() throws {
        let data = ZipArchive.data(entries: [("mimetype", Data("application/epub+zip".utf8)), ("dir/b.xml", Data("<b/>".utf8))])
        let archive = try Archive(data: data, accessMode: .read)
        #expect(archive.map(\.path) == ["mimetype", "dir/b.xml"])
        var bytes = Data()
        _ = try archive.extract(try #require(archive["dir/b.xml"])) { bytes += $0 }
        #expect(bytes == Data("<b/>".utf8))
        // Stored, not compressed: the first entry's bytes sit right after its header and name.
        #expect(data.subdata(in: 38..<58) == Data("application/epub+zip".utf8))
        #expect(ZipArchive.data(entries: [("a", Data("x".utf8))]) == ZipArchive.data(entries: [("a", Data("x".utf8))]))
    }
}
