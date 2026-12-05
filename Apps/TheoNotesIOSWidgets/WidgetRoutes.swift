// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
#if !THEONOTES_WIDGET_EXTENSION
import TheoNotesCore
#endif

enum WidgetCaptureAction: String, CaseIterable, Codable, Sendable {
    case thought, voice, newNote, newTodo, scan, search
    var title: String {
        switch self {
        case .thought: "Thought"
        case .voice: "Voice"
        case .newNote: "New Note"
        case .newTodo: "New To-Do"
        case .scan: "Scan Document"
        case .search: "Search"
        }
    }
    var symbol: String {
        switch self {
        case .thought: "lightbulb"
        case .voice: "mic"
        case .newNote: "square.and.pencil"
        case .newTodo: "checklist"
        case .scan: "doc.viewfinder"
        case .search: "magnifyingglass"
        }
    }
    func url() -> URL {
        #if os(macOS)
        // The Mac app answers its x-callback links; a widget there only opens a new note, a new to-do or the notes list.
        switch self {
        case .search: WidgetRoutes.openApp()
        case .newTodo: WidgetRoutes.xCallback("create", [.init(name: "text", value: "- [ ] "), .init(name: "edit", value: "yes")])
        case .newNote, .thought, .voice, .scan:
            WidgetRoutes.xCallback("create", [.init(name: "text", value: "# "), .init(name: "edit", value: "yes")])
        }
        #else
        WidgetRoutes.url([URLQueryItem(name: "action", value: rawValue)])
        #endif
    }
}

enum WidgetRoutes {
    static var scheme: String {
        let configured = Bundle.main.object(forInfoDictionaryKey: "THEONOTES_URLScheme") as? String
        let registered = (Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])?
            .compactMap { $0["CFBundleURLSchemes"] as? [String] }.flatMap { $0 }.first
        let value = configured ?? registered ?? "theonotes-unconfigured"
        return value.isEmpty || value.contains("$(") ? "theonotes-unconfigured" : value
    }
    static func url(_ items: [URLQueryItem]) -> URL {
        var value = URLComponents(); value.scheme = scheme; value.host = "widget"; value.queryItems = items
        return value.url! // Constant scheme/host and URLQueryItem escape every supplied value.
    }
    /// Pure app opening: no capture action and no persisted delivery identity.
    static func openApp() -> URL {
        #if os(macOS)
        return xCallback("search", [])
        #else
        var value = URLComponents(); value.scheme = scheme; value.host = "widget"
        return value.url!
        #endif
    }
    #if os(macOS)
    static func xCallback(_ action: String, _ items: [URLQueryItem]) -> URL {
        var value = URLComponents(); value.scheme = scheme; value.host = "x-callback-url"; value.path = "/" + action
        if !items.isEmpty { value.queryItems = items }
        return value.url!
    }
    #endif
    static func nextUp(snapshot: WidgetSnapshot?, at date: Date) -> URL {
        guard let snapshot, !snapshot.redacted,
              let entry = snapshot.nextUpEntry(at: date), entry.state == .candidate,
              let noteID = entry.noteId else { return openApp() }
        return note(noteID, libraryID: snapshot.libraryID)
    }
    static func nextUpTitle(snapshot: WidgetSnapshot?, at date: Date) -> String {
        guard let snapshot, let entry = snapshot.nextUpEntry(at: date) else { return "Open Theo Notes" }
        if snapshot.redacted || entry.state == .locked { return "Open Theo Notes" }
        return entry.state == .candidate ? (entry.title ?? "Next Up") : "Nothing next"
    }
    static func nextUpSymbol(snapshot: WidgetSnapshot?, at date: Date) -> String {
        guard let snapshot, let entry = snapshot.nextUpEntry(at: date) else { return "note.text" }
        if snapshot.redacted || entry.state == .locked { return "lock" }
        guard entry.state == .candidate else { return "note.text" }
        return entry.kind == "reminder" ? "bell" : entry.kind == "todo" ? "checklist" : "lightbulb"
    }
    static func lastOpened(snapshot: WidgetSnapshot?) -> URL {
        guard let snapshot, !snapshot.redacted, let card = snapshot.lastOpened else { return openApp() }
        return note(card.id, libraryID: snapshot.libraryID)
    }
    static func lastOpenedSymbol(snapshot: WidgetSnapshot?) -> String { snapshot?.redacted == true ? "lock" : "note.text" }
    static func note(_ id: String, libraryID: String) -> URL {
        #if os(macOS)
        // One library per Mac app: an id another library published is simply not found.
        xCallback("open-note", [.init(name: "id", value: id)])
        #else
        url([.init(name: "note", value: id), .init(name: "library", value: libraryID)])
        #endif
    }
}
