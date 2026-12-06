// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import GRDB
import TheoNotesCore
import UserNotifications
import os

private let reminderLogger = Logger(subsystem: MobileIdentity.bundleIdentifier, category: "reminders")

/// The slice of `UNUserNotificationCenter` the reminder scheduler uses. Tests give it a fake, so no
/// test posts a real notification.
@MainActor protocol MobileNotificationCenterClient: AnyObject {
    /// Asks for permission; the system prompts only the first time.
    func requestAuthorization() async -> Bool
    /// Whether notifications may be shown right now. Never prompts.
    func isAuthorized() async -> Bool
    func pendingIdentifiers() async -> Set<String>
    func deliveredIdentifiers() async -> [String]
    func removePending(_ ids: [String])
    func removeDelivered(_ ids: [String])
    func add(_ notification: PlannedNotification, identifier: String) async throws
    func registerCategories()
}

/// The reminder category: two snooze actions, and `.customDismissAction` so a swipe-away arrives too.
enum MobileReminderCategory {
    static func nineOClock(locale: Locale = .current, calendar: Calendar = .current) -> String {
        let nine = calendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 9)) ?? .distantPast
        let formatter = DateFormatter()
        formatter.locale = locale; formatter.calendar = calendar; formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none; formatter.timeStyle = .short
        return formatter.string(from: nine)
    }

    static func make() -> UNNotificationCategory {
        UNNotificationCategory(identifier: NotificationLedger.categoryIdentifier, actions: [
            UNNotificationAction(identifier: NotificationLedger.snoozeHourAction, title: "In 1 Hour"),
            UNNotificationAction(identifier: NotificationLedger.snoozeNineAction, title: "At " + nineOClock()),
        ], intentIdentifiers: [], options: [.customDismissAction])
    }
}

@MainActor final class MobileLiveNotificationCenter: MobileNotificationCenterClient {
    private var center: UNUserNotificationCenter { .current() }
    func requestAuthorization() async -> Bool { (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false }
    func isAuthorized() async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional || status == .ephemeral
    }
    func pendingIdentifiers() async -> Set<String> { Set(await center.pendingNotificationRequests().map(\.identifier)) }
    func deliveredIdentifiers() async -> [String] { await center.deliveredNotifications().map(\.request.identifier) }
    func removePending(_ ids: [String]) { center.removePendingNotificationRequests(withIdentifiers: ids) }
    func removeDelivered(_ ids: [String]) { center.removeDeliveredNotifications(withIdentifiers: ids) }
    /// The note title as the title, the line as the body; no note id, nothing the plan did not say.
    static func content(for notification: PlannedNotification) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        if let body = notification.body { content.body = body }
        content.sound = .default
        content.categoryIdentifier = NotificationLedger.categoryIdentifier
        return content
    }
    func add(_ notification: PlannedNotification, identifier: String) async throws {
        let parts = Calendar.current.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: notification.fireAt)
        try await center.add(UNNotificationRequest(identifier: identifier, content: Self.content(for: notification),
            trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
    }
    func registerCategories() { center.setNotificationCategories([MobileReminderCategory.make()]) }
}

#if DEBUG
/// The center of UI tests: allowed, and nothing reaches the system.
@MainActor final class MobileSilentNotificationCenter: MobileNotificationCenterClient {
    func requestAuthorization() async -> Bool { true }
    func isAuthorized() async -> Bool { true }
    func pendingIdentifiers() async -> Set<String> { [] }
    func deliveredIdentifiers() async -> [String] { [] }
    func removePending(_ ids: [String]) {}
    func removeDelivered(_ ids: [String]) {}
    func add(_ notification: PlannedNotification, identifier: String) async throws {}
    func registerCategories() {}
}
#endif

/// Applies the reminder plan to the notification center, as the Mac's scheduler does: `PingPlanner`
/// plans (and redacts for App Lock and locked notes), `NotificationLedger` matches the plan against
/// what was scheduled, and this adds, removes and reads back. Log lines carry counts only.
@MainActor final class MobileNotificationScheduler {
    /// iOS keeps at most 64 pending notifications per app.
    static let scheduleCap = 64
    enum Outcome: Equatable { case scheduled, notificationsOff }

    private weak var library: MobileLibrary?
    private let center: any MobileNotificationCenterClient
    private let now: () -> Date
    private let calendar: Calendar
    private var inFlight: Task<Void, Never>?
    private var rerun = false
    private var observation: AnyDatabaseCancellable?
    /// A tapped notification whose note could not be shown yet (app locked, still launching).
    private(set) var pendingTap: String?

    init(library: MobileLibrary, center: any MobileNotificationCenterClient,
         now: @escaping () -> Date = { .now }, calendar: Calendar = .current) {
        self.library = library; self.center = center; self.now = now; self.calendar = calendar
        center.registerCategories()
        scrub()
    }

