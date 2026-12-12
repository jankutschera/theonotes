// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// Folder sync's setting, per Mac: `<library>/FolderSync/config.json` (not in the database, so it never
/// travels to another device with iCloud sync).
public struct FolderSyncConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// Absolute path of the synced folder.
    public var folder: String?

    public init(enabled: Bool = false, folder: String? = nil) {
        self.enabled = enabled
        self.folder = folder
    }

    public static func load(_ paths: AppPaths) -> FolderSyncConfig {
        (try? JSONDecoder().decode(Self.self, from: Data(contentsOf: FolderSyncFiles.config(paths)))) ?? FolderSyncConfig()
    }

    public func save(_ paths: AppPaths) throws {
        try FolderSyncFiles.write(JSONEncoder().encode(self), to: FolderSyncFiles.config(paths))
    }
}

/// What the last run left on both sides, per note id.
struct FolderSyncState: Codable, Equatable {
    struct Entry: Codable, Equatable {
        /// Relative to the folder, `/`-separated.
        var path: String
        var fileHash: String
        var noteHash: String
        var title: String
    }

    /// The folder this state belongs to; another folder starts from an empty state.
    var folder: String
    var entries: [String: Entry] = [:]
    var lastRun: Date?
    var lastReport: FolderSyncReport?

    static func load(_ paths: AppPaths, folder: String) -> FolderSyncState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let state = try? decoder.decode(Self.self, from: Data(contentsOf: FolderSyncFiles.state(paths))),
              state.folder == folder else { return FolderSyncState(folder: folder) }
        return state
    }

    func save(_ paths: AppPaths) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try FolderSyncFiles.write(encoder.encode(self), to: FolderSyncFiles.state(paths))
    }
}

enum FolderSyncFiles {
    static func directory(_ paths: AppPaths) -> URL { paths.root.appendingPathComponent("FolderSync", isDirectory: true) }
    static func config(_ paths: AppPaths) -> URL { directory(paths).appendingPathComponent("config.json") }
    static func state(_ paths: AppPaths) -> URL { directory(paths).appendingPathComponent("state.json") }

    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// An exclusive, non-blocking lock on `FolderSync/run.lock`, held until `release`; nil when another
    /// process or thread holds it.
    static func lock(_ paths: AppPaths) throws -> Int32? {
        let url = directory(paths).appendingPathComponent("run.lock")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    static func release(_ fd: Int32) {
        flock(fd, LOCK_UN)
        close(fd)
    }
}
