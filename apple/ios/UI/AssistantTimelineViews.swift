import SwiftUI
import PocketCore

struct AssistantTimelineItemView: View {
    @EnvironmentObject private var model: PocketModel
    let row: AssistantTimelineRow
    var showAuthor = true
    var body: some View {
        switch row.kind {
        case .message:
            if let message = row.message {
                if message.role == "User" {
                    VStack(alignment: .trailing, spacing: 4) {
                        if showAuthor { Text("你").pocketText(PType.labelSmall).foregroundStyle(PColor.faint).padding(.trailing, 6) }
                        ReferenceMessage(text: StashText.displayed(message.text)).padding(.horizontal, 14).padding(.vertical, 10).background(PColor.fillStrong, in: RoundedRectangle(cornerRadius: PRadii.card))
                    }.frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 36)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        if showAuthor { AssistantReplyAuthor(streaming: message.operation == model.assistant.streamOperation) }
                        AssistantReplySurface(text: message.text)
                    }
                }
            }
        case .task: AssistantWorkReference(task: row.value)
        case .group:
            VStack(alignment: .leading, spacing: 8) {
                Text(row.value["title"].string).pocketText(PType.titleSmall)
                ForEach(row.value["tasks"].array, id: \.["id"]) { AssistantWorkReference(task: $0) }
            }
        case .question:
            if row.value["phase"].string == "Waiting", !row.value["suspended"].bool { AssistantQuestionView(operation: row.value) }
        case .activity: AssistantActivityView(operation: row.value)
        case .result: AssistantReplySurface(text: AssistantTimeline.displayText(row.value["result"].string))
        case .handoff:
            VStack(alignment: .leading, spacing: 8) {
                Text("这条消息尚未开始").pocketText(PType.titleSmall)
                Text("电脑保留了原消息。恢复后继续处理，并保留原操作记录。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                Button("恢复这条消息") { model.run("handoff:" + row.value["id"].string) { _ = try await model.assistantAction("assistant/resume", fields: ["operationId": row.value["id"]]) } }.buttonStyle(PocketButtonStyle()).disabled(!model.online)
            }
        case .recovery:
            VStack(alignment: .leading, spacing: 8) {
                Text("有一项操作需要恢复").pocketText(PType.titleSmall)
                Text("电脑保留了一项尚未结束的请求。结束原请求并核对结果后，可以继续对话；不会重新执行。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                Button("结束原操作") { model.run("recover:" + row.id) { try await model.endAssistantRequest(row.value) } }.buttonStyle(PocketButtonStyle()).disabled(!model.online || model.outbox.contains { $0.method == "assistant/respond" && $0.state.unresolved })
            }
        case .endedQuestion:
            AssistantReadingCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text(["completed": "这轮对话已结束", "failed": "这轮对话遇到问题", "interrupted": "这轮对话已中断"][row.value["native_terminal"].string] ?? "这轮对话已结束").pocketText(PType.titleSmall)
                    MarkdownView(text: row.value["question"]["text"].string)
                    Text(AssistantEndedInput.status(row.value)).pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                }.padding(16)
            }
        case .history:
            AssistantReadingCard { VStack(alignment: .leading, spacing: 8) {
                Text("已结束的请求").pocketText(PType.labelSmall).foregroundStyle(PColor.muted)
                ForEach(AssistantQuestionHistory.questions(row.value["item"])) { question in
                    Text(question.question).pocketText(PType.body)
                    Text(question.answer).pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                }
            }.padding(16) }
        case .delivery:
            Text((["unknown": "待确认送达", "sending": "正在送达", "paused": "暂停送达", "queued": "已排队", "pending": "等待接收", "failed": "未能送达"][row.value["status"].string] ?? statusLabel(row.value["status"].string)) + " · " + row.value["message"].string).pocketText(PType.labelSmall).foregroundStyle(PColor.muted).lineLimit(3)
        }
    }
}

