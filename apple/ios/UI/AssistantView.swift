import SwiftUI
import PocketCore
import QuickLook

struct AssistantView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var overview = false
    @State private var follow = true
    @State private var references = false
    @StateObject private var attachments = AssistantAttachmentDraft()
    @State private var projectID = ""
    @State private var arrivalStarted = Date()
    @State private var now = Date()
    @State private var settledMark = PColor.faint
    private var presence: AssistantPresencePresentation {
        AssistantPresencePresentation.read(model.assistant, online: model.online,
            connecting: model.connectingSince.map { now.timeIntervalSince($0) < 8 } ?? false,
            elapsed: now.timeIntervalSince(arrivalStarted), reading: model.assistantLoading, readFailed: model.lastAssistantFailure != nil)
    }
    private var motion = PocketMotionPolicy()
    private var noteQuery: Range<String.Index>? { AssistantPresentation.noteQuery(model.assistantDraft) }
    /// Offered only once the reply is finished, and only into an empty composer: a tap fills it for editing, it never sends by itself.
    private var replySuggestions: [String] {
        guard model.assistant.streamOperation == nil, !model.assistant.running, model.online,
              model.assistantDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let rows = AssistantTimeline.rows(model.assistant)
        guard let last = rows.last(where: { $0.kind == .message && $0.message?.role == "Assistant" }), let message = last.message else { return [] }
        return ReplySuggestions.of(message.text)
    }
    init() {}
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if model.computer == nil { PocketEmpty(icon: "desktopcomputer", title: "让助理接过一件事", detail: "先在设置中连接电脑，助理就能在那里继续工作。") }
                    else if AssistantTimeline.rows(model.assistant).isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            AssistantPocketAvatar(size: 52, lively: model.assistant.ready)
                            Text("\(greeting)，想推进哪件事？").pocketText(PType.headline).accessibilityAddTraits(.isHeader)
                            Text("直接说就行：交办一件事、定个提醒，或者让我记住点什么。做的过程和需要你决定的事，我会带回这里。").pocketText(PType.body).foregroundStyle(PColor.muted)
                            AssistantStarterLayout {
                                ForEach(["提醒我明天上午", "看看我的项目进展", "每天早上给我一份简报", "帮我记住："], id: \.self) { prompt in
                                    Button { model.updateAssistantDraft(prompt) } label: {
                                        Text(prompt).pocketText(PType.labelSmall).padding(.horizontal, 14).padding(.vertical, 8)
                                            .background(PColor.surface, in: Capsule()).overlay { Capsule().strokeBorder(PColor.line, lineWidth: 1) }
                                            .frame(minHeight: 48)
                                    }.buttonStyle(PocketRowButtonStyle())
                                }
                            }.accessibilityIdentifier("assistant-starters")
                            NavigationLink { AssistantSettingsView() } label: {
                                Text("设置会话资料目录").pocketText(PType.labelSmall).foregroundStyle(PColor.muted).frame(minHeight: 48)
                            }.accessibilityIdentifier("assistant-initial-folder")
                        }.padding(.top, 28).padding(.bottom, 12).accessibilityIdentifier("assistant-greeting")
                    }
                    if !model.assistant.nextBefore.isNull { Button("更早的消息") { model.run("assistant-history") { try await model.loadAssistant(older: true) } }.buttonStyle(PocketButtonStyle()) }
                    let rows = AssistantTimeline.rows(model.assistant)
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        AssistantTimelineItemView(row: row, showAuthor: index == 0 || rows[index - 1].message?.role != row.message?.role)
                    }
                    ForEach(model.outbox.filter { $0.scope == model.assistantScope && $0.method == "assistant/send" && ![.cancelled, .accepted].contains($0.state) }) { entry in
                        VStack(alignment: .trailing, spacing: 4) {
                            ReferenceMessage(text: entry.draft).padding(.horizontal, 14).padding(.vertical, 10)
                                .background(PColor.fillStrong, in: RoundedRectangle(cornerRadius: PRadii.card))
                            HStack {
                                Text(entry.state == .waiting ? "电脑回来后会自动送出" : entry.state == .rejected ? "这条消息未被接收" : "正在确认发送结果").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                                Spacer()
                                if entry.state == .waiting { Button("撤回") { model.run { try await model.store?.cancelWaiting(entry.id); try await model.refreshOutbox(); model.updateAssistantDraft(entry.draft) } }.pocketText(PType.bodySmall) }
                                if entry.state == .rejected { Button("编辑后发送") { model.updateAssistantDraft(entry.draft) }.pocketText(PType.bodySmall) }
                            }
                        }.frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 36)
                    }
                    if let failure = model.assistant.failure { AssistantReadingCard { VStack(alignment: .leading, spacing: 12) { Text(failure); Button("完成后重新准备") { model.run("prepare") { _ = try await model.assistantAction("assistant/prepare") } }.buttonStyle(PocketButtonStyle()) }.padding() } }
                    if model.assistant.running && model.assistant.streamText.isEmpty && model.assistant.activity.isEmpty {
                        HStack(spacing: 8) {
                            AssistantPocketAvatar(size: 24, lively: true)
                            AssistantTypingDots()
                        }.accessibilityIdentifier("assistant-typing").accessibilityLabel("助理正在处理")
                    }
                    Color.clear.frame(height: 1).id("assistant-bottom").onAppear { follow = true }.onDisappear { follow = false }
                }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10).frame(maxWidth: 760).frame(maxWidth: .infinity)
            }.background(PColor.background)
                .onChange(of: model.assistant.messages.count) { _, _ in if follow { proxy.scrollTo("assistant-bottom", anchor: .bottom) } }
                .onChange(of: model.assistant.streamText) { _, _ in if follow { proxy.scrollTo("assistant-bottom", anchor: .bottom) } }
        }.safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 6) {
                AssistantAttachmentStrip(draft: attachments)
                if let project = model.assistantWorkspaces.first(where: { $0.id == projectID }) {
                    Button { projectID = "" } label: { PocketLabel(project.title, icon: "Folder").pocketText(PType.labelSmall).padding(.horizontal, 10).padding(.vertical, 6).background(PColor.fillStrong, in: Capsule()).frame(minHeight: 48) }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if let query = noteQuery {
                    NoteSuggestions(query: String(model.assistantDraft[query].dropFirst())) { note in model.updateAssistantDraft(String(model.assistantDraft[..<query.lowerBound]) + note.marker + " ") }
                        .accessibilityIdentifier("assistant-note-strip")
                }
                let suggestions = replySuggestions
                if !suggestions.isEmpty {
                    AssistantReplySuggestions(suggestions: suggestions) { text in model.updateAssistantDraft(text) }
                }
                VStack(spacing: 0) {
                if let note = presence.note {
                    Text(note).pocketText(PType.caption).foregroundStyle(PColor.muted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 18).padding(.trailing, 6).padding(.top, 10)
                }
                HStack(alignment: .bottom, spacing: 0) {
                    AssistantDockIconControl(icon: "Add", label: references ? "收起项目与附件" : "选择项目或添加附件", expanded: references) { references.toggle() }
                        .accessibilityIdentifier("assistant-tools")
                    ReferenceEditor(text: Binding(get: { model.assistantDraft }, set: model.updateAssistantDraft), placeholder: "交办新目标，或继续聊", minHeight: 48,
                        maxHeight: 136, contentInsets: UIEdgeInsets(top: 11, left: 4, bottom: 11, right: 4), accessibilityID: "assistant-composer")
                        if model.assistant.running { AssistantDockIconControl(icon: "StopCircle", label: "停止助理") { model.run("stop-assistant") { try await model.stopAssistant() } }.disabled(!model.online || model.busy.contains("stop-assistant")) }
                        AssistantSendControl { model.run("assistant-send") { try await model.sendAssistant(workspace: model.assistantWorkspaces.first { $0.id == projectID }, attachments: attachments.items) } }
                            .disabled(!model.canSendAssistant || (model.assistantDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.items.isEmpty) || model.busy.contains("assistant-send"))
                }.padding(4)
                }.pocketGlass(in: RoundedRectangle(cornerRadius: PRadii.panel), dense: true)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("assistant-composer-glass")
                AssistantModelDock()
            }.padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8).background(PColor.background)
        }.safeAreaInset(edge: .top, spacing: 0) { AssistantAttentionBar() }.pocketHeader(horizontal: 16, top: 8, bottom: 6) {
            Button { overview = true } label: {
                HStack(spacing: 8) {
                    AssistantPocketAvatar(size: 30, lively: model.assistant.ready || model.assistant.running)
                        .overlay(alignment: .bottomTrailing) {
                            Circle().fill(presence.mood == .arriving && presence.line == nil ? settledMark : presence.mark).frame(width: 7, height: 7)
                                .padding(2).background(PColor.background, in: Circle()).offset(x: 2, y: 2)
                        }
                    Text("口袋助理").pocketText(PType.titleLarge).lineLimit(1)
                    if let line = presence.line { Text(line).pocketText(PType.labelSmall).foregroundStyle(PColor.muted).lineLimit(1) }
                    Spacer(minLength: 0)
                    PocketGlyph(icon: "ExpandMore", size: 14).foregroundStyle(PColor.faint)
                }.padding(.leading, 9).padding(.trailing, 14).frame(minHeight: 48).pocketGlass(in: Capsule(), interactive: true)
            }.buttonStyle(PocketRowButtonStyle()).accessibilityIdentifier("assistant-title-menu")
        } trailing: {
            PocketIconButton(icon: "plus", label: "新对话") { model.run("assistant-switch") { try await model.newAssistantConversation() } }
                .disabled(!model.online || !model.assistant.known).accessibilityIdentifier("assistant-new-conversation")
        }
            .pocketSheet(isPresented: $overview, fraction: 0.86) { NavigationStack { AssistantOverviewView() } }
            .pocketSheet(isPresented: $references, fraction: 0.62) { NavigationStack { AssistantToolsSheet(attachments: attachments, project: $projectID) } }
            .task(id: model.assistantScope) {
                do { try await attachments.load(model.assistantScope, model: model); projectID = try await model.store?.get(String.self, bucket: "assistantProject", key: model.assistantScope) ?? "" }
                catch { model.storageError = PocketModel.friendly(error) }
            }
            .onChange(of: projectID) { _, value in let scope = model.assistantScope; model.run { try await model.store?.put(value, bucket: "assistantProject", key: scope) } }
            .onChange(of: model.outbox.map { "\($0.id):\($0.state)" }) { _, _ in model.run { try await attachments.load(model.assistantScope, model: model) } }
            .task(id: "\(model.computer?.id ?? ""):\(model.online):\(model.tab)") {
                guard model.tab == 2 else { return }
                #if DEBUG
                model.installAssistantControlsFixtureIfRequested()
                #endif
                arrivalStarted = Date()
                if model.online { model.arriveAtAssistant() }
                while !Task.isCancelled {
                    now = Date()
                    if presence.mood != .arriving || presence.line != nil { settledMark = presence.mark }
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
            .onChange(of: model.assistant.needsAutomaticPreparation) { _, needed in
                if needed, model.tab == 2 { model.arriveAtAssistant() }
            }
            .onChange(of: model.assistant.ready) { _, ready in if !ready { arrivalStarted = Date() } }
    }
    private var greeting: String { AssistantPresentation.greeting(hour: Calendar.current.component(.hour, from: Date())) }
}

