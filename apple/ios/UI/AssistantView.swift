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
                        VStack(alignment: .leading, spacing: 10) {
                            AssistantFace(lively: model.assistant.ready).scaleEffect(52.0 / 48.0).frame(width: 52, height: 52)
                            Text("\(greeting)，想推进哪件事？").font(PFont.headline).accessibilityAddTraits(.isHeader)
                            Text("直接说就行：交办一件事、定个提醒，或者让我记住点什么。做的过程和需要你决定的事，我会带回这里。").font(PFont.body).foregroundStyle(PColor.muted)
                            AssistantStarterLayout {
                                ForEach(["提醒我明天上午", "看看我的项目进展", "每天早上给我一份简报", "帮我记住："], id: \.self) { prompt in
                                    Button { model.updateAssistantDraft(prompt) } label: {
                                        Text(prompt).font(PFont.labelSmall).padding(.horizontal, 14).padding(.vertical, 8)
                                            .background(PColor.surface, in: Capsule()).overlay { Capsule().strokeBorder(PColor.line, lineWidth: 1) }
                                            .frame(minHeight: 48)
                                    }.buttonStyle(.plain)
                                }
                            }.accessibilityIdentifier("assistant-starters")
                            NavigationLink { AssistantSettingsView() } label: {
                                Text("设置会话资料目录").font(PFont.labelSmall).foregroundStyle(PColor.muted).frame(minHeight: 48)
                            }.accessibilityIdentifier("assistant-initial-folder")
                        }.padding(.top, 28).padding(.bottom, 12).accessibilityIdentifier("assistant-greeting")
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
                                Text(entry.state == .waiting ? "电脑回来后会自动送出" : entry.state == .rejected ? "这条消息未被接收" : "正在确认发送结果").font(PFont.bodySmall).foregroundStyle(PColor.muted)
                                Spacer()
                                if entry.state == .waiting { Button("撤回") { model.run { try await model.store?.cancelWaiting(entry.id); try await model.refreshOutbox(); model.updateAssistantDraft(entry.draft) } }.font(PFont.bodySmall) }
                                if entry.state == .rejected { Button("编辑后发送") { model.updateAssistantDraft(entry.draft) }.font(PFont.bodySmall) }
                            }
                        }.padding(15).background(PColor.sunken, in: RoundedRectangle(cornerRadius: 20))
                    }
                    if !model.assistant.streamText.isEmpty { MarkdownView(text: model.assistant.streamText) }
                    ForEach(Array(model.assistant.activity.enumerated()), id: \.offset) { _, activity in
                        HStack(spacing: 8) { if activity["status"].string == "running" { QuietWorking() }; Text(activity["title"].optionalString ?? activity["text"].optionalString ?? activity["label"].string).font(PFont.bodySmall).foregroundStyle(PColor.muted) }
                    }
                    ForEach(model.assistant.questions, id: \.["id"]) { AssistantQuestionView(operation: $0) }
                    ForEach(model.assistant.operations.filter { $0["handoffRecovery"]["action"].string == "resume_original_handoff" }, id: \.["id"]) { operation in
                        PSection { VStack(alignment: .leading, spacing: 10) { Text("这条消息尚未开始").font(PFont.titleSmall); Button("接着处理") { model.run("handoff:" + operation["id"].string) { _ = try await model.assistantAction("assistant/resume", fields: ["operationId": operation["id"]]) } }.buttonStyle(PocketButtonStyle()) }.padding() }
                    }
                    if let failure = model.assistant.failure { PSection { VStack(alignment: .leading, spacing: 12) { Text(failure); Button("完成后重新准备") { model.run("prepare") { _ = try await model.assistantAction("assistant/prepare") } }.buttonStyle(PocketButtonStyle()) }.padding() } }
                    if model.computer != nil, !model.assistant.ready, model.assistant.failure == nil, model.assistant.raw["paused"] != true {
                        TimelineView(.periodic(from: arrivalStarted, by: 1)) { clock in
                            if let line = model.assistant.arrivalLine(elapsed: clock.date.timeIntervalSince(arrivalStarted)) {
                                HStack { QuietWorking(); Text(line).font(PFont.bodySmall).foregroundStyle(PColor.muted) }
                            }
                        }
                    }
                    if model.assistant.running && model.assistant.streamText.isEmpty { HStack { QuietWorking(); Text("正在想办法").font(PFont.bodySmall).foregroundStyle(PColor.muted) } }
                    Color.clear.frame(height: 1).id("assistant-bottom").onAppear { follow = true }.onDisappear { follow = false }
                }.padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: 760).frame(maxWidth: .infinity)
            }.background(PColor.background)
                .onChange(of: model.assistant.messages.count) { _, _ in if follow { proxy.scrollTo("assistant-bottom", anchor: .bottom) } }
                .onChange(of: model.assistant.streamText) { _, _ in if follow { proxy.scrollTo("assistant-bottom", anchor: .bottom) } }
        }.safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 4) {
                if model.assistantDraft.hasSuffix("#") { NoteSuggestions { note in model.updateAssistantDraft(String(model.assistantDraft.dropLast()) + note.marker) } }
                HStack(alignment: .bottom, spacing: 4) {
                    PocketIconButton(icon: "plus", label: "引用灵感") { references = true }
                    ReferenceEditor(text: Binding(get: { model.assistantDraft }, set: model.updateAssistantDraft), placeholder: "交办新目标，或继续聊")
                        .accessibilityIdentifier("assistant-composer")
                    VStack(spacing: 0) {
                        if model.assistant.running { PocketIconButton(icon: "stop.circle", label: "停止助理") { model.run("stop-assistant") { try await model.stopAssistant() } } }
                        PocketIconButton(icon: "arrow.up", label: "发送给助理", solid: true) { model.run("assistant-send") { try await model.sendAssistant() } }
                            .disabled(!model.canSendAssistant || model.assistantDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy.contains("assistant-send"))
                    }
                }.padding(4).pocketGlass(in: RoundedRectangle(cornerRadius: PRadii.panel))
            }.padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8).background(PColor.background)
        }.pocketHeader {
            Button { overview = true } label: {
                HStack(spacing: 8) {
                    AssistantFace(lively: model.assistant.ready || model.assistant.running).scaleEffect(30.0 / 48.0).frame(width: 30, height: 30)
                        .overlay(alignment: .bottomTrailing) {
                            Circle().fill(model.assistant.ready ? PColor.positive : PColor.muted).frame(width: 7, height: 7)
                                .padding(2).background(PColor.background, in: Circle()).offset(x: 2, y: 2)
                        }
                    Text("口袋助理").font(PFont.titleSmall).lineLimit(1)
                    if !model.assistant.mood.isEmpty { Text(model.assistant.mood).font(PFont.labelSmall).foregroundStyle(PColor.muted).lineLimit(1) }
                    Spacer(minLength: 0)
                    Image(pocket: "chevron.down").resizable().scaledToFit().frame(width: 14, height: 14).foregroundStyle(PColor.muted)
                }.padding(.leading, 9).padding(.trailing, 14).frame(minHeight: 48).pocketGlass(in: Capsule(), interactive: true)
            }.buttonStyle(.plain).accessibilityIdentifier("assistant-title-menu")
        } trailing: {
            PocketIconButton(icon: "plus", label: "新对话") { model.run("assistant-switch") { try await model.newAssistantConversation() } }
                .disabled(!model.online || !model.assistant.known).accessibilityIdentifier("assistant-new-conversation")
        }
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
                Text(operation["question"]["text"].string).font(PFont.title)
                if operation["question"]["kind"].string == "Approval" {
                    HStack { Button("允许") { respond(["Approval": ["approved": true]]) }.buttonStyle(PocketButtonStyle(primary: true)); Button("拒绝") { respond(["Approval": ["approved": false]]) }.buttonStyle(PocketButtonStyle()) }
                } else if operation["question"]["kind"].string == "Input" {
                    TextField("你的回答", text: $answer, axis: .vertical).textFieldStyle(PocketTextFieldStyle())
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
        ScrollView {
            VStack(spacing: 2) {
                NavigationLink { AssistantSchedulesView() } label: { PRow(title: "计划与提醒", subtitle: "告诉助理“每天早上…”或“明天提醒我…”就能建一个", icon: "PendingActions", chevron: false) }.accessibilityIdentifier("assistant-schedules")
                NavigationLink { AssistantTasksView() } label: { PRow(title: "工作对话", subtitle: "\(model.assistant.raw["tasks"].array.count) 项", icon: "checklist", chevron: false) }.accessibilityIdentifier("assistant-menu:Tasks")
                NavigationLink { AssistantArtifactsView() } label: { PRow(title: "文件", subtitle: model.assistant.raw["artifacts"].array.isEmpty ? nil : "\(model.assistant.raw["artifacts"].array.count) 份", icon: "archivebox", chevron: false) }.accessibilityIdentifier("assistant-menu:Artifacts")
                NavigationLink { AssistantMemoryView() } label: { PRow(title: "记忆", icon: "book", chevron: false) }.accessibilityIdentifier("assistant-menu:Memory")
                NavigationLink { AssistantHistoryView() } label: { PRow(title: "历史对话", icon: "bubble.left", chevron: false) }.accessibilityIdentifier("assistant-menu:History")
                NavigationLink { AssistantSettingsView() } label: { PRow(title: "助理设置", subtitle: "称呼、语气、模型与权限", icon: "slider.horizontal.3", chevron: false) }.accessibilityIdentifier("assistant-menu:Settings")
            }.padding(.horizontal, 10).padding(.bottom, 20)
        }.pocketScreen().pocketNavigation(title: "口袋助理", subtitle: model.assistant.mood)
    }
}

