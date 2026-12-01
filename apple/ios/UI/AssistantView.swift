import SwiftUI
import PocketCore
import QuickLook

struct AssistantView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var overview = false
    @State private var follow = true
    @State private var references = false
    @State private var arrivalStarted = Date()
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if model.computer == nil { PocketEmpty(icon: "desktopcomputer", title: "让助理接过一件事", detail: "先在设置中连接电脑，助理就能在那里继续工作。") }
                    else if model.assistant.messages.isEmpty {
                        AssistantFace(lively: model.assistant.ready).padding(.top, 28)
                        Text(greeting).font(.largeTitle.weight(.semibold))
                        Text("有什么想做的，交给我吧。").font(.title3).foregroundStyle(PColor.muted)
                        ForEach(["帮我理清今天要做的事", "接着推进项目，做完后告诉我", "把这个想法整理成计划"], id: \.self) { prompt in Button { model.updateAssistantDraft(prompt) } label: { PSection { PRow(title: prompt, icon: "arrow.up.left", chevron: false) } } }
                    }
                    if !model.assistant.nextBefore.isNull { Button("更早的消息") { model.run("assistant-history") { try await model.loadAssistant(older: true) } }.buttonStyle(PocketButtonStyle()) }
                    ForEach(model.assistant.messages) { message in
                        if message.role == "User" { HStack { Spacer(minLength: 25); ReferenceMessage(text: StashText.displayed(message.text)).padding(15).background(PColor.fill, in: RoundedRectangle(cornerRadius: 20)) } }
                        else { MarkdownView(text: message.text) }
                    }
                    ForEach(model.outbox.filter { $0.scope == model.assistantScope && $0.method == "assistant/send" && ![.cancelled, .accepted].contains($0.state) }) { entry in
                        VStack(alignment: .leading, spacing: 8) {
                            ReferenceMessage(text: entry.draft)
                            HStack {
                                Text(entry.state == .waiting ? "电脑回来后会自动送出" : entry.state == .rejected ? "这条消息未被接收" : "正在确认发送结果").font(.footnote).foregroundStyle(PColor.muted)
                                Spacer()
                                if entry.state == .waiting { Button("撤回") { model.run { try await model.store?.cancelWaiting(entry.id); try await model.refreshOutbox(); model.updateAssistantDraft(entry.draft) } }.font(.footnote) }
                                if entry.state == .rejected { Button("编辑后发送") { model.updateAssistantDraft(entry.draft) }.font(.footnote) }
                            }
                        }.padding(15).background(PColor.sunken, in: RoundedRectangle(cornerRadius: 20))
                    }
                    if !model.assistant.streamText.isEmpty { MarkdownView(text: model.assistant.streamText) }
                    ForEach(Array(model.assistant.activity.enumerated()), id: \.offset) { _, activity in
                        HStack(spacing: 8) { if activity["status"].string == "running" { QuietWorking() }; Text(activity["title"].optionalString ?? activity["text"].optionalString ?? activity["label"].string).font(.subheadline).foregroundStyle(PColor.muted) }
                    }
                    ForEach(model.assistant.questions, id: \.["id"]) { AssistantQuestionView(operation: $0) }
                    ForEach(model.assistant.operations.filter { $0["handoffRecovery"]["action"].string == "resume_original_handoff" }, id: \.["id"]) { operation in
                        PSection { VStack(alignment: .leading, spacing: 10) { Text("这条消息尚未开始").font(.headline); Button("接着处理") { model.run("handoff:" + operation["id"].string) { _ = try await model.assistantAction("assistant/resume", fields: ["operationId": operation["id"]]) } }.buttonStyle(PocketButtonStyle()) }.padding() }
                    }
                    if let failure = model.assistant.failure { PSection { VStack(alignment: .leading, spacing: 12) { Text(failure); Button("完成后重新准备") { model.run("prepare") { _ = try await model.assistantAction("assistant/prepare") } }.buttonStyle(PocketButtonStyle()) }.padding() } }
                    if model.computer != nil, !model.assistant.ready, model.assistant.failure == nil, model.assistant.raw["paused"] != true {
                        TimelineView(.periodic(from: arrivalStarted, by: 1)) { clock in
                            if let line = model.assistant.arrivalLine(elapsed: clock.date.timeIntervalSince(arrivalStarted)) {
                                HStack { QuietWorking(); Text(line).font(.footnote).foregroundStyle(PColor.muted) }
                            }
                        }
                    }
                    if model.assistant.running && model.assistant.streamText.isEmpty { HStack { QuietWorking(); Text("正在想办法").font(.footnote).foregroundStyle(PColor.muted) } }
                    Color.clear.frame(height: 1).id("assistant-bottom").onAppear { follow = true }.onDisappear { follow = false }
                }.padding(20).frame(maxWidth: 760)
            }.background(PColor.background)
                .onChange(of: model.assistant.messages.count) { _, _ in if follow { proxy.scrollTo("assistant-bottom", anchor: .bottom) } }
                .onChange(of: model.assistant.streamText) { _, _ in if follow { proxy.scrollTo("assistant-bottom", anchor: .bottom) } }
        }.safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 4) {
                if model.assistantDraft.hasSuffix("#") { NoteSuggestions { note in model.updateAssistantDraft(String(model.assistantDraft.dropLast()) + note.marker) } }
                HStack(alignment: .bottom, spacing: 6) {
                    Button { references = true } label: { Image(systemName: "lightbulb").frame(width: 44, height: 44) }.accessibilityLabel("引用灵感")
                    ReferenceEditor(text: Binding(get: { model.assistantDraft }, set: model.updateAssistantDraft), placeholder: "交给助理的事")
                        .background(PColor.sunken, in: RoundedRectangle(cornerRadius: 18)).accessibilityIdentifier("assistant-composer")
                    VStack(spacing: 0) {
                        if model.assistant.running { Button { model.run("stop-assistant") { try await model.stopAssistant() } } label: { Image(systemName: "stop.fill").frame(width: 44, height: 36) }.accessibilityLabel("停止助理") }
                        Button { model.run("assistant-send") { try await model.sendAssistant() } } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 32)).frame(width: 44, height: 44) }.disabled(!model.canSendAssistant || model.assistantDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy.contains("assistant-send")).accessibilityLabel("发送给助理")
                    }
                }.padding(.horizontal, 10)
            }.padding(.vertical, 8).pocketFloatingBar()
        }.toolbar {
            ToolbarItem(placement: .principal) { Button { overview = true } label: { HStack(spacing: 8) { AssistantFace(lively: model.assistant.running).scaleEffect(0.55).frame(width: 28, height: 28); VStack(alignment: .leading, spacing: 1) { Text("助理").font(.headline); if !model.assistant.mood.isEmpty { Text(model.assistant.mood).font(.caption2).foregroundStyle(PColor.muted) } }; Image(systemName: "chevron.down").font(.caption2) } }.accessibilityIdentifier("assistant-title-menu") }
            ToolbarItem(placement: .topBarTrailing) { Button("新对话") { model.run("assistant-switch") { try await model.newAssistantConversation() } }.font(.subheadline).disabled(!model.online || !model.assistant.known) }
        }.navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $overview) { NavigationStack { AssistantOverviewView() } }
            .sheet(isPresented: $references) { NavigationStack { NoteReferencePicker { note in model.updateAssistantDraft(model.assistantDraft + " " + note.marker); references = false } } }
            .task(id: "\(model.computer?.id ?? ""):\(model.online):\(model.tab)") {
                guard model.tab == 2 else { return }
                #if DEBUG
                model.installAssistantControlsFixtureIfRequested()
                #endif
                arrivalStarted = Date()
                if model.online { model.arriveAtAssistant() }
            }
            .onChange(of: model.assistant.needsAutomaticPreparation) { _, needed in
                if needed, model.tab == 2 { model.arriveAtAssistant() }
            }
            .onChange(of: model.assistant.ready) { _, ready in if !ready { arrivalStarted = Date() } }
    }
    private var greeting: String { let hour = Calendar.current.component(.hour, from: Date()); return hour < 11 ? "早上好" : hour < 17 ? "下午好" : "晚上好" }
}

