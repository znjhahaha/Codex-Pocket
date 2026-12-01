import AppIntents
import Foundation
import PocketCore
import WidgetKit

enum PocketDestination: String, AppEnum {
    case capture, assistant
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Pocket 页面")
    static var caseDisplayRepresentations: [PocketDestination: DisplayRepresentation] = [.capture: "记一条灵感", .assistant: "助理"]
}
struct OpenPocketIntent: OpenIntent {
    static var title: LocalizedStringResource = "打开 Pocket"
    static var openAppWhenRun = true
    @Parameter(title: "打开") var target: PocketDestination
    init() { target = .capture }
    init(target: PocketDestination) { self.target = target }
    @MainActor func perform() async throws -> some IntentResult {
        UserDefaults(suiteName: AppStorageLocation.group)?.set(target.rawValue, forKey: "intent-destination")
        NotificationCenter.default.post(name: .pocketIntentDestination, object: nil)
        return .result()
    }
}
extension Notification.Name { static let pocketIntentDestination = Notification.Name("pocket.intent.destination") }

struct CaptureStashIntent: AppIntent {
    static var title: LocalizedStringResource = "存到灵感"
    static var description = IntentDescription("把文字保存到 Pocket 灵感收件箱。")
    @Parameter(title: "内容") var text: String
    @Parameter(title: "记为待办", default: false) var todo: Bool
    init() {}
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PocketError.unavailable("请输入要保存的内容。") }
        let store = try AppStorageLocation.store()
        _ = try await store.createNote(body: StashText.quick(text, todo: todo))
        WidgetCenter.shared.reloadAllTimelines()
        return .result(dialog: "已存到灵感")
    }
}
struct CompleteStashTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "切换待办完成状态"
    @Parameter(title: "灵感") var noteID: Int
    @Parameter(title: "待办") var words: String
    init() {}
    init(noteID: Int, words: String) { self.noteID = noteID; self.words = words }
    func perform() async throws -> some IntentResult {
        let store = try AppStorageLocation.store()
        if var note = try await store.notes().first(where: { $0.id == noteID }), let task = note.tasks.first(where: { $0.words == words }) {
            note.toggle(line: task.line); try await store.saveNote(note)
            await ReminderService.sync(notes: try await store.notes())
        }
        WidgetCenter.shared.reloadAllTimelines(); return .result()
    }
}
struct PocketShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CaptureStashIntent(), phrases: ["用\(.applicationName)记下来", "Save to \(.applicationName)"], shortTitle: "存到灵感", systemImageName: "lightbulb")
        AppShortcut(intent: OpenPocketIntent(target: .assistant), phrases: ["打开\(.applicationName)助理"], shortTitle: "打开助理", systemImageName: "bubble.left")
    }
}
