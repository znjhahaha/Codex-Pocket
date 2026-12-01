import Foundation

public enum ChildRoster {
    public static func chats(parent: Chat, timeline: Timeline, directory: [Chat]) -> [Chat] {
        var order: [String] = [], entries: [String: Chat] = [:]
        for chat in directory where chat.key.computer == parent.key.computer && chat.key.store == parent.key.store && chat.parent == parent.key.thread && chat.key.thread != parent.key.thread {
            if entries[chat.key.thread] == nil { order.append(chat.key.thread) }; entries[chat.key.thread] = chat
        }
        for item in timeline.items where ["collabAgentToolCall", "subAgentActivity"].contains(item.kind) {
            let raw = item.raw
            let states = raw["agentsStates"].object
            let ids = item.kind == "subAgentActivity" ? [raw["agentThreadId"].string] : raw["receiverThreadIds"].array.compactMap(\.optionalString) + states.keys.sorted()
            for id in ids where !id.isEmpty && id != parent.key.thread && id != raw["senderThreadId"].string {
                var chat = entries[id] ?? Chat(key: ThreadKey(computer: parent.key.computer, store: parent.key.store, thread: id), runtimeID: parent.runtimeID,
                    raw: ["id": .string(id), "parentThreadId": .string(parent.key.thread), "isSubagent": true, "cwd": .string(parent.cwd), "name": "子任务"])
                if entries[id] == nil { order.append(id) }
                if item.kind == "subAgentActivity" {
                    if let name = raw["agentPath"].optionalString { chat.raw["name"] = .string(name) }
                    if ["started", "completed", "interrupted"].contains(raw["kind"].string) { chat.raw["status"] = raw["kind"] }
                } else {
                    let state = states[id] ?? .null
                    if let name = state["name"].optionalString ?? state["nickname"].optionalString { chat.raw["name"] = .string(name) }
                    if let status = state["status"].optionalString { chat.raw["status"] = .string(status) }
                    if let message = state["message"].optionalString ?? raw["prompt"].optionalString { chat.raw["preview"] = .string(message) }
                }
                entries[id] = chat
            }
        }
        return order.compactMap { entries[$0] }
    }
}