struct AssistantQuestionView: View {
    @EnvironmentObject private var model: PocketModel
    let operation: JSON
    @State private var answer = ""
    var body: some View {
        PSection {
            VStack(alignment: .leading, spacing: 12) {
                Text(operation["question"]["text"].string).font(.body.weight(.medium))
                if operation["question"]["kind"].string == "Approval" {
                    HStack { Button("允许") { respond(["Approval": ["approved": true]]) }.buttonStyle(PocketButtonStyle(primary: true)); Button("拒绝") { respond(["Approval": ["approved": false]]) }.buttonStyle(PocketButtonStyle()) }
                } else if operation["question"]["kind"].string == "Input" {
                    TextField("你的回答", text: $answer, axis: .vertical).textFieldStyle(.roundedBorder)
                    Button("回答") { respond(["Answer": .string(answer)]) }.buttonStyle(PocketButtonStyle(primary: true)).disabled(answer.isEmpty)
                } else { Text("请在电脑上处理这项请求。").foregroundStyle(PColor.muted) }
            }.padding(16).disabled(!model.online || model.busy.contains("asst-question:" + operation["id"].string))
        }
    }
    private func respond(_ response: JSON) { model.run("asst-question:" + operation["id"].string) { try await model.respondAssistant(operation, response: response) } }
}