struct AssistantReplyAuthor: View {
    var streaming = false
    var body: some View {
        HStack(spacing: 6) {
            AssistantPocketAvatar(size: 20)
            Text(streaming ? "助理 · 正在回复" : "助理").pocketText(PType.labelSmall).foregroundStyle(PColor.muted)
        }
    }
}

private struct AssistantPocketAvatar: View {
    let size: CGFloat
    var lively = false
    var body: some View {
        AssistantFace(lively: lively, size: size * 0.8, tint: PColor.positive)
            .frame(width: size, height: size).background(PColor.fillStrong, in: RoundedRectangle(cornerRadius: size * 0.3))
    }
}

struct AssistantReplySurface: View {
    let text: String
    var body: some View {
        CodeCommentPlainText(text: ReplySuggestions.strip(text)) { MarkdownView(text: $0) }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(PColor.surface, in: RoundedRectangle(cornerRadius: PRadii.card))
            .overlay(RoundedRectangle(cornerRadius: PRadii.card).strokeBorder(PColor.line, lineWidth: 1).allowsHitTesting(false))
            .padding(.trailing, 36)
    }
}

/// The assistant's suggested next messages, as chips above the composer.
private struct AssistantReplySuggestions: View {
    let suggestions: [String]
    let pick: (String) -> Void
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(suggestions.enumerated()), id: \.offset) { index, text in
                    Button { pick(text) } label: {
                        Text(text).pocketText(PType.labelSmall).foregroundStyle(PColor.ink).lineLimit(1)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(PColor.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(PColor.line, lineWidth: 1))
                            .frame(minHeight: 44)
                    }.buttonStyle(PocketRowButtonStyle()).accessibilityIdentifier("assistant-reply-suggestion:\(index)")
                }
            }.padding(.horizontal, 12).padding(.vertical, 2)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("assistant-reply-suggestions")
    }
}

