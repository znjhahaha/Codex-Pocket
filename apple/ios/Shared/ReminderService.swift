import Foundation
import UserNotifications
import UIKit
import WidgetKit
import PocketCore

enum ReminderService {
    static let category = "pocket.stash.reminder"
    private static let scheduler = StashReminderScheduler()
    @MainActor private static var observers: [NSObjectProtocol] = []
    @MainActor private static var foregroundTask: Task<Void, Never>?
    @MainActor private static var active = false

    @MainActor static func configure() {
        let complete = UNNotificationAction(identifier: "complete", title: "完成")
        let later = UNNotificationAction(identifier: "later", title: "一小时后")
        UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(identifier: category, actions: [complete, later], intentIdentifiers: [])])
        guard observers.isEmpty, !ProcessInfo.processInfo.arguments.contains("--ui-fixture") else { return }
        for name in [UIApplication.didBecomeActiveNotification, UIApplication.significantTimeChangeNotification,
                     NSNotification.Name.NSSystemTimeZoneDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    if name == UIApplication.didBecomeActiveNotification { active = true }
                    await scheduler.refresh()
                    if active, name == UIApplication.didBecomeActiveNotification { startForegroundRefresh() }
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in active = false; foregroundTask?.cancel(); foregroundTask = nil }
        })
        Task { await scheduler.refresh() }
    }
    @MainActor private static func startForegroundRefresh() {
        foregroundTask?.cancel()
        foregroundTask = Task {
            while !Task.isCancelled {
                let interval = await scheduler.refreshDelay()
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                guard !Task.isCancelled else { return }
                await scheduler.refresh()
            }
        }
    }
    static func authorize() async throws {
        guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) else { throw PocketError.unavailable("请在系统设置中允许通知，才能提醒你。") }
    }
    static func sync(notes: [StashNote]) async {
        guard !ProcessInfo.processInfo.arguments.contains("--ui-fixture") else { return }
        await scheduler.sync(notes: notes)
    }

    static func settle(_ response: UNNotificationResponse, store: PocketStore) async throws {
        let info = response.notification.request.content.userInfo
        guard let id = info["noteId"] as? Int, var note = try await store.notes().first(where: { $0.id == id }) else { return }
        let words = info["words"] as? String ?? ""
        if words.isEmpty {
            if response.actionIdentifier == "complete" { note.done = true; note.remind = nil }
            else if response.actionIdentifier == "later" { note.remind = Date().addingTimeInterval(3600) }
        } else if let task = note.tasks.first(where: { $0.words == words }) {
            if response.actionIdentifier == "complete", !task.done { note.toggle(line: task.line) }
            else if response.actionIdentifier == "later" { note.body = StashText.remind(note.body, line: task.line, at: Date().addingTimeInterval(3600)) }
        }
        note.updated = Date(); try await store.saveNote(note)
        UserDefaults(suiteName: AppStorageLocation.group)?.set(info["due"] as? String, forKey: "notified:" + response.notification.request.identifier)
        WidgetCenter.shared.reloadAllTimelines()
        await sync(notes: try await store.notes())
    }
}

/// Serializes the app's entry points. Extensions use the same persisted signatures.
private actor StashReminderScheduler {
    private var tail: Task<Void, Never>?
    private var delay: TimeInterval = 30
    func refreshDelay() -> TimeInterval { delay }
    func refresh() async {
        do { let store = try AppStorageLocation.store(); await sync(notes: try await store.notes()) }
        catch { /* Keep the OS queue intact if the protected store cannot be read. */ }
    }
    func sync(notes: [StashNote]) async {
        let previous = tail
        let task = Task { await previous?.value; await reconcile(notes: notes) }
        tail = task; await task.value
    }
    private func reconcile(notes: [StashNote]) async {
        let center = UNUserNotificationCenter.current()
        let existing = await center.pendingNotificationRequests()
        let stash = existing.filter { $0.identifier.hasPrefix("stash:") }
        let defaults = UserDefaults(suiteName: AppStorageLocation.group)
        let candidates = StashReminderPlan.candidates(notes: notes)
        var scheduled: [String: String] = [:], notified: [String: String] = [:]
        for item in candidates {
            scheduled[item.id] = defaults?.string(forKey: "scheduled:" + item.id)
            notified[item.id] = defaults?.string(forKey: "notified:" + item.id)
        }
        for notification in await center.deliveredNotifications() where notification.request.identifier.hasPrefix("stash:") {
            let id = notification.request.identifier
            if let signature = notification.request.content.userInfo["due"] as? String {
                notified[id] = signature; defaults?.set(signature, forKey: "notified:" + id)
            }
        }
        let pending = Dictionary(stash.compactMap { request -> (String, String)? in
            guard let signature = request.content.userInfo["due"] as? String else { return nil }
            return (request.identifier, signature)
        }, uniquingKeysWith: { _, last in last })
        let plan = StashReminderPlan(notes: notes, now: Date(), pending: pending, scheduled: scheduled, notified: notified,
                                     capacity: max(0, 64 - (existing.count - stash.count)))
        let selected = Set(plan.selected.map(\.id))
        let signatures = Dictionary(uniqueKeysWithValues: plan.selected.map { ($0.id, $0.signature) })
        let removed = stash.filter { !selected.contains($0.identifier) || pending[$0.identifier] != signatures[$0.identifier] }.map(\.identifier)
        center.removePendingNotificationRequests(withIdentifiers: removed)
        // An eviction before delivery must become eligible when a slot opens.
        for id in removed where notified[id] != pending[id] { defaults?.removeObject(forKey: "scheduled:" + id) }
        var failed = 0
        for item in plan.selected {
            if pending[item.id] == item.signature { continue }
            let content = UNMutableNotificationContent()
            content.title = notes.first { $0.id == item.noteID }?.title ?? "灵感"
            content.body = item.words.isEmpty ? "记得回来看看这条灵感。" : item.words
            content.categoryIdentifier = ReminderService.category; content.sound = .default
            content.userInfo = ["noteId": item.noteID, "words": item.words, "due": item.signature]
            let trigger: UNNotificationTrigger
            if item.date <= Date() { trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false) }
            else {
                let components = Calendar.current.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: item.date)
                trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            }
            do {
                try await center.add(UNNotificationRequest(identifier: item.id, content: content, trigger: trigger))
                defaults?.set(item.signature, forKey: "scheduled:" + item.id)
            } catch { failed += 1 }
        }
        defaults?.set(plan.deferredCount + failed, forKey: "stash-reminders-deferred")
        defaults?.set(plan.selected.count - failed, forKey: "stash-reminders-scheduled")
        // iOS does not wake the app to replenish arbitrary local notifications.
        // Roll overdue batches while active, and reconcile again on every foreground.
        if let next = plan.selected.map(\.date).min() { delay = min(30, max(2, next.timeIntervalSinceNow + 1)) }
        else { delay = 30 }
    }
}
