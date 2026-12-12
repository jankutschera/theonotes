// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// The person's choice of formatting-bar controls: which show and in what order. The platforms own the
/// catalogue of controls (ids and default order); this holds only the deviation from it, so the empty layout
/// is exactly today's bar and a control added by a later version shows up at its default place.
public struct ToolbarLayout: Codable, Equatable, Sendable {
    public struct Entry: Equatable, Sendable, Identifiable {
        public let id: String
        public var isShown: Bool
    }

    /// Control ids in the person's order; ids the catalogue lacks are ignored, ids it adds are appended.
    public private(set) var order: [String]
    public private(set) var hidden: [String]

    public init() { order = []; hidden = [] }

    private enum CodingKeys: String, CodingKey { case order, hidden }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        order = try c.decodeIfPresent([String].self, forKey: .order) ?? []
        hidden = try c.decodeIfPresent([String].self, forKey: .hidden) ?? []
    }

    /// Every catalogue control in display order, with whether it shows. `locked` controls always show.
    public func entries(defaults: [String], locked: Set<String> = []) -> [Entry] {
        let known = Set(defaults)
        var seen = Set<String>()
        let ids = (order + defaults).filter { known.contains($0) && seen.insert($0).inserted }
        let off = Set(hidden)
        return ids.map { Entry(id: $0, isShown: locked.contains($0) || !off.contains($0)) }
    }

    /// The controls to draw, in order.
    public func shown(defaults: [String], locked: Set<String> = []) -> [String] {
        entries(defaults: defaults, locked: locked).filter(\.isShown).map(\.id)
    }

    public func isDefault(defaults: [String]) -> Bool {
        let all = entries(defaults: defaults)
        return all.map(\.id) == defaults && all.allSatisfy(\.isShown)
    }

    public mutating func move(from source: IndexSet, to destination: Int, defaults: [String]) {
        var ids = entries(defaults: defaults).map(\.id)
        let moving = source.sorted().map { ids[$0] }
        let before = source.filter { $0 < destination }.count
        for index in source.sorted(by: >) { ids.remove(at: index) }
        ids.insert(contentsOf: moving, at: destination - before)
        store(order: ids, defaults: defaults)
    }

    public mutating func setShown(_ id: String, _ shown: Bool, defaults: [String], locked: Set<String> = []) {
        guard defaults.contains(id), shown || !locked.contains(id) else { return }
        var off = Set(hidden); if shown { off.remove(id) } else { off.insert(id) }
        hidden = defaults.filter(off.contains)
        store(order: entries(defaults: defaults).map(\.id), defaults: defaults)
    }

    public mutating func reset() { self = ToolbarLayout() }

    private mutating func store(order ids: [String], defaults: [String]) {
        order = ids
        if isDefault(defaults: defaults) { reset() }
    }
}