    /// Follows everything a notification's text or time depends on: the reminders and their notes.
    func start() {
        observation = ValueObservation.tracking { db in
            try String.fetchAll(db, sql: """
                SELECT p.id || ':' || p.fireAt || ':' || IFNULL(p.firedAt, '') || ':' || n.modifiedAt || ':' || n.isLocked
                       || ':' || n.location || ':' || IFNULL(n.deletedAt, '')
                FROM note_ping p JOIN note n ON n.id = p.noteId ORDER BY p.id
                """)
        }
        .removeDuplicates()
        .start(in: library!.database.pool, onError: { _ in reminderLogger.error("reminder observation failed") },
               onChange: { [weak self] _ in
                   Task { @MainActor in
                       self?.library?.refreshNextUp()
                       await self?.reconcile()
                   }
               })
    }

    func stop() { observation?.cancel(); observation = nil }

    private var ledger: NotificationLedger? {
        guard let library, !library.isClosed else { return nil }
        return NotificationLedger(store: library.store)
    }

    /// Removes, by id and without waiting, the notifications of locked or deleted notes, and all
    /// reminders while App Lock is on. The next reconcile schedules the redacted ones again.
    func scrub() {
        guard let library, let ledger, let ids = try? ledger.coldLaunchRemovals(appLockEnabled: library.appLockEnabled), !ids.isEmpty else { return }
        center.removeDelivered(ids)
        center.removePending(ids)
    }

    /// Brings the center in line with the plan. A call made while a pass runs joins it and makes it
    /// run once more, so a change that lands mid-pass is never missed.
    func reconcile() async {
        if let inFlight {
            rerun = true
            await inFlight.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            var passes = 0
            repeat {
                rerun = false
                if await reconcileOnce(), passes == 0 { rerun = true }
                passes += 1
            } while rerun
            inFlight = nil
        }
        inFlight = task
        await task.value
    }