private struct AssistantTypingDots: View {
    private var motion = PocketMotionPolicy()
    @State private var started = Date()
    init() {}
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !motion.allowed)) { timeline in
            HStack(spacing: 4.8) {
                ForEach(0..<3) { index in
                    let phase = motion.allowed ? AssistantDotPhase.value(elapsed: timeline.date.timeIntervalSince(started), index: index) : 0
                    Circle().fill(PColor.muted).frame(width: 6, height: 6)
                        .offset(y: -phase * 4.2).scaleEffect(1 + phase * 0.18)
                        .opacity(motion.allowed ? 0.35 + phase * 0.65 : 0.55)
                }
            }.padding(.horizontal, 14).padding(.vertical, 11).background(PColor.fillStrong, in: RoundedRectangle(cornerRadius: 20))
        }
    }
}

/// PProgress.kt PDots keyframes: 0/280/620/1100ms, staggered 140ms,
/// FastOutSlowIn (cubic 0.4,0,0.2,1). Time is local to the visible bubble.
enum AssistantDotPhase {
    static func value(elapsed: Double, index: Int) -> Double {
        let time = elapsed - Double(index) * 0.14
        guard time > 0 else { return 0 }
        let t = time.truncatingRemainder(dividingBy: 1.1)
        if t < 0.28 { return ease(t / 0.28) }
        if t < 0.62 { return 1 - ease((t - 0.28) / 0.34) }
        return 0
    }
    private static func ease(_ x: Double) -> Double {
        var low = 0.0, high = 1.0
        for _ in 0..<18 {
            let t = (low + high) / 2, one = 1 - t
            let value = 3 * one * one * t * 0.4 + 3 * one * t * t * 0.2 + t * t * t
            if value < x { low = t } else { high = t }
        }
        let t = (low + high) / 2
        return 3 * (1 - t) * t * t + t * t * t
    }
}