enum AssistantEndedInput {
    static func status(_ input: JSON) -> String {
        let answer = input["answer_state"].string
        switch input["resolution"].string {
        case "resolved": return answer == "submitted" ? "回答已提交，原请求已结束。" : answer == "not_submitted" ? "原请求已结束，未提交回答。" : "原请求已结束，回答是否送达仍待核对。"
        case "unresolved": return answer == "submitted" ? "回答已提交，原请求尚未确认结束。" : answer == "not_submitted" ? "这轮结束时未提交回答，原请求尚未确认结束。" : "回答结果尚未确认，请先核对原请求。"
        default: return "原请求状态尚未确认，请先核对结果。"
        }
    }
}

struct AssistantWorkReference: View {
    @EnvironmentObject private var model: PocketModel
    let task: JSON
    var nested = false
    @State private var brief = false
    @State private var confirm: String?
    @State private var details = false
    private var job: JSON { AssistantTimeline.job(task, raw: model.assistant.raw) }
    private var active: Bool { ["running", "queued", "waiting_user"].contains(task["status"].string) }
    private var unknown: Bool { task["reconciliation_required"].bool || task["status"].string == "unknown" }
    private var files: [JSON] { model.assistant.raw["artifacts"].array.filter { $0["taskId"] == task["id"] || $0["task_id"] == task["id"] } }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AssistantReadingCard {
                HStack(spacing: 0) {
                    Button {
                        if AssistantTimeline.thread(task, raw: model.assistant.raw) != nil { model.run("assistant-work-open") { try await model.openAssistantWork(task) } }
                        else { details = true }
                    } label: {
                        HStack(spacing: 10) {
                            PocketGlyph(icon: active ? "ChatBubbleOutline" : task["status"].string == "done" ? "CheckCircle" : "ChatBubbleOutline", size: 18, working: active)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(job["title"].optionalString ?? task["prompt"].string).pocketText(PType.label).lineLimit(1)
                                Text([job["directory"].optionalString.map(SessionsPresentation.pathName), statusLabel(task["status"].string), job["readyToMerge"].bool ? "待合入" : nil].compactMap { $0 }.joined(separator: " · ")).pocketText(PType.caption).foregroundStyle(PColor.muted).lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            PocketGlyph(icon: "ChevronRight", size: 16).foregroundStyle(PColor.faint)
                        }.padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 10)
                    }.buttonStyle(PocketRowButtonStyle()).accessibilityIdentifier("assistant-work-open:" + task["id"].string)
                    PocketActionMenu(title: "工作选项", identifier: "assistant-work-more:" + task["id"].string, actions: actions).frame(width: 48, height: 48)
                }
            }.padding(.trailing, nested ? 0 : 36).pocketMorphSource("Task:" + task["id"].string)
            if !files.isEmpty { NavigationLink { AssistantArtifactsView(taskID: task["id"].string) } label: { PocketLabel("\(files.count) 个文件", icon: "Description").pocketText(PType.labelSmall).foregroundStyle(PColor.muted).frame(minHeight: 48) } }
        }.navigationDestination(isPresented: $details) { AssistantTaskView(taskID: task["id"].string) }
            .pocketSheet(isPresented: $brief) { NavigationStack { AssistantPage { Text(task["prompt"].string).pocketText(PType.body); if !task["assignment"]["completion_criteria"].string.isEmpty { Text(task["assignment"]["completion_criteria"].string).pocketText(PType.bodySmall) }; if !job["detail"].string.isEmpty { Text(job["detail"].string).pocketText(PType.bodySmall) } }.pocketNavigation(title: "工作说明") } }
            .pocketDialog(confirm == "merge" ? "将这项工作的改动合并到项目？" : confirm == "pause" ? "停止这项工作？" : "丢弃此任务的独立工作区？", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), confirm: confirm == "merge" ? "合并" : confirm == "pause" ? "停止" : "丢弃", destructive: confirm == "discard_worktree", onConfirm: { if let confirm { act(confirm) } })
    }
    private var actions: [PocketMenuAction] {
        var result: [PocketMenuAction] = []
        if active { result.append(PocketMenuAction("停止", icon: "StopCircle", enabled: model.online) { confirm = "pause" }) }
        if !unknown, task["status"].string == "paused" { result.append(PocketMenuAction("继续", icon: "Play", enabled: model.online) { act("resume") }) }
        if !unknown, task["status"].string == "failed" { result.append(PocketMenuAction("重试", icon: "Refresh", enabled: model.online) { act("retry") }) }
        if job["readyToMerge"].bool { result.append(PocketMenuAction("合入改动", icon: "CallSplit", enabled: model.online) { confirm = "merge" }) }
        if !active, !job["branch"].string.isEmpty, job["mergedAtMs"].isNull, job["discardedAtMs"].isNull { result.append(PocketMenuAction("丢弃分支", icon: "DeleteOutline", enabled: model.online) { confirm = "discard_worktree" }) }
        result.append(PocketMenuAction("工作说明", icon: "Description") { brief = true }); return result
    }
    private func act(_ action: String) {
        let method = ["pause", "resume"].contains(action) ? "assistant/task/\(action)" : "assistant/v2/task/\(action)"
        model.run(method + task["id"].string) { _ = try await model.assistantAction(method, fields: ["taskId": task["id"]]) }
    }
}

