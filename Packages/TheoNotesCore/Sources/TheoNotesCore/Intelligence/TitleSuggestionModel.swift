// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Observation

/// Watches the open note and offers a title for an untitled one. The suggestion is never written
/// until the user accepts it; dismissing it keeps it away until the note has grown by half again.
@MainActor @Observable
public final class TitleSuggestionModel {
    public struct Shown: Equatable, Sendable {
        public var noteId: String
        public var title: String
    }

    /// What the host's editor shows right now; nil while no editable, unlocked note is open.
    public struct Snapshot: Sendable {
        public var noteId: String
        public var text: String
        public init(noteId: String, text: String) {
            self.noteId = noteId
            self.text = text
        }
    }

    public private(set) var shown: Shown?

    private let generator: any TitleGenerating
    private let snapshot: @MainActor () -> Snapshot?
    private let apply: @MainActor (_ noteId: String, _ at: Int, _ text: String) -> Void
    private let idle: Duration
    private var dismissed: [String: Int] = [:]
    private var loop: Task<Void, Never>?

    public init(
        generator: any TitleGenerating = SystemTitleGenerator(),
        idle: Duration = .seconds(2),
        snapshot: @escaping @MainActor () -> Snapshot?,
        apply: @escaping @MainActor (_ noteId: String, _ at: Int, _ text: String) -> Void
    ) {
        self.generator = generator
        self.idle = idle
        self.snapshot = snapshot
        self.apply = apply
    }

    /// Starts or stops watching; `enabled` is the user's setting. Nothing runs where the model is
    /// unavailable.
    public func setEnabled(_ enabled: Bool) {
        loop?.cancel()
        loop = nil
        shown = nil
        guard enabled, generator.isAvailable else { return }
        loop = Task { [weak self] in await self?.watch() }
    }

    public func accept() {
        guard let shown, let current = snapshot(), current.noteId == shown.noteId else { return }
        let change = TitleSuggestion.insertion(of: shown.title, in: current.text)
        self.shown = nil
        apply(shown.noteId, change.at, change.text)
    }

    public func dismiss() {
        guard let shown else { return }
        dismissed[shown.noteId] = snapshot()?.text.count ?? 0
        self.shown = nil
    }

    private func watch() async {
        var lastText: String?
        while !Task.isCancelled {
            try? await Task.sleep(for: idle)
            guard let current = snapshot() else { shown = nil; lastText = nil; continue }
            // Only after the text held still for one idle period.
            let settled = lastText == current.text
            lastText = current.text
            if let shown, shown.noteId != current.noteId || !TitleSuggestion.isEligible(current.text) { self.shown = nil }
            guard settled, shown == nil, TitleSuggestion.isEligible(current.text) else { continue }
            if let floor = dismissed[current.noteId], current.text.count < floor + floor / 2 { continue }
            guard let title = try? await generator.title(for: current.text), !Task.isCancelled else { continue }
            // The note may have changed while the model worked.
            guard let after = snapshot(), after.noteId == current.noteId, after.text == current.text else { continue }
            shown = Shown(noteId: current.noteId, title: title)
        }
    }
}
