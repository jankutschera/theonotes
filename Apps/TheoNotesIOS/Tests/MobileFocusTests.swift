// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
import TheoNotesCore
import UIKit
import UserNotifications
@testable import BaerchenIOS

/// A notification center in memory: nothing here can show a real notification.
@MainActor final class FakeMobileNotificationCenter: MobileNotificationCenterClient {
    private(set) var pending: [String: PlannedNotification] = [:]
    var delivered: [String] = []
    var authorized = true
    private(set) var authorizationRequests = 0

    func requestAuthorization() async -> Bool { authorizationRequests += 1; return authorized }
    func isAuthorized() async -> Bool { authorized }
    func pendingIdentifiers() async -> Set<String> { Set(pending.keys) }
    func deliveredIdentifiers() async -> [String] { delivered }
    func removePending(_ ids: [String]) { ids.forEach { pending[$0] = nil } }
    func removeDelivered(_ ids: [String]) { delivered.removeAll { ids.contains($0) } }
    func add(_ notification: PlannedNotification, identifier: String) async throws { pending[identifier] = notification }
    func registerCategories() {}
    var requests: [PlannedNotification] { pending.values.sorted { $0.fireAt < $1.fireAt } }
}

/// 1.3 wave 3, iPhone and iPad: Note History, reminders, Next Up (C4) and gestures (C16).
@Suite(.serialized) @MainActor struct MobileFocusTests {
    private func makeLibrary() throws -> (MobileLibrary, AppPaths) {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        return (try MobileLibrary(paths: paths), paths)
    }
    private func clean(_ library: MobileLibrary, _ paths: AppPaths) {
        try? library.close(); try? FileManager.default.removeItem(at: paths.root)
    }
    private func reminders(_ library: MobileLibrary) -> FakeMobileNotificationCenter {
        let center = FakeMobileNotificationCenter()
        library.reminders = MobileNotificationScheduler(library: library, center: center)
        return center
    }
    private var later: Date { Date.now.addingTimeInterval(3600) }

    @Test func leavingANoteRecordsItsTextOnce() throws {
        let (library, paths) = try makeLibrary(); defer { clean(library, paths) }
        let note = try library.store.create(text: "One")
        let session = try library.session(for: note.id)
        library.recordHistory(of: note.id); library.recordHistory(of: note.id)
        #expect(try library.history(of: note.id).count == 1)
        #expect(try library.historyText(try library.history(of: note.id)[0].id, of: note.id) == session.text)
    }