struct AssistantQuestionView: View {
    @EnvironmentObject private var model: PocketModel
    let operation: JSON
    @State private var answer = ""
    private var details: JSON? { try? JSON(text: operation["question"]["text"].string) }
    var body: some View {
        AssistantReadingCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(operation["question"]["kind"].string == "Approval" ? "需要你的审批" : "需要你的回答")
                    .pocketText(PType.labelSmall).foregroundStyle(PColor.warning).padding(.horizontal, 10).padding(.vertical, 4)
                    .background(PColor.warningSoft, in: Capsule())
                if operation["question"]["kind"].string == "Approval" {
                    if let details, !details.object.isEmpty {
                        if let command = details["command"].optionalString {
                            Text(command).font(PFont.mono).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10).padding(.vertical, 8).background(PColor.fill, in: RoundedRectangle(cornerRadius: PRadii.chip))
                        }
                        if let reason = details["reason"].optionalString { Text(reason).pocketText(PType.body) }
                        if let cwd = details["cwd"].optionalString { Text("工作目录 · " + cwd).pocketText(PType.bodySmall).foregroundStyle(PColor.muted) }
                        if !details["permissions"].isNull { Text(operation["question"]["text"].string).pocketText(PType.bodySmall).textSelection(.enabled) }
                    } else { MarkdownView(text: operation["question"]["text"].string) }
                    HStack(spacing: 8) {
                        Button { respond(["Approval": ["approved": true]]) } label: { Text("同意这次").frame(maxWidth: .infinity) }.buttonStyle(PocketButtonStyle(primary: true))
                        Button { respond(["Approval": ["approved": false]]) } label: { Text("拒绝").frame(maxWidth: .infinity) }.buttonStyle(PocketButtonStyle())
                    }
                } else if operation["question"]["kind"].string == "Input" {
                    MarkdownView(text: operation["question"]["text"].string)
                    TextField("你的回答", text: $answer, axis: .vertical).pocketTextField()
                    Button("回答") { respond(["Answer": .string(answer)]) }.buttonStyle(PocketButtonStyle(primary: true)).disabled(answer.isEmpty)
                } else { Text("请在电脑上处理这项请求。").foregroundStyle(PColor.muted) }
            }.padding(16).disabled(!model.online || model.busy.contains("asst-question:" + operation["id"].string))
        }
    }
    private func respond(_ response: JSON) { model.run("asst-question:" + operation["id"].string) { try await model.respondAssistant(operation, response: response) } }
}