struct AssistantTasksView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var filter = "all"
    @State private var query = ""
    var tasks: [JSON] { model.assistant.raw["tasks"].array.filter { (query.isEmpty || $0["prompt"].string.localizedCaseInsensitiveContains(query)) && (filter == "all" || $0["status"].string == filter) } }
    var body: some View {
        AssistantPage {
            AssistantSearchField(text: $query)
            HStack(spacing: 8) {
                ForEach([("all", "全部"), ("waiting_user", "待处理"), ("done", "已完成")], id: \.0) { value, title in
                    Button { filter = value } label: {
                        Text(title).font(PFont.labelSmall).padding(.horizontal, 14).padding(.vertical, 8)
                            .background(filter == value ? PColor.accentSoft : PColor.fill, in: Capsule())
                            .foregroundStyle(filter == value ? PColor.onAccentSoft : PColor.ink)
                            .frame(minHeight: 48)
                    }.buttonStyle(.plain).accessibilityAddTraits(filter == value ? [.isSelected] : [])
                }
            }
            if tasks.isEmpty { PocketEmpty(icon: "checklist", title: "事情都在这里", detail: "交给助理的目标、当前进展和成果会按任务保存。") }
            ForEach(tasks, id: \.["id"]) { task in NavigationLink { AssistantTaskView(taskID: task["id"].string) } label: { PSection { PRow(title: task["prompt"].string, subtitle: statusLabel(task["status"].string), icon: "circle.dashed") } } }
        }.pocketNavigation(title: "工作对话")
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
        AssistantPage {
            Text(task["prompt"].string).font(PFont.titleLarge); Text(statusLabel(task["status"].string)).foregroundStyle(PColor.muted)
            if !task["detail"].string.isEmpty { MarkdownView(text: task["detail"].string) }
            HStack {
                if task["status"].string == "paused" { taskButton("继续", "assistant/task/resume") }
                else if ["running", "queued", "waiting_user"].contains(task["status"].string) { taskButton("暂停", "assistant/task/pause") }
                if task["status"].string == "failed", model.supports("assistant/v2/task/retry") { taskButton("重试", "assistant/v2/task/retry") }
            }
            if model.supports("assistant/v2/task/merge") { Button("合并到项目") { merge = true }.buttonStyle(PocketButtonStyle()) }
            if model.supports("assistant/v2/task/discard_worktree") { Button("丢弃任务工作区", role: .destructive) { discard = true } }
            PSection("过程") {
                ForEach(model.assistant.raw["events"].array.filter { $0["task_id"].string == taskID }, id: \.["id"]) { event in Text(event["detail"].string).font(PFont.bodySmall).padding() }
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
        }.pocketNavigation(title: "任务")
            .task { context = try? model.assistantContext() }
            .confirmationDialog("将这项工作的改动合并到项目？", isPresented: $merge) { Button("合并") { act("assistant/v2/task/merge") } }
            .confirmationDialog("丢弃此任务的独立工作区？", isPresented: $discard) { Button("丢弃", role: .destructive) { act("assistant/v2/task/discard_worktree") } }
    }
    private func taskButton(_ title: String, _ method: String) -> some View { Button(title) { act(method) }.buttonStyle(PocketButtonStyle()).disabled(!current || !model.online) }
    private func act(_ method: String) { guard let context else { return }; model.run(method + taskID) { _ = try await model.assistantAction(method, fields: ["taskId": .string(taskID)], context: context) } }
}