    @Test func closingTheSessionRecordsHistory() throws {
        let (library, paths) = try makeLibrary(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let note = try library.store.create(text: "Kept")
        _ = try library.session(for: note.id)
        try library.discardSession(note.id)
        #expect(try library.history(of: note.id).map(\.preview) == ["Kept"])
        try library.close()
    }

    @Test func restoringKeepsTheCurrentTextAsAVersion() async throws {
        let (library, paths) = try makeLibrary(); defer { clean(library, paths) }
        let note = try library.store.create(text: "First")
        let old = try #require(try library.store.takeSnapshot(noteId: note.id, text: "First", now: .now.addingTimeInterval(-60)))
        _ = try library.store.updateText(id: note.id, text: "Second", expectedRevision: note.revision)
        let session = try library.session(for: note.id)
        let navigation = MobileSceneNavigation()
        try await library.restoreVersion(old.id, of: note.id, in: navigation)
        #expect(try library.store.note(id: note.id)?.text == "First")
        #expect(session.text == "First")
        #expect(try library.history(of: note.id).compactMap(\.preview) == ["Second", "First"])
    }

    @Test func aReadOnlyNoteIsNotRestored() async throws {
        let (library, paths) = try makeLibrary(); defer { clean(library, paths) }
        let note = try library.store.create(text: "Now")
        let old = try #require(try library.store.takeSnapshot(noteId: note.id, text: "Before", now: .now))
        try library.store.setReadOnly(note.id, readOnly: true)
        await #expect(throws: (any Error).self) { try await library.restoreVersion(old.id, of: note.id, in: MobileSceneNavigation()) }
        #expect(try library.store.note(id: note.id)?.text == "Now")
    }

    @Test func aLockedNotesHistoryNeedsTheVault() async throws {
        let (library, paths) = try makeLibrary(); defer { clean(library, paths) }
        let note = try library.store.create(text: "Secret")
        _ = try library.session(for: note.id)
        try await library.unlockNotes(password: "correct horse", createPassword: true)
        try library.lockNote(note.id)
        #expect(try library.history(of: note.id).map(\.preview) == ["Secret"])
        try library.lockVault()
        #expect(try library.history(of: note.id).isEmpty)
    }

    @Test func permissionIsAskedOnlyWhenAReminderIsSaved() async throws {
        let (library, paths) = try makeLibrary(); defer { clean(library, paths) }
        let center = reminders(library)
        let note = try library.store.create(text: "Title\nbuy milk")
        await library.reminders?.catchUp()
        #expect(center.authorizationRequests == 0)
        let target = try library.reminderTarget(noteID: note.id, caret: 8)
        #expect(target.linePreview == "buy milk")
        let outcome = try await library.reminders?.setReminder(noteId: note.id, anchor: target.anchor, fireAt: later)
        #expect(outcome == .scheduled && center.authorizationRequests == 1)
        #expect(center.requests.map(\.title) == ["Title"] && center.requests.first?.body == "buy milk")
        await library.reminders?.reconcile()
        #expect(center.pending.count == 1)
    }

    @Test func aRefusalKeepsTheReminderAndSchedulesNothing() async throws {
        let (library, paths) = try makeLibrary(); defer { clean(library, paths) }
        let center = reminders(library); center.authorized = false
        let note = try library.store.create(text: "Title")
        let outcome = try await library.reminders?.setReminder(noteId: note.id, anchor: nil, fireAt: later)
        #expect(outcome == .notificationsOff && center.pending.isEmpty)
        #expect(try library.store.pings().count == 1)
    }

    @Test func appLockAndLockedNotesPutNoTextInTheNotification() async throws {
        let (library, paths) = try makeLibrary(); defer { clean(library, paths) }
        let center = reminders(library)
        let note = try library.store.create(text: "Secret title\nsecret line")
        let anchor = try #require(LineAnchor.at(line: 2, in: "Secret title\nsecret line"))
        try await library.reminders?.setReminder(noteId: note.id, anchor: anchor, fireAt: later)
        try await library.setAppLock(true, authenticate: {})
        await library.reminders?.reconcile()
        #expect(center.requests.map(\.title) == [PingPlanner.genericTitle])
        #expect(center.requests.first?.body == PingPlanner.genericBody)
        try await library.setAppLock(false, authenticate: {})
        try await library.unlockNotes(password: "correct horse", createPassword: true)
        try library.lockNote(note.id)
        await library.reminders?.reconcile()
        #expect(center.requests.count == 1 && center.requests.first?.body == nil)
    }

    @Test func aRedactedReminderIsShownInTheForegroundUnderAppLock() async throws {
        let (library, paths) = try makeLibrary(); defer { clean(library, paths) }
        let center = reminders(library)
        let note = try library.store.create(text: "Title\nbuy milk")
        try await library.setAppLock(true, authenticate: {})
        try await library.reminders?.setReminder(noteId: note.id, anchor: nil, fireAt: later)
        let identifier = try #require(center.pending.keys.first)
        #expect(library.reminders?.willPresent(requestIdentifier: identifier) == true)
    }

    @Test func aLibraryWithoutRemindersStillSweepsNotificationsOfAnother() async throws {
        let (library, paths) = try makeLibrary(); defer { clean(library, paths) }
        let center = reminders(library)
        center.delivered = ["reminder:ghost-ping:ghost-note"]
        await library.reminders?.reconcile()
        #expect(center.delivered.isEmpty)
    }

    @Test func aTapOpensTheNoteAtItsLineAndHandlesTheReminder() async throws {
        let (library, paths) = try makeLibrary(); defer { clean(library, paths) }
        let center = reminders(library)
        let note = try library.store.create(text: "Title\nbuy milk")
        let anchor = try #require(LineAnchor.at(line: 2, in: "Title\nbuy milk"))
        try await library.reminders?.setReminder(noteId: note.id, anchor: anchor, fireAt: later)
        let identifier = try #require(center.pending.keys.first)
        await library.reminders?.handle(actionIdentifier: UNNotificationDefaultActionIdentifier, requestIdentifier: identifier)
        #expect(library.selectedID == note.id && library.pendingCaret[note.id] == 6)
        #expect(try library.store.pings().isEmpty && center.pending.isEmpty)
    }

    @Test func aTapWhileAppLockedWaitsForTheUnlock() async throws {
        let (library, paths) = try makeLibrary(); defer { clean(library, paths) }
        let center = reminders(library)
        let note = try library.store.create(text: "Title")
        try await library.setAppLock(true, authenticate: {})
        try await library.reminders?.setReminder(noteId: note.id, anchor: nil, fireAt: later)
        let identifier = try #require(center.pending.keys.first)
        library.lockApplication()
        await library.reminders?.handle(actionIdentifier: UNNotificationDefaultActionIdentifier, requestIdentifier: identifier)
        #expect(library.selectedID == nil && library.reminders?.pendingTap == identifier)
        #expect(try library.store.pings().count == 1)
        library.unlockAppForTesting()
        await library.reminders?.resumePendingTap()
        #expect(library.selectedID == note.id && library.reminders?.pendingTap == nil)
        #expect(try library.store.pings().isEmpty)
    }

    @Test func snoozeMovesAndDismissRemoves() async throws {
        let (library, paths) = try makeLibrary(); defer { clean(library, paths) }
        let center = reminders(library)
        let note = try library.store.create(text: "Title")
        try await library.reminders?.setReminder(noteId: note.id, anchor: nil, fireAt: later)
        let first = try #require(center.pending.keys.first)
        await library.reminders?.handle(actionIdentifier: NotificationLedger.snoozeHourAction, requestIdentifier: first)
        let second = try #require(center.pending.keys.first)
        #expect(second != first && center.pending.count == 1)
        await library.reminders?.handle(actionIdentifier: UNNotificationDismissActionIdentifier, requestIdentifier: second)
        #expect(try library.store.pings().isEmpty && center.pending.isEmpty)
    }

    @Test func nextUpOffersTheTodoAndDoneCanBeUndone() async throws {
        let (library, paths) = try makeLibrary(); defer { clean(library, paths) }
        let note = try library.store.create(text: "List\n- [ ] water plants")
        library.refreshNextUp()
        guard case .todo(let todo)? = library.nextUp else { Issue.record("no to-do offered"); return }
        #expect(todo.noteId == note.id)
        let navigation = MobileSceneNavigation()
        try await library.nextUpDone(in: navigation)
        #expect(try library.store.note(id: note.id)?.text == "List\n- [x] water plants")
        #expect(library.nextUp == nil)
        try await library.undoNextUpDone(in: navigation)
        #expect(try library.store.note(id: note.id)?.text == "List\n- [ ] water plants")
        #expect(library.todoUndo == nil && library.nextUp != nil)
        try library.nextUpNotToday()
        #expect(library.nextUp == nil)
    }

    @Test func openingTheCardRevealsTheNoteAtTheLine() throws {
        let (library, paths) = try makeLibrary(); defer { clean(library, paths) }
        let note = try library.store.create(text: "List\n- [ ] water plants")
        library.refreshNextUp()
        let navigation = MobileSceneNavigation()
        try library.openNextUp(in: navigation)
        #expect(navigation.selectedID == note.id && navigation.pendingCaret[note.id] == 5)
    }

    @Test func barSwipesGoBackForwardAndOpenQuickOpen() {
        func action(_ x: CGFloat, _ y: CGFloat) -> MobileBarSwipe? { .action(for: CGSize(width: x, height: y)) }
        #expect(action(120, 10) == .back)
        #expect(action(-120, -10) == .forward)
        #expect(action(5, -80) == .quickOpen)
        #expect(action(30, 0) == nil)
        #expect(action(80, -70) == nil)
        #expect(action(0, 90) == nil)
    }

    @Test func aSidewaysScrollerKeepsItsOwnSwipe() {
        let root = UIView(), scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 100, height: 50)), cell = UIView()
        root.addSubview(scroll); scroll.addSubview(cell)
        scroll.contentSize = CGSize(width: 100, height: 200)
        #expect(!MobileNoteSwipe.scrollsSideways(cell, within: root))
        scroll.contentSize = CGSize(width: 400, height: 50)
        #expect(MobileNoteSwipe.scrollsSideways(cell, within: root))
    }
}