struct AssistantOverviewView: View {
    @EnvironmentObject private var model: PocketModel
    private var dismiss = PocketDismiss()
    private var running: Int { model.assistant.raw["tasks"].array.filter { ["running", "queued"].contains($0["status"].string) }.count }
    private var next: JSON? { model.assistant.raw["schedules"].array.filter { !$0["paused"].bool && $0["next_ms"].int > 0 }.min { $0["next_ms"].int < $1["next_ms"].int } }
    init() {}
    var body: some View {
        ScrollView {
            VStack(spacing: 2) {
                if !model.assistant.questions.isEmpty {
                    NavigationLink { AssistantPage { ForEach(model.assistant.questions, id: \.["id"]) { AssistantQuestionView(operation: $0) } }.pocketNavigation(title: "等你确认") } label: {
                        PRow(title: "\(model.assistant.questions.count) 项等你确认", subtitle: model.assistant.questions.first?["question"]["text"].optionalString, icon: "NotificationsNone", chevron: false)
                    }.background(PColor.accentSoft, in: RoundedRectangle(cornerRadius: PRadii.control)).accessibilityIdentifier("assistant-overview:Attention")
                }
                NavigationLink { AssistantSchedulesView() } label: { PRow(title: "计划与提醒", subtitle: next.map { "下次 " + assistantScheduleDate($0["next_ms"], zone: $0["spec"]["zone"]["name"].string) + " · " + $0["spec"]["prompt"].string } ?? "告诉助理“每天早上…”或“明天提醒我…”就能建一个", icon: "AssistantSchedule", chevron: false) }.pocketMorphSource("Plans", radius: 16).accessibilityIdentifier("assistant-schedules")
                NavigationLink { AssistantTasksView() } label: { PRow(title: "工作对话", subtitle: running > 0 ? "\(running) 项进行中" : nil, icon: "AssistantTasks", chevron: false) }.pocketMorphSource("Tasks", radius: 16).accessibilityIdentifier("assistant-menu:Tasks")
                NavigationLink { AssistantArtifactsView() } label: { PRow(title: "文件", subtitle: model.assistant.raw["artifacts"].array.isEmpty ? nil : "\(model.assistant.raw["artifacts"].array.count) 份", icon: "archivebox", chevron: false) }.pocketMorphSource("Artifacts", radius: 16).accessibilityIdentifier("assistant-menu:Artifacts")
                NavigationLink { AssistantMemoryView() } label: { PRow(title: "记忆", subtitle: model.assistant.raw["memories"].array.isEmpty ? nil : "记住了 \(model.assistant.raw["memories"].array.count) 条", icon: "AssistantMemory", chevron: false) }.pocketMorphSource("Memory", radius: 16).accessibilityIdentifier("assistant-menu:Memory")
                NavigationLink { AssistantHistoryView() } label: { PRow(title: "历史对话", icon: "bubble.left", chevron: false) }.pocketMorphSource("History", radius: 16).accessibilityIdentifier("assistant-menu:History")
                NavigationLink { AssistantSettingsView() } label: { PRow(title: "助理设置", subtitle: "称呼、语气、模型与权限", icon: "AssistantSettings", chevron: false) }.pocketMorphSource("Settings", radius: 16).accessibilityIdentifier("assistant-menu:Settings")
                Rectangle().fill(PColor.line).frame(height: 1).padding(.horizontal, 10).padding(.vertical, 4)
                Button { model.run("assistant-refresh") { try await model.loadAssistant(); dismiss() } } label: { PRow(title: "刷新", icon: "Refresh", chevron: false) }
                    .disabled(!model.online || model.busy.contains("assistant-refresh")).accessibilityIdentifier("assistant-menu:Refresh")
            }.padding(.horizontal, 10).padding(.bottom, 20).pocketSheetContent()
        }.pocketScreen().pocketNavigation(title: "口袋助理", subtitle: model.assistant.mood)
    }
}

