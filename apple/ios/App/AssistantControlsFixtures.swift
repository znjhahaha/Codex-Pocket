#if DEBUG
import Foundation
import PocketCore

extension PocketModel {
    private var assistantControlsFixtureRequested: Bool {
        testFixture && ProcessInfo.processInfo.arguments.contains("--assistant-controls-fixture")
    }
    var assistantControlsFixtureSnapshot: JSON? {
        assistantControlsFixtureRequested && assistant.raw["assistantControlsFixture"] == true ? assistant.raw : nil
    }
    /// Layers on the existing explicit Assistant UI fixture; never runs in production or normal Debug launches.
    func installAssistantControlsFixtureIfRequested() {
        guard assistantControlsFixtureRequested, assistantControlsFixtureSnapshot == nil else { return }
        let now = Date(), at = Int64(now.addingTimeInterval(-6 * 3600).timeIntervalSince1970 * 1000)
        let zone = try! AssistantSchedule.zone("UTC", now: now)
        assistant.raw["assistantControlsFixture"] = true
        assistant.raw["defaultFolder"] = "/Users/pocket/Conversations"
        assistant.raw["schedules"] = [["id": "expired-once", "missed_policy": "skip", "paused": false,
                                      "spec": ["prompt": "整理昨天的项目记录", "directory": "/Users/pocket/Assistant", "writes": true,
                                               "zone": zone, "kind": ["Once": ["at_ms": .integer(at)]]]]]
        capabilities.formUnion(["assistant/prepare", "assistant/schedule/update"])
    }
    func mutateAssistantControlsFixture(_ action: WireAction, scope: String, context: AssistantContext) async throws -> JSON? {
        guard assistantControlsFixtureSnapshot != nil else { return nil }
        guard let store else { throw PocketError.storage("fixture_store") }
        try checkAssistantContext(context)
        var next = assistant.raw
        switch action.method {
        case "assistant/prepare":
            guard let folder = action.params["folder"].optionalString else { return nil }
            try AssistantFolder.validate(folder)
            next["defaultFolder"] = ProcessInfo.processInfo.arguments.contains("--assistant-folder-mismatch") ? "/Users/pocket/Other" : .string(folder)
        case "assistant/schedule/update":
            guard var schedule = next["schedules"].array.first(where: { $0["id"] == action.params["scheduleId"] }) else { throw PocketError.protocolFailure("fixture_schedule") }
            guard action.params["spec"]["kind"] == schedule["spec"]["kind"], action.params["spec"]["zone"] == schedule["spec"]["zone"],
                  action.params["spec"]["writes"] == schedule["spec"]["writes"] else { throw PocketError.protocolFailure("fixture_one_shot_changed") }
            let directory = schedule["spec"]["directory"]
            schedule["spec"] = action.params["spec"].merging(["directory": directory])
            schedule["missed_policy"] = action.params["missedPolicy"]
            next["schedules"] = [schedule]
        default: return nil
        }
        let entry = OutboxEntry(computer: context.computer, scope: scope, action: action)
        try await store.enqueue(entry)
        guard try await store.claim(entry.id) != nil else { throw PocketError.uncertain(entry.id) }
        try checkAssistantContext(context)
        let reply: JSON = ["accepted": true, "commandId": .string(entry.id)]
        try await store.settle(entry.id, state: .accepted, result: reply)
        assistant.read(next)
        try await refreshOutbox()
        return reply
    }
}
#endif
