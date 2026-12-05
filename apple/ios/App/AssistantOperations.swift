import Foundation
import PocketCore

extension PocketModel {
    /// Use the shared durable journal and dispatcher, with one admission fence around store awaits.
    func mutateAssistant(_ action: WireAction, scope: String, context: AssistantContext) async throws -> JSON {
        try checkAssistantContext(context)
        #if DEBUG
        if let reply = try await mutateAssistantControlsFixture(action, scope: scope, context: context) { return reply }
        #endif
        guard online, let store, let client = connection else { throw PocketError.unavailable("连接电脑后可继续，输入已保留。") }
        let pending = try await store.outbox(computer: context.computer)
        try checkAssistantContext(context)
        guard connection === client else { throw PocketError.staleConnection }
        if let blocking = pending.first(where: { $0.state.unresolved && ($0.scope == scope || $0.scope == "global") }) { throw PocketError.uncertain(blocking.id) }
        let entry = OutboxEntry(computer: context.computer, scope: scope, action: action)
        try await store.enqueue(entry)
        do {
            try checkAssistantContext(context)
            guard connection === client else { throw PocketError.staleConnection }
        } catch {
            // This row has never reached dispatch. A later connection must not send it.
            try await store.cancelWaiting(entry.id)
            throw error
        }
        return try await dispatch(entry.id)
    }
    func assistantContext() throws -> AssistantContext {
        guard let computer else { throw PocketError.unavailable("请先连接电脑。") }
        return AssistantContext(computer: computer.id, state: assistant, generation: generation)
    }
    func checkAssistantContext(_ context: AssistantContext) throws {
        guard context.matches(computer: computer?.id, state: assistant, generation: generation) else { throw PocketError.staleConnection }
    }
    var assistantWorkspaces: [Chat] {
        chats.filter { chat in
            chat.key.computer == computer?.id && !chat.subagent && !chat.conflict &&
                runtimes.contains { $0.id == chat.runtimeID && $0.storeID == chat.key.store && $0.online }
        }
    }
    func readAssistantProject(_ chat: Chat, context: AssistantContext) async throws -> AssistantProjectProof {
        try checkAssistantContext(context)
        guard online, capabilities.contains("assistant/project/read"), assistantWorkspaces.contains(where: { $0.key == chat.key && $0.runtimeID == chat.runtimeID }) else { throw PocketError.unavailable("这个项目当前无法读取权限，可在电脑上确认后重试。") }
        let value = try await read("assistant/project/read", ["runtimeId": .string(context.runtime), "sourceRuntimeId": .string(chat.runtimeID), "sourceConfigStoreId": .string(chat.key.store), "threadId": .string(chat.key.thread)])
        try checkAssistantContext(context)
        guard assistantWorkspaces.contains(where: { $0.key == chat.key && $0.runtimeID == chat.runtimeID }) else { throw PocketError.staleConnection }
        return try AssistantProjectProof(chat: chat, context: context, reply: value)
    }
    func saveAssistantSchedule(_ draft: AssistantScheduleDraft, existing: JSON?, project: Chat?, context: AssistantContext) async throws {
        try checkAssistantContext(context)
        if let existing {
            guard let current = assistant.raw["schedules"].array.first(where: { $0["id"] == existing["id"] }),
                  current["spec"] == existing["spec"], current["missed_policy"] == existing["missed_policy"] else {
                throw PocketError.unavailable("这项安排已在电脑上变更，请重新打开后编辑。")
            }
        }
        // A tap on Save is an explicit request to read existing permission, never to acquire it.
        let proof: AssistantProjectProof?
        if existing == nil, let project, draft.writes { proof = try await readAssistantProject(project, context: context) } else { proof = nil }
        try checkAssistantContext(context)
        let action = try draft.action(runtime: context.runtime, existing: existing, project: project, proof: proof, context: context)
        _ = try await assistantAction(action.method, fields: action.params.object.filter { $0.key != "runtimeId" }, scope: "assistant-schedule:\(context.computer):\(existing?["id"].string ?? "new")", context: context)
        let verified = try await readAssistantForContext(context)
        if let existing {
            guard let saved = verified["schedules"].array.first(where: { $0["id"] == existing["id"] }), saved["spec"]["prompt"] == action.params["spec"]["prompt"],
                  saved["spec"]["writes"] == existing["spec"]["writes"], saved["spec"]["directory"] == existing["spec"]["directory"], saved["missed_policy"] == action.params["missedPolicy"],
                  saved["spec"]["kind"] == action.params["spec"]["kind"] else { throw PocketError.unavailable("电脑已接收修改，尚未读回相同的安排。请重新打开查看结果。") }
        }
    }
    func updateAssistantModel(coordinator: Bool, model: String? = nil, effort: String? = nil, selectingEffort: Bool, context: AssistantContext) async throws {
        try checkAssistantContext(context)
        let patch = try AssistantModels.patch(settings: assistant.raw["settings"], models: AssistantModels.catalog(assistant.raw["models"]), coordinator: coordinator, model: model, effort: effort, selectingEffort: selectingEffort)
        _ = try await assistantAction("assistant/settings/update", fields: ["patch": patch], context: context)
        let verified = try await readAssistantForContext(context)
        guard patch.object.allSatisfy({ verified["settings"][$0.key] == $0.value }) else { throw PocketError.unavailable("电脑已接收选择，尚未读回相同的模型设置。") }
    }
    func saveAssistantDefaultFolder(_ folder: String, context: AssistantContext) async throws -> String {
        try checkAssistantContext(context)
        guard online, capabilities.contains("assistant/prepare"), !context.identity.isEmpty else { throw PocketError.unavailable("助理就绪后可选择新对话的资料目录。") }
        return try await AssistantFolder.save(folder, context: context, write: { action in
            _ = try await self.mutateAssistant(action, scope: "assistant-control:\(context.computer)", context: context)
        }, read: { try await self.readAssistantFolderSnapshot(context) })
    }
    func checkAssistantFolderScope(_ context: AssistantContext) throws {
        // Preparation may replace the runtime, while the selected host/profile must remain exact.
        guard computer?.id == context.computer, generation == context.generation, assistant.identity == context.identity,
              context.conversation.isEmpty || assistant.conversation == context.conversation else { throw PocketError.staleConnection }
    }
    func readAssistantFolderSnapshot(_ context: AssistantContext) async throws -> JSON {
        try checkAssistantFolderScope(context)
        var params: JSON = ["after": 0, "limit": 50, "models": true]
        if !context.conversation.isEmpty { params["conversationId"] = .string(context.conversation) }
        let value: JSON
        #if DEBUG
        if let fixture = assistantControlsFixtureSnapshot { value = fixture }
        else { value = try await read("assistant/read", params) }
        #else
        value = try await read("assistant/read", params)
        #endif
        try checkAssistantFolderScope(context)
        var state = AssistantState(); state.read(value)
        guard value["fresh"] == true, state.identity == context.identity,
              context.conversation.isEmpty || state.conversation == context.conversation else { throw PocketError.staleConnection }
        assistant.read(value)
        return value
    }
    func verifyAssistantDefaultFolder(_ folder: String, context: AssistantContext) async throws -> String {
        try AssistantFolder.verified(await readAssistantFolderSnapshot(context), requested: folder, context: context)
    }
    func prepareAssistantIfSafe() async throws {
        guard tab == 2, online, capabilities.contains("assistant/prepare"), assistant.needsAutomaticPreparation, let store else { return }
        let context = try assistantContext()
        // A cached "fresh" flag from the prior launch cannot authorize first-open preparation.
        var params: JSON = ["after": 0, "limit": 1]
        if !context.conversation.isEmpty { params["conversationId"] = .string(context.conversation) }
        let snapshot = try await read("assistant/read", params)
        try checkAssistantContext(context)
        var fresh = AssistantState(); fresh.read(snapshot)
        guard fresh.identity == context.identity, fresh.runtime == context.runtime,
              fresh.needsAutomaticPreparation else { return }
        let entries = try await store.outbox(computer: context.computer)
        try checkAssistantContext(context)
        guard tab == 2, online, assistant.needsAutomaticPreparation,
              !entries.contains(where: { $0.method == "assistant/prepare" && $0.params["scopeId"].string == context.identity && $0.state != .cancelled }) else { return }
        _ = try await assistantAction("assistant/prepare", context: context)
    }
    func arriveAtAssistant() {
        run("assistant-auto-prepare") {
            do { try await self.loadAssistant(); try await self.prepareAssistantIfSafe() }
            catch is CancellationError {}
            catch PocketError.staleConnection {}
            catch PocketError.uncertain(_) { try? await self.reconcileCommands() }
            catch PocketError.storage(let message) { throw PocketError.storage(message) }
            catch {
                // Polling obtains the backend's preparation failure card. Arrival is otherwise quiet.
                self.lastAssistantFailure = self.lastAssistantFailure ?? Date()
            }
        }
    }
    func admittedTaskDraft(_ snapshot: DraftSnapshot, scope: String, entries: [OutboxEntry]) -> DraftSnapshot {
        AssistantTaskActions.draftAfterTransfer(snapshot, scope: scope, receiptFloor: draftAcceptanceFloor[scope] ?? 0, entries: entries)
    }
    func sendTaskFollowup(task original: JSON, text: String, revision: UInt64, context: AssistantContext, attachments: [DraftAttachment] = []) async throws {
        try checkAssistantContext(context)
        guard online, let store else { throw PocketError.unavailable("连接电脑后可继续这项任务。") }
        let conversation = AssistantTaskActions.conversation(original, fallback: assistant.conversation)
        let scope = AssistantTaskActions.scope(task: original, context: context, fallbackConversation: conversation)
        let snapshot = try await read("assistant/read", ["conversationId": .string(conversation), "after": 0, "limit": 1])
        try checkAssistantContext(context)
        var target = AssistantState(); target.read(snapshot)
        guard target.identity == context.identity, target.runtime == context.runtime, target.conversation == conversation, target.accepting,
              let task = snapshot["tasks"].array.first(where: { $0["id"] == original["id"] }),
              AssistantTaskActions.conversation(task, fallback: conversation) == conversation else { throw PocketError.unavailable("任务还在同步，补充要求已保留。") }
        try AssistantAttachments.validate(attachments)
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !attachments.isEmpty ? "请结合附件继续这项任务。" : text
        let action = try AssistantTaskActions.followup(task: task, context: context, fallbackConversation: conversation, text: StashText.wire(prompt, notes: notes))
        try await store.saveDraft(text, scope: scope, revision: revision)
        try checkAssistantContext(context)
        let entry = OutboxEntry(computer: context.computer, scope: scope, action: action, draft: text, draftRevision: revision, attachmentIDs: Set(attachments.map(\.id)))
        try await retainAssistantAttachments(attachments, entry: entry); try await store.enqueue(entry)
        admitDraftReceipt(scope: scope, nextRevision: revision &+ 1)
        try await store.consumeDraft(scope: scope, sent: text, revision: revision)
        try checkAssistantContext(context)
        try await refreshOutbox()
        // Existing waiting-outbox reconciliation dispatches once against the original conversation.
        run("assistant-drain") { try await self.drainAssistant() }
    }
    func setTaskMemory(_ taskID: String, enabled: Bool, context: AssistantContext) async throws {
        try checkAssistantContext(context)
        guard assistant.raw["tasks"].array.contains(where: { $0["id"].string == taskID }) else { throw PocketError.staleConnection }
        _ = try await assistantAction("assistant/task/memory", fields: ["taskId": .string(taskID), "enabled": .bool(enabled)], context: context)
        let verified = try await readAssistantForContext(context)
        guard verified["memoryDisabledTasks"].array.contains(.string(taskID)) == !enabled else { throw PocketError.unavailable("电脑已接收记忆设置，正在等待读回结果。") }
    }
    func readAssistantForContext(_ context: AssistantContext) async throws -> JSON {
        try checkAssistantContext(context)
        var params: JSON = ["after": 0, "limit": 50, "models": true]
        if !context.conversation.isEmpty { params["conversationId"] = .string(context.conversation) }
        let value: JSON
        #if DEBUG
        if let fixture = assistantControlsFixtureSnapshot { value = fixture }
        else { value = try await read("assistant/read", params) }
        #else
        value = try await read("assistant/read", params)
        #endif
        try checkAssistantContext(context)
        var result = AssistantState(); result.read(value)
        guard result.identity == context.identity, result.runtime == context.runtime,
              context.conversation.isEmpty || result.conversation == context.conversation else { throw PocketError.staleConnection }
        assistant.read(value)
        return value
    }
}
