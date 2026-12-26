// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore

/// The editor column: the focused note, or "No Note Selected". The web view stays in the
/// hierarchy (hidden) so switching notes never reloads the editor bundle. The column is opaque
/// content in the theme's background colour, behind the web view and the empty state.
struct EditorPane: View {
    let state: MainWindowState
    @Environment(\.shellPalette) private var palette
    @State private var confirmDiscardBrowserText = false
    @State private var browserDiscardToken: EditorBridgeController.BrowserDiscardToken?
    @AppStorage(FormattingBar.shownKey) private var showsFormattingBar = true
    @State private var titles: TitleSuggestionModel?

    private var hasNote: Bool { state.model.focusedNoteID != nil }
    /// A locked note while the vault is locked: the lock view stands in for the editor.
    private var lockedNoteId: String? { state.editor.status.lockedNoteId }

    var body: some View {
        let showsEditor = hasNote && lockedNoteId == nil
        EditorWebView(controller: state.editor)
            .opacity(showsEditor ? 1 : 0)
            .allowsHitTesting(showsEditor)
            .accessibilityHidden(!showsEditor)
            .overlay {
                if let lockedNoteId {
                    LockedNotePane(environment: state.model.environment, noteId: lockedNoteId)
                        .id(lockedNoteId)
                } else if !hasNote {
                    ContentUnavailableView {
                        Label("No Note Selected", systemImage: "doc.text")
                            .foregroundStyle(palette.text)
                    } description: {
                        Text("Select a note or start a new one.")
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let titles { TitleSuggestionBanner(model: titles) }
            }
            .formattingBar(state, isShown: hasNote && showsFormattingBar)
            .editorExtraBars(state)
            .openNoteActivity(state.model.environment, noteID: lockedNoteId == nil ? state.model.focusedNoteID : nil)
            .background(palette.background)
            .overlay(alignment: .top) {
                if let message = state.editor.status.recoveryError {
                    VStack {
                        Text(message).font(.callout)
                        HStack {
                            Button("Retry") { state.editor.retryBrowserRecovery() }
                            Button("Discard Unsaved Text…") {
                                browserDiscardToken = state.editor.browserDiscardToken
                                confirmDiscardBrowserText = browserDiscardToken != nil
                            }
                        }
                    }.padding().background(palette.background)
                }
            }
            .alert("Discard unsaved text?", isPresented: $confirmDiscardBrowserText) {
                Button("Discard Unsaved Text", role: .destructive) {
                    if let token = browserDiscardToken {
                        state.editor.discardBrowserTextAfterConfirmation(token)
                        state.showFocusedNote()
                    }
                    browserDiscardToken = nil
                }
                Button("Keep Note Open", role: .cancel) {}
            } message: { Text("The unsaved text could not be saved. If you discard it, that text will be lost.") }
            .onChange(of: state.model.focusedNoteID, initial: true) { state.showFocusedNote() }
            .onAppear { startTitleSuggestions() }
            .onDisappear { titles?.setEnabled(false); titles = nil }
            .toolbar {
                ToolbarItem(placement: .primaryAction) { NoteTypeToolbarMenu(model: state.model) }
                ToolbarItem(placement: .primaryAction) { InfoToolbarButton(info: state.info) }
                ToolbarItem(placement: .primaryAction) { NoteActionsToolbarMenu(state: state) }
            }
    }

    /// Offers a title for an untitled note; the setting is read on each look, so turning it off
    /// takes effect without a restart.
    private func startTitleSuggestions() {
        guard titles == nil else { return }
        let editor = state.editor
        let environment = state.model.environment
        let model = TitleSuggestionModel(
            snapshot: {
                guard (try? TheoNotesCore.Settings(db: environment.database).value(.onDeviceIntelligence)) ?? true,
                      editor.status.isEditable, editor.status.lockedNoteId == nil,
                      let session = editor.session, !session.wasOriginallyLocked else { return nil }
                return .init(noteId: session.noteId, text: TextNormalization.normalizeLineEndings(session.text))
            },
            apply: { noteId, at, text in
                guard editor.session?.noteId == noteId else { return }
                editor.apply(.replaceRange, args: [
                    "from": .int(at), "to": .int(at), "expect": .string(""), "text": .string(text),
                    "keepSelection": .bool(true),
                ])
            })
        model.setEnabled(true)
        titles = model
    }
}
