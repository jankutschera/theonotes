// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import TheoNotesCore
import UIKit

/// What a reminder is about: one line of a note, or the whole note.
struct MobileReminderTarget: Equatable {
    let noteId: String
    /// Nil for the whole note.
    var anchor: LineAnchor?
    /// The line as the reminder will show it.
    var linePreview: String?

    /// The caret's line, or the whole note when the note is locked (it takes no line reminder), the
    /// caret is unknown, or the line is empty.
    static func resolve(note: Note, caret: Int?) -> MobileReminderTarget {
        guard !note.isLocked, let caret, let anchor = LineAnchor.at(utf16Offset: caret, in: note.text),
              let line = LineAnchor.lineText(anchor.line, in: note.text), !FocusClock.displayLine(line).isEmpty
        else { return MobileReminderTarget(noteId: note.id) }
        return MobileReminderTarget(noteId: note.id, anchor: anchor, linePreview: FocusClock.displayLine(line))
    }
}

/// Note Actions ▸ Remind Me…: the line or the note, and a time.
struct MobileReminderSheet: View {
    let library: MobileLibrary
    let target: MobileReminderTarget
    @Environment(\.dismiss) private var dismiss
    @State private var wholeNote: Bool
    @State private var fireAt = PingTime.defaultFireDate(now: .now, calendar: .current)
    @State private var saving = false
    @State private var notificationsOff = false
    @State private var error: String?

    init(library: MobileLibrary, target: MobileReminderTarget) {
        self.library = library; self.target = target
        _wholeNote = State(initialValue: target.anchor == nil)
    }

    /// Reminders stay on the device that made them (they are not synced), so each says where it rings.
    static var deviceCaption: String {
        "Only this \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") reminds you. Reminders are not synced."
    }

    /// "Today" only while 09:00 is still ahead.
    static func nineTitle(now: Date, calendar: Calendar = .current) -> String {
        let fire = PingTime.defaultFireDate(now: now, calendar: calendar)
        return (calendar.isDate(fire, inSameDayAs: now) ? "Today " : "Tomorrow ") + MobileReminderCategory.nineOClock(calendar: calendar)
    }

    var body: some View {
        MobileSheetChrome(title: "Remind Me", leading: {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        }, trailing: {
            Button { save() } label: { MobileProminentLabel("Set") }
                .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                .disabled(saving || fireAt <= .now).accessibilityIdentifier("set-reminder")
        }) {
            Form {
                if target.anchor != nil {
                    Section {
                        Picker("About", selection: $wholeNote) {
                            Text("This Line").tag(false)
                            Text("Whole Note").tag(true)
                        }.pickerStyle(.segmented).labelsHidden()
                        if !wholeNote, let preview = target.linePreview {
                            Text(preview).foregroundStyle(.secondary).lineLimit(2).privacySensitive()
                        }
                    }
                }
                Section {
                    DatePicker("When", selection: $fireAt, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                    Button("In 5 Minutes") { fireAt = PingTime.inFiveMinutes(now: .now) }
                    Button("In 1 Hour") { fireAt = PingTime.inOneHour(now: .now) }
                    // The sheet can stay open across 09:00: the label is read from the clock.
                    TimelineView(.everyMinute) { context in
                        Button(Self.nineTitle(now: context.date)) { fireAt = PingTime.defaultFireDate(now: .now, calendar: .current) }
                    }
                } footer: {
                    Text(error ?? Self.deviceCaption)
                }
            }
        }
        .alert("Notifications Are Off", isPresented: $notificationsOff) {
            Button("OK") { dismiss() }
        } message: {
            Text("The reminder is saved. Allow notifications for Theo Notes in Settings to be told when it is due.")
        }
    }

    private func save() {
        guard let reminders = library.reminders else { return }
        saving = true
        Task {
            do {
                let outcome = try await reminders.setReminder(noteId: target.noteId, anchor: wholeNote ? nil : target.anchor, fireAt: fireAt)
                if outcome == .notificationsOff { notificationsOff = true } else { dismiss() }
            } catch {
                self.error = "The reminder could not be saved."
                saving = false
            }
        }
    }
}
