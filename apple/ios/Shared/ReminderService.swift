import Foundation
import UserNotifications
import PocketCore

enum ReminderService {
    static let category = "pocket.stash.reminder"
    static func configure() {
        let complete = UNNotificationAction(identifier: "complete", title: "完成")
        let later = UNNotificationAction(identifier: "later", title: "一小时后")
        UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(identifier: category, actions: [complete, later], intentIdentifiers: [])])
    }
    static func authorize() async throws {
        guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) else { throw PocketError.unavailable("请在系统设置中允许通知，才能提醒你。") }
    }
    static func sync(notes: [StashNote]) async {
        let center = UNUserNotificationCenter.current()
        let existing = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix("stash:") }
        struct Due { var id: String; var note: Int; var words: String; var date: Date }
        var due: [Due] = []
        for note in notes where !note.done {
            if let date = note.remind { due.append(Due(id: "stash:\(note.id):note", note: note.id, words: "", date: date)) }
            for task in note.tasks where !task.done { if let date = task.due { due.append(Due(id: "stash:\(note.id):\(task.line)", note: note.id, words: task.words, date: date)) } }
        }
        let selected = Array(due.sorted { $0.date < $1.date }.prefix(60))
        center.removePendingNotificationRequests(withIdentifiers: existing.map(\.identifier).filter { id in !selected.contains(where: { $0.id == id }) })
        let defaults = UserDefaults(suiteName: AppStorageLocation.group)
        for item in selected {
            let signature = "\(item.date.timeIntervalSince1970):\(item.words)"
            if defaults?.string(forKey: "notified:" + item.id) == signature { continue }
            if existing.contains(where: { $0.identifier == item.id && ($0.content.userInfo["due"] as? String) == signature }) { continue }
            if item.date <= Date(), defaults?.string(forKey: "scheduled:" + item.id) == signature { continue }
            let content = UNMutableNotificationContent()
            content.title = notes.first { $0.id == item.note }?.title ?? "灵感"
            content.body = item.words.isEmpty ? "记得回来看看这条灵感。" : item.words
            content.categoryIdentifier = category; content.sound = .default
            content.userInfo = ["noteId": item.note, "words": item.words, "due": signature]
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, item.date.timeIntervalSinceNow), repeats: false)
            do { try await center.add(UNNotificationRequest(identifier: item.id, content: content, trigger: trigger)); defaults?.set(signature, forKey: "scheduled:" + item.id) }
            catch { /* User may have denied notification permission; the note retains its reminder. */ }
        }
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
        await sync(notes: try await store.notes())
    }
}