struct AssistantOverviewView: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        PocketForm {
            HStack(spacing: 18) { AssistantFace(lively: model.assistant.ready); VStack(alignment: .leading) { Text("你的助理").font(.title2.weight(.semibold)); Text(model.assistant.mood).foregroundStyle(PColor.muted) } }.padding(.vertical, 16)
            PSection {
                NavigationLink { AssistantTasksView() } label: { PRow(title: "工作与计划", subtitle: "\(model.assistant.raw["tasks"].array.count) 项", icon: "checklist", chevron: false) }
                NavigationLink { AssistantSchedulesView() } label: { PRow(title: "定时事项", icon: "calendar.badge.clock", chevron: false) }
                NavigationLink { AssistantArtifactsView() } label: { PRow(title: "文件与成果", icon: "doc.on.doc", chevron: false) }
                NavigationLink { AssistantMemoryView() } label: { PRow(title: "记忆", icon: "sparkles", chevron: false) }
                NavigationLink { AssistantHistoryView() } label: { PRow(title: "对话历史", icon: "clock", chevron: false) }
                NavigationLink { AssistantSettingsView() } label: { PRow(title: "助理设置", icon: "slider.horizontal.3", chevron: false) }
            }
        }.navigationTitle("助理").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
}

struct AssistantTasksView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var filter = "all"
    @State private var query = ""
    var tasks: [JSON] { model.assistant.raw["tasks"].array.filter { (query.isEmpty || $0["prompt"].string.localizedCaseInsensitiveContains(query)) && (filter == "all" || $0["status"].string == filter) } }
    var body: some View {
        PocketPage {
            Picker("工作", selection: $filter) { Text("全部").tag("all"); Text("待你处理").tag("waiting_user"); Text("已完成").tag("done") }.pickerStyle(.segmented)
            if tasks.isEmpty { PocketEmpty(icon: "checklist", title: "事情都在这里", detail: "交给助理的目标、当前进展和成果会按任务保存。") }
            ForEach(tasks, id: \.["id"]) { task in NavigationLink { AssistantTaskView(taskID: task["id"].string) } label: { PSection { PRow(title: task["prompt"].string, subtitle: statusLabel(task["status"].string), icon: "circle.dashed") } } }
        }.navigationTitle("工作与计划").searchable(text: $query, prompt: "搜索任务")
    }
}
func statusLabel(_ status: String) -> String {
    ["queued": "已排队", "running": "正在处理", "waiting_user": "待你处理", "done": "已完成", "failed": "没能完成", "paused": "已暂停", "completed": "已完成", "unknown": "结果尚未确定"][status] ?? status
}
struct AssistantTaskView: View {
    @EnvironmentObject private var model: PocketModel
    let taskID: String
    @State private var discard = false
    @State private var merge = false
    @State private var context: AssistantContext?
    private var current: Bool { context?.matches(computer: model.computer?.id, state: model.assistant, generation: model.generation) == true }
    var task: JSON { model.assistant.raw["tasks"].array.first { $0["id"].string == taskID } ?? [:] }
    var body: some View {
        PocketPage {
            Text(task["prompt"].string).font(.title2.weight(.semibold)); Text(statusLabel(task["status"].string)).foregroundStyle(PColor.muted)
            if !task["detail"].string.isEmpty { MarkdownView(text: task["detail"].string) }
            HStack {
                if task["status"].string == "paused" { taskButton("继续", "assistant/task/resume") }
                else if ["running", "queued", "waiting_user"].contains(task["status"].string) { taskButton("暂停", "assistant/task/pause") }
                if task["status"].string == "failed", model.supports("assistant/v2/task/retry") { taskButton("重试", "assistant/v2/task/retry") }
            }
            if model.supports("assistant/v2/task/merge") { Button("合并到项目") { merge = true }.buttonStyle(PocketButtonStyle()) }
            if model.supports("assistant/v2/task/discard_worktree") { Button("丢弃任务工作区", role: .destructive) { discard = true } }
            PSection("过程") {
                ForEach(model.assistant.raw["events"].array.filter { $0["task_id"].string == taskID }, id: \.["id"]) { event in Text(event["detail"].string).font(.subheadline).padding() }
            }
            ForEach(model.assistant.raw["operations"].array.filter { $0["task_id"].string == taskID }, id: \.["id"]) { operation in
                if !operation["result"].string.isEmpty { MarkdownView(text: operation["result"].string) }
                if !operation["question"].isNull && operation["phase"].string == "Waiting" { AssistantQuestionView(operation: operation) }
            }
            if !task["id"].string.isEmpty, let context {
                TaskMemoryControls(taskID: taskID, context: context)
                TaskFollowupComposer(task: task, context: context)
                    .id(AssistantTaskActions.scope(task: task, context: context, fallbackConversation: model.assistant.conversation))
            }
        }.navigationTitle("任务").navigationBarTitleDisplayMode(.inline)
            .task { context = try? model.assistantContext() }
            .confirmationDialog("将这项工作的改动合并到项目？", isPresented: $merge) { Button("合并") { act("assistant/v2/task/merge") } }
            .confirmationDialog("丢弃此任务的独立工作区？", isPresented: $discard) { Button("丢弃", role: .destructive) { act("assistant/v2/task/discard_worktree") } }
    }
    private func taskButton(_ title: String, _ method: String) -> some View { Button(title) { act(method) }.buttonStyle(PocketButtonStyle()).disabled(!current || !model.online) }
    private func act(_ method: String) { guard let context else { return }; model.run(method + taskID) { _ = try await model.assistantAction(method, fields: ["taskId": .string(taskID)], context: context) } }
}
