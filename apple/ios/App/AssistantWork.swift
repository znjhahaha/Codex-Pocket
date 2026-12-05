import Foundation
import PocketCore

extension PocketModel {
    func openAssistantWork(_ task: JSON) async throws {
        let context = try assistantContext()
        guard let thread = AssistantTimeline.thread(task, raw: assistant.raw), let runtime = runtimes.first(where: { $0.id == context.runtime }) else { throw PocketError.unavailable("工作对话还在准备") }
        let value = try await native("thread/read", ["threadId": .string(thread), "includeTurns": false], runtime: runtime.id)
        try checkAssistantContext(context)
        let raw = value["thread"].isNull ? value : value["thread"]
        guard raw["id"].string == thread else { throw PocketError.protocolFailure("assistant_work_thread") }
        try await open(Chat(key: ThreadKey(computer: context.computer, store: runtime.storeID, thread: thread), runtimeID: runtime.id, raw: raw))
    }
    func endAssistantRequest(_ request: JSON) async throws {
        guard assistant.raw["pendingRequests"].array.contains(request), request["method"].string == "item/tool/call", request["recoveryAction"].string == "reject_original_tool_answer" else { throw PocketError.staleConnection }
        _ = try await assistantAction("assistant/respond", fields: ["operationId": request["operationId"], "requestId": request["requestId"], "response": ["Approval": ["approved": false]]], scope: "assistant-recovery:\(request["operationId"].string):\(request["requestId"].string)")
    }
}
