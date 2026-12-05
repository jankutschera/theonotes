// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import TheoNotesCore
import Foundation
import Testing
import UIKit
@testable import BaerchenIOS

@Suite(.serialized) @MainActor struct MobileXCallbackFileTests {
    @Test(arguments: [("blob.bin", 1_000), ("blob.bin", 4_096), ("photo.png", 4_096), ("photo.png", 300_000), ("notes.txt", 40_000)])
    func createWithAFileSucceedsInAWindow(filename: String, size: Int) async throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let library = try MobileLibrary(paths: paths)
        let navigation = MobileSceneNavigation(), editor = MobileEditor(library: library)
        editor.sceneNavigation = navigation
        try library.registerScene(id: navigation.id, editor: editor, navigation: navigation, observation: nil, activity: .active)
        defer {
            try? editor.closeForPrivacy(); try? library.close(); MobileAutomationToken.revoke(paths)
            try? FileManager.default.removeItem(at: paths.root)
        }
        var callbacks: [URL] = []
        let controller = MobileXCallbackController(library: library, openURL: { callbacks.append($0) })
        let bytes = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 131) })
        var url = URLComponents(string: "theonotes://x-callback-url/create")!
        url.queryItems = [
            URLQueryItem(name: "title", value: "File"), URLQueryItem(name: "filename", value: filename),
            URLQueryItem(name: "file", value: bytes.base64EncodedString()),
            URLQueryItem(name: "x-success", value: "shortcuts://success"), URLQueryItem(name: "x-error", value: "shortcuts://error"),
        ]
        await controller.handle(url.url!)
        #expect(library.errorMessage == nil)
        #expect(callbacks.map(\.host) == ["success"], "\(callbacks)")
        try await library.closeAfterStopping()
    }
}