    /// True when the readback forgot a row the plan still wants, so one more pass adds it.
    private func reconcileOnce() async -> Bool {
        let authorized = await center.isAuthorized()
        guard let library, let ledger else { return false }
        let store = library.store
        do {
            let current = now(), appLock = library.appLockEnabled
            // Denied: nothing stays scheduled; the reminders themselves are kept.
            let planned = authorized ? Array(try PingPlanner.plan(store: store, appLockEnabled: appLock, now: current).prefix(Self.scheduleCap)) : []
            let known = Dictionary(try ledger.entries().map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
            if planned.isEmpty && known.isEmpty { return false }
            var (add, remove) = try ledger.reconcile(planned: planned, now: current)
            // A banner not dealt with yet stays; so does a due request not delivered yet, while it
            // still says what the plan would say.
            if !remove.isEmpty {
                let delivered = Set(await center.deliveredIdentifiers()), pending = await center.pendingIdentifiers()
                let hashes = Dictionary(try PingPlanner.plan(store: store, appLockEnabled: appLock, now: Date(timeIntervalSince1970: 0))
                    .map { ($0.pingId, $0.contentHash) }, uniquingKeysWith: { first, _ in first })
                remove = remove.filter { id in
                    guard !appLock, let entry = known[id], entry.contentHash != nil, let pingId = entry.pingId,
                          let ping = (try? store.ping(id: pingId)) ?? nil, ping.firedAt != nil || ping.fireAt <= current,
                          let note = (try? store.note(id: ping.noteId)) ?? nil, !note.isLocked, note.location == .notes, note.deletedAt == nil
                    else { return true }
                    if delivered.contains(id) { return false }
                    return !(pending.contains(id) && hashes[pingId] == entry.contentHash && ping.firedAt == nil)
                }
            }
            if !remove.isEmpty { center.removePending(remove); center.removeDelivered(remove) }
            for item in add {
                do { try await center.add(item.notification, identifier: item.identifier) }
                catch { reminderLogger.error("a reminder could not be scheduled") }
            }
            // Second line: ids no ledger row knows go, and rows whose notification is gone are forgotten.
            var pending = await center.pendingIdentifiers(), delivered = Set(await center.deliveredIdentifiers())
            guard !library.isClosed else { return false }
            let unknown = ledger.sweepUnknown(pending: pending, delivered: delivered)
            if !unknown.isEmpty {
                center.removePending(unknown); center.removeDelivered(unknown)
                pending = await center.pendingIdentifiers(); delivered = Set(await center.deliveredIdentifiers())
            }
            guard !library.isClosed else { return false }
            let before = Set(try ledger.entries().map(\.identifier))
            try ledger.confirmGone(pending: pending, delivered: delivered)
            let forgotten = before.subtracting(try ledger.entries().map(\.identifier))
            reminderLogger.notice("reconcile: \(add.count) added, \(remove.count) removed, \(forgotten.count) forgotten")
            return !forgotten.subtracting(remove).isEmpty
        } catch {
            reminderLogger.error("reconcile failed")
            return false
        }
    }

    /// Saves the reminder and schedules it. Permission is asked here and nowhere else; a refusal
    /// keeps the reminder and schedules nothing.
    @discardableResult
    func setReminder(noteId: String, anchor: LineAnchor?, fireAt: Date) async throws -> Outcome {
        let granted = await center.requestAuthorization()
        guard let library, !library.isClosed else { throw CancellationError() }
        try library.store.setPing(noteId: noteId, anchor: anchor, fireAt: fireAt, now: now())
        await reconcile()
        library.refreshNextUp()
        return granted ? .scheduled : .notificationsOff
    }

    /// Launch and every activation: a reminder that came due meanwhile is marked fired.
    func catchUp() async {
        guard let library, !library.isClosed else { return }
        do { _ = try library.store.markPingsFired(dueBy: now()) }
        catch { reminderLogger.error("catch-up could not mark reminders") }
        await reconcile()
        library.refreshNextUp()
    }

    private func ids(for requestIdentifier: String) -> (pingId: String?, noteId: String?)? {
        guard requestIdentifier.hasPrefix("reminder:") else { return nil }
        if let entry = (try? ledger?.entries())?.first(where: { $0.identifier == requestIdentifier }) { return (entry.pingId, entry.noteId) }
        let parts = requestIdentifier.split(separator: ":", omittingEmptySubsequences: false)
        return parts.count == 3 ? (String(parts[1]), nil) : (nil, nil)
    }

    func handle(actionIdentifier: String, requestIdentifier: String) async {
        guard let library, !library.isClosed, let ids = ids(for: requestIdentifier) else { return }
        let store = library.store
        let ping = ids.pingId.flatMap { (try? store.ping(id: $0)) ?? nil }
        switch actionIdentifier {
        case UNNotificationDefaultActionIdentifier:
            guard let noteId = ping?.noteId ?? ids.noteId, let note = (try? store.note(id: noteId)) ?? nil, note.deletedAt == nil else {
                pendingTap = nil
                if let ping { try? store.handlePing(id: ping.id) }
                break
            }
            var caret: Int?
            if let anchor = ping?.anchor, !note.isLocked, let line = anchor.resolve(in: note.text) {
                caret = LineAnchor.utf16Offset(ofLine: line, in: note.text)
            }
            // Not shown (locked, busy): the reminder stays, and the tap is tried again later.
            guard library.openReminderTarget(noteId, caret: caret) else { pendingTap = requestIdentifier; return }
            pendingTap = nil
            if let ping { try? store.handlePing(id: ping.id) }
        case UNNotificationDismissActionIdentifier:
            if let ping { try? store.handlePing(id: ping.id) }
        case NotificationLedger.snoozeHourAction:
            if let ping { _ = try? store.snoozePing(id: ping.id, until: PingTime.inOneHour(now: now()), now: now()) }
        case NotificationLedger.snoozeNineAction:
            if let ping { _ = try? store.snoozePing(id: ping.id, until: PingTime.defaultFireDate(now: now(), calendar: calendar), now: now()) }
        default:
            return
        }
        await reconcile()
        library.refreshNextUp()
    }

    func resumePendingTap() async {
        if let pendingTap { await handle(actionIdentifier: UNNotificationDefaultActionIdentifier, requestIdentifier: pendingTap) }
    }

    /// Whether a notification that arrives while the app is in front is shown: only while its
    /// reminder and note still allow the text it was written with.
    func willPresent(requestIdentifier: String) -> Bool {
        guard let library, let ledger, let entry = (try? ledger.entries())?.first(where: { $0.identifier == requestIdentifier }),
              let pingId = entry.pingId, let ping = (try? library.store.ping(id: pingId)) ?? nil else {
            center.removeDelivered([requestIdentifier])
            return false
        }
        // Read before the reminder is marked fired: the plan only holds unfired ones.
        let plannedHash = library.appLockEnabled ? (try? PingPlanner.plan(store: library.store, appLockEnabled: true,
            now: Date(timeIntervalSince1970: 0)))?.first(where: { $0.pingId == ping.id })?.contentHash : nil
        try? library.store.markPingFired(id: ping.id, at: now())
        guard let note = (try? library.store.note(id: ping.noteId)) ?? nil, !note.isLocked, note.location == .notes, note.deletedAt == nil,
              !library.appLockEnabled || entry.contentHash == plannedHash
        else {
            center.removeDelivered([requestIdentifier]); center.removePending([requestIdentifier])
            return false
        }
        return true
    }
}

/// The app's one notification delegate. It is set before launch ends, so a tap that started the
/// app arrives; it hands everything to the open library's scheduler.
@MainActor final class MobileReminderDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MobileReminderDelegate()
    weak var library: MobileLibrary?

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let identifier = notification.request.identifier
        return await shows(identifier) ? [.banner, .list, .sound] : []
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await receive(response.actionIdentifier, response.notification.request.identifier)
    }
    private func shows(_ identifier: String) -> Bool { library?.reminders?.willPresent(requestIdentifier: identifier) ?? false }
    private func receive(_ action: String, _ identifier: String) async {
        await library?.reminders?.handle(actionIdentifier: action, requestIdentifier: identifier)
    }
}