struct AssistantTasksView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var onlyPending = false
    @State private var query = ""
    var tasks: [JSON] { model.assistant.raw["tasks"].array.filter { (query.isEmpty || $0["prompt"].string.localizedCaseInsensitiveContains(query)) && (!onlyPending || $0["status"].string == "waiting_user" || $0["reconciliation_required"].bool) } }
    var body: some View {
        AssistantPage {
            AssistantSearchField(text: $query)
            Button { onlyPending.toggle() } label: {
                Text("待处理").pocketText(PType.labelSmall).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(onlyPending ? PColor.accentSoft : PColor.fill, in: Capsule())
                    .foregroundStyle(onlyPending ? PColor.onAccentSoft : PColor.ink).frame(minHeight: 48)
            }.buttonStyle(PocketRowButtonStyle()).accessibilityAddTraits(onlyPending ? [.isSelected] : []).accessibilityIdentifier("assistant-tasks-pending")
            if tasks.isEmpty { AssistantPageNote(text: onlyPending ? "没有待处理工作" : "交办的工作会保留在这里。") }
            ForEach(tasks, id: \.["id"]) { task in AssistantWorkReference(task: task, nested: true) }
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
            Text(task["prompt"].string).pocketText(PType.titleLarge); Text(statusLabel(task["status"].string)).foregroundStyle(PColor.muted)
            if !task["detail"].string.isEmpty { MarkdownView(text: task["detail"].string) }
            HStack {
                if task["status"].string == "paused" { taskButton("继续", "assistant/task/resume") }
                else if ["running", "queued", "waiting_user"].contains(task["status"].string) { taskButton("暂停", "assistant/task/pause") }
                if task["status"].string == "failed", model.supports("assistant/v2/task/retry") { taskButton("重试", "assistant/v2/task/retry") }
            }
            if model.supports("assistant/v2/task/merge") { Button("合并到项目") { merge = true }.buttonStyle(PocketButtonStyle()) }
            if model.supports("assistant/v2/task/discard_worktree") { Button("丢弃任务工作区", role: .destructive) { discard = true } }
            PSection("过程") {
                ForEach(model.assistant.raw["events"].array.filter { $0["task_id"].string == taskID }, id: \.["id"]) { event in Text(event["detail"].string).pocketText(PType.bodySmall).padding() }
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
            .pocketDialog("将这项工作的改动合并到项目？", isPresented: $merge, confirm: "合并", onConfirm: { act("assistant/v2/task/merge") })
            .pocketDialog("丢弃此任务的独立工作区？", isPresented: $discard, confirm: "丢弃", destructive: true, onConfirm: { act("assistant/v2/task/discard_worktree") })
    }
    private func taskButton(_ title: String, _ method: String) -> some View { Button(title) { act(method) }.buttonStyle(PocketButtonStyle()).disabled(!current || !model.online) }
    private func act(_ method: String) { guard let context else { return }; model.run(method + taskID) { _ = try await model.assistantAction(method, fields: ["taskId": .string(taskID)], context: context) } }
}
