import Foundation

/// The goal a conversation works towards, as the computer keeps it (`thread/goal/get`, `thread/goal/updated`,
/// `thread/goal/cleared`). Port of Android `ConversationGoalStrip` and `PocketRepository.setGoal`.
public enum ConversationGoal {
    /// The goal as shown: nil when there is none or its objective is blank.
    public static func shown(_ goal: JSON?) -> JSON? {
        guard let goal, goal != .null else { return nil }
        return objective(goal).isEmpty ? nil : goal
    }

    public static func objective(_ goal: JSON) -> String {
        goal["objective"].string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func paused(_ goal: JSON) -> Bool { goal["status"].string == "paused" }

    /// The native request that sets, pauses, resumes or clears the goal. Clearing is only said when no objective is
    /// given and the goal is not being paused; a blank objective is never sent.
    public static func request(objective: String?, paused: Bool = false) -> (method: String, params: JSON) {
        let trimmed = objective?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if objective == nil && !paused { return ("thread/goal/clear", ["origin": "user"]) }
        var params: JSON = ["origin": "user", "status": .string(paused ? "paused" : "active")]
        if !trimmed.isEmpty { params["objective"] = .string(trimmed) }
        return ("thread/goal/set", params)
    }
}
