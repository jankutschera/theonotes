// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

@Suite struct DailyNoteTests {
    let tmp: TempPaths
    let store: NoteStore
    let calendar: Calendar
    let en = Locale(identifier: "en_US")
    let de = Locale(identifier: "de_DE")
    // 2026-12-12 10:00 UTC
    let day1 = Date(timeIntervalSince1970: 1_797_069_600)
    let day2 = Date(timeIntervalSince1970: 1_797_069_600 + 86_400)

    init() throws {
        tmp = try TempPaths()
        store = NoteStore(db: try AppDatabase.inMemory(), notifier: nil, paths: tmp.paths)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        self.calendar = calendar
    }

    private func daily(_ now: Date, locale: Locale? = nil, template: String? = nil, create: Bool = true) throws -> DailyNoteResult? {
        try store.dailyNote(now: now, calendar: calendar, locale: locale ?? en, templateId: template, create: create)
    }

    @Test func testTitleFollowsTheLocale() {
        #expect(DailyNote.title(for: day1, calendar: calendar, locale: en) == "December 12, 2026")
        #expect(DailyNote.title(for: day1, calendar: calendar, locale: de) == "12. Dezember 2026")
    }

    @Test func testCreatesOnceThenOpensTheSameNote() throws {
        let first = try #require(try daily(day1))
        #expect(first.created && first.note.title == "December 12, 2026")
        let again = try #require(try daily(day1.addingTimeInterval(3_600)))
        #expect(!again.created && again.note.id == first.note.id)
        let next = try #require(try daily(day2))
        #expect(next.created && next.note.id != first.note.id && next.note.title == "December 13, 2026")
    }

    @Test func testCreateFalseOnlyLooks() throws {
        #expect(try daily(day1, create: false) == nil)
        #expect(try store.allNotes(location: .notes).isEmpty)
        let made = try #require(try daily(day1))
        #expect(try daily(day1, create: false)?.note.id == made.note.id)
    }

    @Test func testTemplateWithTitlePlaceholderIsUsedAsIs() throws {
        let template = try store.create(text: "# {{title}}\n#template\n\n## Plan\n{{cursor}}\n## Done", now: day1)
        let result = try #require(try daily(day1, template: template.id))
        #expect(result.note.title == "December 12, 2026")
        #expect(result.note.text.contains("## Plan"))
        #expect(!result.note.text.contains("#template"))
        let caret = try #require(result.caretOffset)
        #expect((result.note.text as NSString).substring(to: caret).hasSuffix("## Plan\n"))
        #expect(try daily(day1)?.note.id == result.note.id)
    }

    @Test func testTemplateWithoutTitleGetsTheDateAsTitle() throws {
        let template = try store.create(text: "# Journal\n#template\n- [ ] Review", now: day1)
        let result = try #require(try daily(day1, template: template.id))
        #expect(result.note.title == "December 12, 2026")
        #expect(result.note.text.hasPrefix("# December 12, 2026\n\n# Journal"))
        #expect(try daily(day1)?.note.id == result.note.id)
    }

    @Test func testMissingOrLockedTemplateFallsBackToAnEmptyNote() throws {
        let result = try #require(try daily(day1, template: "no-such-template"))
        #expect(result.note.text == "# December 12, 2026\n\n")
        #expect(result.caretOffset == result.note.text.utf16.count)
    }
}
