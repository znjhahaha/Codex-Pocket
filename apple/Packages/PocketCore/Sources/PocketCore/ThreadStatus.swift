import Foundation

/// The status a conversation's directory row shows, as the runtime reports it. Several conversations can run at
/// once, so every thread's status follows its own events (Android `PocketRepository` event loop).
public enum ThreadStatus {
    /// The status after `method` for a thread whose status was `current`, or nil when the event says nothing about it.
    public static func after(method: String, params: JSON, current: String) -> String? {
        switch method {
        case "turn/started": return "active"
        case "turn/completed": return params["turn"]["status"].optionalString ?? "completed"
        case "thread/status/changed": return params["status"]["type"].optionalString ?? (current.isEmpty ? nil : current)
        default: return nil
        }
    }

    /// The thread an event speaks of, from `threadId` or the thread it carries.
    public static func thread(_ params: JSON) -> String {
        let id = params["threadId"].string
        return id.isEmpty ? params["thread"]["id"].string : id
    }
}
