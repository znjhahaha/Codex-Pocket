#if DEBUG
import Foundation
import PocketCore

extension PocketModel {
    private var conversationPermissionsFixtureRequested: Bool {
        testFixture && ProcessInfo.processInfo.arguments.contains("--conversation-permissions-fixture")
    }
    var conversationPermissionsFixture: JSON? {
        guard conversationPermissionsFixtureRequested, let value = selected?.raw["permissionFixture"], !value.isNull else { return nil }
        return value
    }
    func installConversationPermissionsFixtureIfRequested() {
        guard conversationPermissionsFixtureRequested, conversationPermissionsFixture == nil, var chat = selected else { return }
        chat.raw["permissionFixture"] = ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread), "status": "ready", "revision": "fixture-before", "currentPresetId": "request",
            "presets": [["id": "request", "label": "请求批准", "description": "编辑工作区外文件及访问网络时请求批准", "enabled": true],
                        ["id": "auto", "label": "帮我批准", "enabled": false, "reason": "当前原生协议未提供自动审批"],
                        ["id": "full", "label": "完全访问权限", "description": "不受工作区或网络沙箱限制", "enabled": true]]]
        selected = chat
        capabilities.formUnion(["thread/permissions/read", "thread/permissions/update", "thread/access/read"])
    }
    var conversationPermissionsFixtureAccess: JSON {
        let desktop = ProcessInfo.processInfo.arguments.contains("--permission-needs-desktop")
        return ["threadId": .string(selected?.key.thread ?? ""), "runtimeId": .string(selected?.runtimeID ?? ""),
                "ownerRuntimeId": .string(selected?.runtimeID ?? ""), "phase": desktop ? "blocked" : "ready",
                "canSend": .bool(!desktop), "mode": "desktop"]
    }
    func writeConversationPermissionsFixture(_ action: WireAction, commandID: String) throws -> JSON? {
        guard var state = conversationPermissionsFixture, var chat = selected else { return nil }
        guard action.method == "thread/permissions/update", action.params["runtimeId"].string == chat.runtimeID,
              action.params["threadId"].string == chat.key.thread, action.params["expectedRevision"] == state["revision"],
              action.params["commandId"].isNull else { throw DefiniteRejection(code: "rejected") }
        let requested = action.params["presetId"]
        guard state["presets"].array.contains(where: { $0["id"] == requested && $0["enabled"] == true }) else { throw DefiniteRejection(code: "unsupported") }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--permission-uncertain") { throw PocketError.uncertain(commandID) }
        var ack = state; ack["currentPresetId"] = requested; ack["revision"] = .string("fixture-" + commandID)
        if !args.contains("--permission-readback-mismatch") { state = ack }
        chat.raw["permissionFixture"] = state; selected = chat
        return ack
    }
}
#endif
