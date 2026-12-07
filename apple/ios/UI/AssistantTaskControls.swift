import SwiftUI
import PocketCore

struct TaskFollowupComposer: View {
    @EnvironmentObject private var model: PocketModel
    let task: JSON
    let context: AssistantContext
    @State private var text = ""
    @State private var revision: UInt64 = 0
    @State private var loaded = false
    @State private var scope = ""
    @StateObject private var attachments = AssistantAttachmentDraft()
    private var current: Bool { context.matches(computer: model.computer?.id, state: model.assistant, generation: model.generation) }
    private var entries: [OutboxEntry] { model.outbox.filter { $0.scope == scope && ![.accepted, .cancelled].contains($0.state) } }
    private var receiptFloor: UInt64 {
        model.admittedTaskDraft(DraftSnapshot(), scope: scope, entries: model.outbox).revision
    }
    var body: some View {
        AssistantReadingCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(["done", "failed"].contains(task["status"].string) ? "基于成果继续" : "补充要求").pocketText(PType.titleSmall)
                ForEach(entries) { entry in
                    Text(entry.draft).pocketText(PType.bodySmall)
                    Text(entry.state == .waiting ? "已保存，等待这项任务的原对话就绪" : entry.state == .rejected ? "这条补充未被接收" : "正在确认发送结果").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                    if entry.state == .rejected { Button("取回编辑") { edit(entry.draft) } }
                    if entry.state == .waiting { Button("撤回") { model.run { try await model.store?.cancelWaiting(entry.id); try await model.refreshOutbox(); if current { edit(entry.draft) } } } }
                }
                ReferenceEditor(text: Binding(get: { text }, set: edit), placeholder: "写下补充要求", minHeight: 90,
                                editable: loaded, accessibilityID: "assistant-task-followup")
                    .background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.field))
                    .overlay(RoundedRectangle(cornerRadius: PRadii.field).strokeBorder(PColor.line.opacity(0.5), lineWidth: 1).allowsHitTesting(false))
                    .disabled(!loaded)
                AssistantAttachmentPicker(draft: attachments)
                Button("发送到此任务") {
                    let sent = text, sentRevision = revision
                    model.run("task-followup:" + task["id"].string) {
                        try await model.sendTaskFollowup(task: task, text: sent, revision: sentRevision, context: context, attachments: attachments.items)
                        if text == sent, revision == sentRevision { edit("") }
                    }
                }.buttonStyle(PocketButtonStyle(primary: true))
                    .disabled(!loaded || !current || !model.online || !model.assistant.ready || task["reconciliation_required"] != false || (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.items.isEmpty) || entries.contains(where: { $0.state == .waiting || $0.state.unresolved }) || model.busy.contains("task-followup:" + task["id"].string))
            }.padding(16)
        }.task {
            scope = AssistantTaskActions.scope(task: task, context: context, fallbackConversation: model.assistant.conversation)
            guard let store = model.store else { return }
            do {
                let saved = try await store.readDraft(scope: scope)
                let journal = try await store.outbox(computer: context.computer)
                guard current else { return }
                let admitted = model.admittedTaskDraft(saved, scope: scope, entries: journal)
                text = admitted.text; revision = admitted.revision; loaded = true
                try await attachments.load(scope, model: model)
            } catch { model.storageError = PocketModel.friendly(error) }
        }.onChange(of: model.outbox.map { "\($0.id):\($0.state)" }) { _, _ in model.run { try await attachments.load(scope, model: model) } }
        .onChange(of: receiptFloor) { _, floor in
            guard loaded, current, revision < floor else { return }
            text = ""; revision = floor
        }
    }
    private func edit(_ value: String) {
        text = value; revision = max(revision, receiptFloor) &+ 1
        let version = revision, savedScope = scope
        guard loaded, let store = model.store else { return }
        Task { do { try await store.saveDraft(value, scope: savedScope, revision: version) } catch { model.storageError = PocketModel.friendly(error) } }
    }
}

struct TaskMemoryControls: View {
    @EnvironmentObject private var model: PocketModel
    let taskID: String
    let context: AssistantContext
    private var blocker: String? { AssistantTaskActions.memoryBlocker(taskID: taskID, snapshot: model.assistant.raw) }
    private var used: [String] { AssistantTaskActions.usedMemories(taskID: taskID, snapshot: model.assistant.raw) }
    var body: some View {
        PSection("这项任务的记忆") {
            VStack(alignment: .leading, spacing: 12) {
                if model.supports("assistant/task/memory") {
                    Toggle("使用已有记忆", isOn: Binding(get: { blocker == nil }, set: { enabled in
                        model.run("task-memory:" + taskID) { try await model.setTaskMemory(taskID, enabled: enabled, context: context) }
                    })).disabled(!model.online || !context.matches(computer: model.computer?.id, state: model.assistant, generation: model.generation) || model.busy.contains("task-memory:" + taskID) || (blocker != nil && blocker != taskID))
                }
                if let blocker, blocker != taskID {
                    Text("原任务已停用记忆；继续任务沿用这个选择。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                    NavigationLink("打开原任务") { AssistantTaskView(taskID: blocker) }
                }
                if used.isEmpty { Text("尚未记录使用过的记忆。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted) }
                ForEach(used, id: \.self) { id in
                    if let memory = model.assistant.raw["memories"].array.first(where: { $0["id"].string == id }) { MarkdownView(text: memory["text"].string) }
                    else { Text("使用过的记忆已移除").pocketText(PType.bodySmall).foregroundStyle(PColor.muted) }
                }
            }.padding(16)
        }.accessibilityIdentifier("assistant-task-memory")
    }
}
