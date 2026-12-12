// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

extension SettingKey where Value == String {
    /// The template note the daily note starts from: the id of a template note, "" for none.
    /// Device-local: it is not in the sync allowlist (adding it needs a capture-trigger migration).
    public static var dailyNoteTemplate: SettingKey<String> { .init("dailyNoteTemplate", default: "") }
}

/// The daily note: one note per day, titled with the date in the person's locale, found by that
/// title and created from the chosen template (or empty) when the day has none yet.
public enum DailyNote {
    /// The long date in `locale` and `calendar` ("December 12, 2026", "12. Dezember 2026").
    public static func title(for date: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    /// The text of a new daily note. The template's placeholders expand with `{{title}}` set to the date,
    /// so a template that starts `# {{title}}` is used as it is; any other template gets the date as its
    /// title line first (the note must be findable by its title tomorrow). Without a template the note is
    /// the title line and an empty line, caret on it.
    public static func text(
        title: String, templateText: String?, context: TemplateContext
    ) -> (text: String, caretOffset: Int?) {
        let heading = "# " + title.replacingOccurrences(of: "\n", with: " ")
        guard let templateText else { return (heading + "\n\n", heading.utf16.count + 2) }
        var context = context
        context.title = title
        let result = Templates.instantiate(templateText: templateText, context: context)
        if CanonicalKey.make(NoteParser.metadata(for: result.text).title) == CanonicalKey.make(title) {
            return (result.text, result.caretOffset)
        }
        let prefix = heading + "\n\n"
        return (prefix + result.text, (result.caretOffset ?? result.text.utf16.count) + prefix.utf16.count)
    }
}

/// What `NoteStore.dailyNote` found or made.
public struct DailyNoteResult: Sendable {
    public var note: Note
    /// The note did not exist and was made now.
    public var created: Bool
    /// For a created note: where its editor starts (UTF-16).
    public var caretOffset: Int?
}

extension NoteStore {
    /// Today's note: the note titled with `DailyNote.title` (Notes or Archive, newest first), else a new one
    /// from `templateId`'s text. A template that is gone, locked or no longer tagged gives an empty daily note.
    /// `create: false` only looks (nil when the day has no note).
    public func dailyNote(
        now: Date = .now, calendar: Calendar = .current, locale: Locale = .current, templateId: String? = nil,
        create: Bool = true
    ) throws -> DailyNoteResult? {
        let title = DailyNote.title(for: now, calendar: calendar, locale: locale)
        if let id = try noteId(forWikiTitle: title), let note = try note(id: id) {
            return DailyNoteResult(note: note, created: false, caretOffset: nil)
        }
        guard create else { return nil }
        let templateText: String? = try templateId.flatMap { id in
            guard !id.isEmpty, try db.pool.read({ try Templates.list(db: $0).contains { $0.id == id } }),
                  let template = try note(id: id), !template.isLocked else { return nil }
            return template.text
        }
        let context = TemplateContext(now: now, calendar: calendar, locale: locale)
        let (text, caret) = DailyNote.text(title: title, templateText: templateText, context: context)
        let note = try self.create(text: text, now: now)
        return DailyNoteResult(note: note, created: true, caretOffset: caret)
    }
}