struct AssistantActivityView: View {
    let operation: JSON
    @State private var expanded = false
    private var motion = PocketMotionPolicy()
    init(operation: JSON) { self.operation = operation }
    private var steps: [JSON] { operation["activity"].array.map { step in
        guard step["status"].string == "running" else { return step }
        let phase = operation["phase"].string
        return step.merging(["status": .string(phase == "Failed" ? "failed" : phase == "Paused" ? "interrupted" : phase == "Completed" || phase == "Unknown" ? "unknown" : "running")])
    } }
    private var label: String {
        if let active = steps.last(where: { $0["status"].string == "running" }) { return (operation["suspended"].bool ? "正在停止 · " : operation["phase"].string == "Waiting" ? "等待确认 · " : "") + active["label"].string }
        let failures = steps.filter { $0["status"].string == "failed" }.count
        if failures > 0 { return operation["phase"].string == "Failed" ? "没能完成" : failures == 1 ? "有一步没成功" : "有 \(failures) 步没成功" }
        if steps.contains(where: { $0["status"].string == "interrupted" }) { return "已中断" }
        return steps.contains { $0["status"].string == "unknown" } ? "状态待确认" : "已处理"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(motion.animation(PocketMotion.unfold)) { expanded.toggle() } } label: {
                HStack(spacing: 6) { Text(label).pocketText(PType.labelSmall).lineLimit(1); PocketGlyph(icon: "ExpandMore", size: 15).rotationEffect(.degrees(expanded ? 180 : 0)); Spacer(minLength: 0) }.padding(.vertical, 6)
            }.buttonStyle(PocketRowButtonStyle()).foregroundStyle(operation["phase"].string == "Failed" ? PColor.danger : PColor.muted)
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(steps, id: \.["id"]) { step in
                        VStack(alignment: .leading, spacing: 2) {
                            Text((["running": "进行中", "completed": "已完成", "failed": "没成功", "interrupted": "已中断"][step["status"].string] ?? "待确认") + " · " + step["label"].string).pocketText(PType.bodySmall)
                            if !step["detail"].string.isEmpty { Text(step["detail"].string).pocketText(PType.caption) }
                        }
                    }
                }.foregroundStyle(PColor.muted).padding(.leading, 4).padding(.top, 2).padding(.bottom, 6).transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }
        }.accessibilityIdentifier("assistant-activity:" + operation["id"].string)
    }
}
