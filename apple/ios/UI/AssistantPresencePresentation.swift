import SwiftUI
import PocketCore

struct AssistantPresencePresentation {
    enum Mood { case ready, working, asking, arriving, away, paused, blocked }
    let mood: Mood
    var line: String?
    var note: String?
    var mark: Color {
        switch mood { case .ready, .working: PColor.positive; case .asking, .blocked: PColor.warning; default: PColor.faint }
    }
    static func read(_ state: AssistantState, online: Bool, connecting: Bool, elapsed: TimeInterval, reading: Bool, readFailed: Bool) -> Self {
        if state.raw["paused"].bool { return Self(mood: .paused, line: "已暂停", note: "助理已暂停，可在助理设置里恢复") }
        if !online && !connecting { return Self(mood: .away, line: "暂时联系不上电脑", note: "消息先留在手机上，连上电脑后自动送达") }
        if !online { return Self(mood: .arriving, line: elapsed >= 6 ? "正在连接" : nil) }
        if state.failure != nil { return Self(mood: .blocked, line: "需要你看一下") }
        if state.ready && !state.questions.isEmpty { return Self(mood: .asking, line: "\(state.questions.count) 项等你确认") }
        if state.ready && !state.streamText.isEmpty { return Self(mood: .working, line: "正在处理") }
        if reading || !state.ready || readFailed {
            return elapsed >= 30 ? Self(mood: .arriving, line: "电脑上的助理暂时没有响应", note: "消息先留在手机上，助理恢复后自动送达") : Self(mood: .arriving, line: elapsed >= 6 ? "稍等一下" : nil)
        }
        return state.running ? Self(mood: .working, line: "正在处理") : Self(mood: .ready)
    }
}

struct AssistantAttentionBar: View {
    @EnvironmentObject private var model: PocketModel
    @State private var opened = false
    private var running: [JSON] { model.assistant.raw["tasks"].array.filter { ["running", "queued"].contains($0["status"].string) && !$0["reconciliation_required"].bool } }
    private var questions: [JSON] { model.assistant.questions }
    private var summary: String? {
        if let first = questions.first {
            let task = model.assistant.raw["tasks"].array.first { $0["id"] == first["task_id"] }
            return "\(questions.count) 项待你处理 · " + (first["question"]["kind"].string == "Approval" ? "审批" : "回答问题") + (task.map { " · " + $0["prompt"].string } ?? "")
        }
        if let first = running.first { return "\(running.count) 个任务进行中 · " + first["prompt"].string }
        return nil
    }
    var body: some View {
        if let summary {
            Button { opened = true } label: {
                HStack(spacing: 8) {
                    PocketGlyph(icon: questions.isEmpty ? "LoaderCircle" : "ErrorOutline", size: 18, working: questions.isEmpty).foregroundStyle(questions.isEmpty ? PColor.accent : PColor.warning)
                    Text(summary).pocketText(PType.labelSmall).fontWeight(questions.isEmpty ? .medium : .semibold).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    PocketGlyph(icon: "ExpandMore", size: 16).foregroundStyle(PColor.faint)
                }.padding(.leading, 14).padding(.trailing, 12).padding(.vertical, 6).frame(minHeight: 48)
                    .pocketGlass(in: Capsule(), interactive: true)
                    .overlay(Capsule().strokeBorder(questions.isEmpty ? .clear : PColor.warning.opacity(0.8), lineWidth: 1.5).allowsHitTesting(false))
            }.buttonStyle(PocketRowButtonStyle()).padding(.horizontal, 16).padding(.bottom, 6).accessibilityIdentifier("assistant-attention")
                .pocketSheet(isPresented: $opened, fraction: 0.5) {
                    NavigationStack { AssistantPage {
                        ForEach(questions, id: \.["id"]) { AssistantQuestionView(operation: $0) }
                        ForEach(running, id: \.["id"]) { task in
                            NavigationLink { AssistantTaskView(taskID: task["id"].string) } label: { PRow(title: task["prompt"].string, subtitle: statusLabel(task["status"].string), icon: "ChatBubbleOutline") }.pocketMorphSource("Task:" + task["id"].string)
                        }
                    }.pocketNavigation(title: "待办与进展", subtitle: summary) }
                }
        }
    }
}
