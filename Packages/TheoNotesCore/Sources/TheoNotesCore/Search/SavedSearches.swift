// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB

/// A search kept as a sidebar item: its query text in the search language (tags and filters are part of
/// the text, `#work -#done`) under a name the person chose.
public struct SavedSearch: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var query: String

    public init(id: String = UUID().uuidString.lowercased(), name: String, query: String) {
        self.id = id
        self.name = name
        self.query = query
    }
}

public enum SavedSearchError: Error, Equatable, Sendable {
    case emptyName
    case emptyQuery
    case notFound(String)
}

extension SettingKey where Value == [SavedSearch] {
    /// Saved searches, newest last. Device-local for now: syncing a new setting key needs a change to the
    /// sync capture triggers (a migration), and older app versions refuse setting keys they do not know.
    public static var savedSearches: SettingKey<[SavedSearch]> { .init("savedSearches", default: []) }
}

/// The saved searches of a library, kept in the `setting` table as JSON (no schema of their own).
/// Every change reads and writes in one transaction, so two processes cannot lose each other's edit.
public struct SavedSearches: Sendable {
    private let db: AppDatabase

    public init(db: AppDatabase) { self.db = db }

    public func list() throws -> [SavedSearch] {
        try db.pool.read { try Self.load($0) }
    }

    /// The search with this id, else the first with this name (case-insensitive).
    public func find(_ reference: String) throws -> SavedSearch? {
        let all = try list()
        return all.first { $0.id == reference }
            ?? all.first { $0.name.compare(reference, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    @discardableResult
    public func add(name: String, query: String) throws -> SavedSearch {
        let name = Self.cleaned(name), query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw SavedSearchError.emptyName }
        guard !query.isEmpty else { throw SavedSearchError.emptyQuery }
        let created = SavedSearch(name: name, query: query)
        try db.pool.write { db in try Self.store(Self.load(db) + [created], in: db) }
        return created
    }

    public func rename(id: String, to name: String) throws {
        let name = Self.cleaned(name)
        guard !name.isEmpty else { throw SavedSearchError.emptyName }
        try update(id: id) { $0.name = name }
    }

    public func delete(id: String) throws {
        try db.pool.write { db in
            var all = try Self.load(db)
            guard all.contains(where: { $0.id == id }) else { throw SavedSearchError.notFound(id) }
            all.removeAll { $0.id == id }
            try Self.store(all, in: db)
        }
    }

    private func update(id: String, _ change: (inout SavedSearch) -> Void) throws {
        try db.pool.write { db in
            var all = try Self.load(db)
            guard let index = all.firstIndex(where: { $0.id == id }) else { throw SavedSearchError.notFound(id) }
            change(&all[index])
            try Self.store(all, in: db)
        }
    }

    private static func cleaned(_ name: String) -> String {
        name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    private static func load(_ db: Database) throws -> [SavedSearch] {
        let key = SettingKey<[SavedSearch]>.savedSearches
        guard let json = try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [key.name]),
              let all = try? JSONDecoder().decode([SavedSearch].self, from: Data(json.utf8)) else { return key.defaultValue }
        return all
    }

    private static func store(_ all: [SavedSearch], in db: Database) throws {
        let json = String(decoding: try JSONEncoder().encode(all), as: UTF8.self)
        try db.execute(
            sql: "INSERT INTO setting (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            arguments: [SettingKey<[SavedSearch]>.savedSearches.name, json])
    }
}
