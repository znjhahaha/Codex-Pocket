import UIKit
import UserNotifications
import PocketCore

@MainActor
final class PushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var model: PocketModel?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self; ReminderService.configure()
        return true
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        model?.notificationToken = token
        model?.run("push-register") { [weak model] in try await model?.registerPush(token) }
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) { model?.error = "系统未能注册通知，请稍后在设置中重试。" }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        if notification.request.content.categoryIdentifier == ReminderService.category { return [.banner, .sound] }
        return [.list]
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.notification.request.content.categoryIdentifier == ReminderService.category {
            do {
                let store = try AppStorageLocation.store()
                if response.actionIdentifier != UNNotificationDefaultActionIdentifier { try await ReminderService.settle(response, store: store) }
                if let id = response.notification.request.content.userInfo["noteId"] as? Int { model?.tab = 1; model?.openNote = id }
                model?.notes = try await store.notes()
            } catch { model?.error = PocketModel.friendly(error) }
        } else if let event = response.notification.request.content.userInfo["eventId"] as? String, UUID(uuidString: event) != nil {
            model?.pendingPush = event; model?.startConnection()
            if let model, model.online { model.run("push-open") { try await model.resolvePush(event) } }
        }
    }
}

extension PocketModel {
    func enableNotifications() async throws {
        try await ReminderService.authorize()
        UIApplication.shared.registerForRemoteNotifications()
        await ReminderService.sync(notes: notes)
    }
    func registerPush(_ token: String) async throws {
        guard online, capabilities.contains("push.apns.v1"), capabilities.contains("push/register"), let computer else { return }
        let push = try await read("push/status")
        let environment = Bundle.main.object(forInfoDictionaryKey: "PocketAPNsEnvironment") as? String ?? ""
        guard ["sandbox", "production"].contains(environment) else { throw PocketError.protocolFailure("apns_environment") }
        guard Admission.apns(capabilities: capabilities, status: push, environment: environment) else { return }
        let key = "push:\(computer.id):\(environment)"
        if try await store?.get(String.self, bucket: "registration", key: key) == token { return }
        let scope = "push:" + computer.id
        if outbox.contains(where: { $0.scope == scope && $0.state.unresolved }) { return }
        _ = try await mutate(WireAction("push/register", ["token": .string(token), "provider": "apns", "environment": .string(environment)]), scope: scope)
        try await store?.put(token, bucket: "registration", key: key)
        if capabilities.contains("push/presence") {
            var presence: JSON = ["foreground": .bool(foreground)]
            if let selected { presence["threadId"] = .string(selected.key.thread) }
            _ = try await read("push/presence", presence)
        }
    }
    func resolvePush(_ event: String) async throws {
        guard UUID(uuidString: event) != nil else { return }
        let route = try await read("push/resolve", ["eventId": .string(event)])
        let chat = try await findChat(thread: route["threadId"].string, runtime: route["runtimeId"].optionalString)
        if let chat { try await open(chat); tab = 0; pendingPush = nil }
    }
    func findChat(thread: String, runtime: String? = nil) async throws -> Chat? {
        guard let computer else { return nil }
        var cursor: JSON = .null, seen: Set<JSON> = []
        for archived in [false, true] {
            cursor = .null
            repeat {
                var params: JSON = ["limit": 60, "search": "", "archived": .bool(archived)]
                if !cursor.isNull { params["cursor"] = cursor }
                let page = try await read("threads/list", params)
                if let raw = page["data"].array.first(where: { $0["id"].string == thread && (runtime == nil || $0["runtimeId"].string == runtime) }) { return Chat(computer: computer.id, raw: raw, runtimes: runtimes) }
                cursor = page["nextCursor"]
                if !cursor.isNull, !seen.insert(cursor).inserted { throw PocketError.protocolFailure("directory_cursor") }
            } while !cursor.isNull
        }
        return nil
    }
    func route(_ url: URL) async throws {
        guard url.scheme == "codexpocket", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let values = Dictionary(parts.queryItems?.map { ($0.name, $0.value ?? "") } ?? [], uniquingKeysWith: { first, _ in first })
        switch url.host {
        case "capture": tab = 1; openCapture = true
        case "stash": if let id = Int(url.lastPathComponent), notes.contains(where: { $0.id == id }) { tab = 1; openNote = id }
        case "assistant": tab = 2
        case "push": if let id = values["eventId"], UUID(uuidString: id) != nil { pendingPush = id; if online { try await resolvePush(id) } }
        case "threads":
            guard online, let id = UUID(uuidString: url.lastPathComponent)?.uuidString.lowercased(), let chat = try await findChat(thread: id) else { throw PocketError.unavailable("请先连接这段对话所属的电脑。") }
            try await open(chat); tab = 0
        default: break
        }
    }
}
