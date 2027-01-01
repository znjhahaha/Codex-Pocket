import UIKit
import UserNotifications
import PocketCore

@MainActor
final class PushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var model: PocketModel?
    private var pending = NotificationInbox()
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self; ReminderService.configure()
        if let data = UserDefaults.standard.data(forKey: "pending-push-route"), let route = try? JSONDecoder().decode(PendingPushRoute.self, from: data) { pending.receive(route) }
        if UserDefaults.standard.bool(forKey: "notifications-enabled") { application.registerForRemoteNotifications() }
        return true
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        pending.receiveToken(token); flushPending()
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) { model?.error = "系统未能注册通知，请稍后在设置中重试。" }
    func application(_ application: UIApplication, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        guard shortcutItem.type == "dev.codexpocket.ios.chat", let key = shortcutItem.userInfo?["pocketChat"] as? String, let model else {
            completionHandler(false); return
        }
        Task { @MainActor in
            await model.openShortcut(key)
            completionHandler(true)
        }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        if notification.request.content.categoryIdentifier == ReminderService.category { return [.banner, .sound] }
        return [.list]
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.notification.request.content.categoryIdentifier == ReminderService.category {
            do {
                let store = try AppStorageLocation.store()
                if response.actionIdentifier != UNNotificationDefaultActionIdentifier { try await ReminderService.settle(response, store: store) }
                if let id = response.notification.request.content.userInfo["noteId"] as? Int { pending.receiveNote(id) }
                if model?.initialized == true { model?.notes = try await store.notes() }
                flushPending()
            } catch { model?.error = PocketModel.friendly(error) }
        } else if let event = response.notification.request.content.userInfo["eventId"] as? String,
                  let route = PendingPushRoute(eventID: event, computerID: response.notification.request.content.userInfo["computerId"] as? String,
                                               deviceID: response.notification.request.content.userInfo["deviceId"] as? String) {
            pending.receive(route)
            if let data = try? JSONEncoder().encode(route) { UserDefaults.standard.set(data, forKey: "pending-push-route") }
            flushPending()
        }
    }
    func flushPending() {
        guard let model, let (route, token, note) = pending.take(ready: model.initialized) else { return }
        if let token { model.notificationToken = token; model.run("push-register") { try await model.registerPush(token) } }
        if let note { model.tab = 1; model.openNote = note }
        if let route {
            model.keepPush(route)
            model.run("push-open") { try await model.routePendingPush() }
        }
    }
}

extension PocketModel {
    func enableNotifications() async throws {
        try await ReminderService.authorize()
        UserDefaults.standard.set(true, forKey: "notifications-enabled")
        UIApplication.shared.registerForRemoteNotifications()
        await ReminderService.sync(notes: notes)
    }
    func registerPush(_ token: String) async throws {
        guard !pushRegistering, online, capabilities.contains("push.apns.v1"), capabilities.contains("push/register"), let computer, let store else { return }
        pushRegistering = true; defer { pushRegistering = false }
        let environment = Bundle.main.object(forInfoDictionaryKey: "PocketAPNsEnvironment") as? String ?? ""
        guard ["sandbox", "production"].contains(environment) else { throw PocketError.protocolFailure("apns_environment") }
        let key = "push:\(computer.id):\(environment)"
        let now = Date(), attempt = key + ":" + token
        if let next = nextPushAttempt[attempt], next > now { return }
        var registration = try await store.get(PushRegistration.self, bucket: "apnsRegistration", key: key)
        if let receipt = outbox.last(where: { $0.computer == computer.id && $0.state == .accepted && $0.method == "push/register" && $0.params["provider"].string == "apns" && $0.params["environment"].string == environment && $0.params["token"].string == token }), receipt.created > (registration?.confirmedAt ?? .distantPast) {
            let confirmed = PushRegistration(token: token, environment: environment, confirmedAt: receipt.created)
            registration = confirmed
            try await store.put(confirmed, bucket: "apnsRegistration", key: key)
        }
        if let registration, !registration.needsRefresh(token: token, environment: environment, now: now) { return }
        let scope = "push:" + computer.id
        if outbox.contains(where: { $0.scope == scope && $0.state.unresolved }) { return }
        nextPushAttempt[attempt] = now.addingTimeInterval(60)
        let push = try await read("push/status")
        guard Admission.apns(capabilities: capabilities, status: push, environment: environment) else { nextPushAttempt[attempt] = now.addingTimeInterval(3600); return }
        guard self.computer?.id == computer.id else { throw PocketError.staleConnection }
        _ = try await mutate(WireAction("push/register", ["token": .string(token), "provider": "apns", "environment": .string(environment)]), scope: scope)
        try await store.put(PushRegistration(token: token, environment: environment, confirmedAt: now), bucket: "apnsRegistration", key: key)
        await sendPresence()
    }
    func keepPush(_ route: PendingPushRoute) {
        pendingPush = route
        if let data = try? JSONEncoder().encode(route) { UserDefaults.standard.set(data, forKey: "pending-push-route") }
    }
    func routePendingPush() async throws {
        guard let pending = pendingPush else { return }
        guard let target = try pending.origin(in: computers, current: computer) else { return }
        if computer?.id != target.id {
            try await chooseComputer(target)
        }
        guard pendingPush == pending else { return }
        startConnection()
        if online { try await resolvePush(pending) }
    }
    func resolvePush(_ pending: PendingPushRoute) async throws {
        guard pendingPush == pending, let target = try pending.origin(in: computers, current: computer), target.id == computer?.id else { return }
        let link = generation
        let route = try await read("push/resolve", ["eventId": .string(pending.eventID)])
        guard link == generation, pendingPush == pending else { return }
        let chat = try await findChat(thread: route["threadId"].string, runtime: route["runtimeId"].optionalString)
        if let chat, link == generation, pendingPush == pending {
            try await open(chat)
            guard link == generation, pendingPush == pending else { return }
            tab = 0; pendingPush = nil
            UserDefaults.standard.removeObject(forKey: "pending-push-route")
        }
    }
    func findChat(thread: String, runtime: String? = nil) async throws -> Chat? {
        guard let computer else { return nil }
        var cursor: JSON = .null, seen: Set<JSON> = []
        for archived in [false, true] {
            cursor = .null; seen = []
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
        case "push": if let id = values["eventId"], let pending = PendingPushRoute(eventID: id, computerID: values["computerId"], deviceID: values["deviceId"]) { keepPush(pending); try await routePendingPush() }
        case "threads":
            guard online, let id = UUID(uuidString: url.lastPathComponent)?.uuidString.lowercased(), let chat = try await findChat(thread: id) else { throw PocketError.unavailable("请先连接这段对话所属的电脑。") }
            try await open(chat); tab = 0
        default: break
        }
    }
}
