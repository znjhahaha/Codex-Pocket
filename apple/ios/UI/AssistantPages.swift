import SwiftUI
import PocketCore
import QuickLook

struct AssistantSchedulesView: View {
    @EnvironmentObject private var model: PocketModel
    private struct Editor: Identifiable {
        let id = UUID()
        let schedule: JSON?
        let context: AssistantContext
    }
    @State private var editor: Editor?
    @State private var deleting: JSON?
    @State private var deleteContext: AssistantContext?
    @State private var expandedHistory: String?
    private var motion = PocketMotionPolicy()
    init() {}
    var body: some View {
        AssistantPage {
            VStack(alignment: .leading, spacing: 4) {
                Text("把事项放在合适的时间").pocketText(PType.title)
                Text("按所选时区执行；默认跳过错过的时间，可在每项中设置补执行。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
            }.padding(.horizontal, 4)
            Button { if let context = try? model.assistantContext() { openEditor(nil, context: context) } } label: {
                PocketLabel("创建定时事项", icon: "plus").frame(maxWidth: .infinity)
            }.buttonStyle(PocketButtonStyle(primary: true)).disabled(!model.online || !model.supports("assistant/schedule/create")).accessibilityIdentifier("assistant-schedule-add")
            if model.assistant.raw["schedules"].array.isEmpty { AssistantPageNote(text: "暂无定时事项") }
            ForEach(model.assistant.raw["schedules"].array, id: \.["id"]) { schedule in
                AssistantReadingCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(schedule["spec"]["prompt"].string).pocketText(PType.titleSmall)
                        Text(AssistantScheduleFields.label(schedule)).pocketText(PType.body)
                        Text(schedule["next_ms"].int > 0 ? "下次 · " + assistantScheduleDate(schedule["next_ms"], zone: schedule["spec"]["zone"]["name"].string) : "暂无下次执行时间").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                        Text("创建时区 · " + (schedule["spec"]["zone"]["name"].optionalString ?? "未提供")).pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                        if schedule["paused"].bool { Text("已暂停").pocketText(PType.labelSmall).padding(.horizontal, 8).padding(.vertical, 3).background(PColor.fill, in: Capsule()) }
                        Text(schedule["missed_policy"].string == "run_once" ? "错过后补执行一次" : "错过后跳过并记录").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                        if let error = schedule["error"].optionalString { Text(error).pocketText(PType.bodySmall).foregroundStyle(PColor.danger) }
                        let history = model.assistant.raw["scheduleRuns"].array.filter { $0["schedule_id"] == schedule["id"] }
                        AssistantStarterLayout(spacing: 4) {
                            if model.supports("assistant/schedule/update") { Button("编辑") { if let context = try? model.assistantContext() { openEditor(schedule, context: context) } }.frame(minHeight: 48) }
                            Button(schedule["paused"].bool ? "恢复" : "暂停") { control(schedule, action: schedule["paused"].bool ? "resume" : "pause") }.frame(minHeight: 48)
                            Button("运行一次") { control(schedule, action: "run") }.disabled(model.assistant.raw["paused"] == true).frame(minHeight: 48)
                            Button("执行历史 · \(history.count)") { withAnimation(motion.animation(PocketMotion.unfold)) { expandedHistory = expandedHistory == schedule["id"].string ? nil : schedule["id"].string } }.frame(minHeight: 48)
                        }.font(PFont.labelSmall).disabled(!model.online || model.busy.contains("schedule:" + schedule["id"].string))
                        if expandedHistory == schedule["id"].string {
                            if history.isEmpty { AssistantPageNote(text: "尚无执行记录") }
                            ForEach(history, id: \.["id"]) { run in
                                Text(assistantScheduleDate(run["due_ms"], zone: schedule["spec"]["zone"]["name"].string) + " · " + statusLabel(run["status"].string)).pocketText(PType.bodySmall)
                                if let id = run["task_id"].optionalString { NavigationLink("查看本次任务与成果") { AssistantTaskView(taskID: id) }.pocketMorphSource("Task:" + id) }
                            }
                        }
                        Button { deleteContext = try? model.assistantContext(); deleting = schedule } label: { Text("删除事项").frame(maxWidth: .infinity) }
                            .buttonStyle(PocketButtonStyle()).disabled(!model.online || model.busy.contains("schedule:" + schedule["id"].string))
                    }.padding(16).font(PFont.body)
                }
            }
        }.pocketNavigation(title: "计划与提醒")
            .fullScreenCover(item: $editor) { selection in ScheduleEditor(existing: selection.schedule, context: selection.context).presentationBackground(.clear).environmentObject(model) }
            .pocketDialog("删除这项定时安排？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), confirm: "删除", destructive: true, onConfirm: { if let schedule = deleting, let context = deleteContext { control(schedule, action: "delete", context: context) }; deleting = nil })
    }
    private func openEditor(_ schedule: JSON?, context: AssistantContext) {
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { editor = Editor(schedule: schedule, context: context) }
    }
    private func control(_ schedule: JSON, action: String, context captured: AssistantContext? = nil) {
        guard let context = captured ?? (try? model.assistantContext()) else { return }
        model.run("schedule:" + schedule["id"].string) { _ = try await model.assistantAction("assistant/schedule/\(action)", fields: ["scheduleId": schedule["id"]], context: context) }
    }
}

struct ScheduleEditor: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    let existing: JSON?
    let context: AssistantContext?
    let initialDraft: AssistantScheduleDraft
    @State private var draft: AssistantScheduleDraft
    @State private var projectID = ""
    @State private var proof: AssistantProjectProof?
    @State private var checking = false
    @State private var projectError: String?
    @State private var proofRequest = UUID()
    @State private var dateText: String
    @State private var timeText: String
    @State private var intervalText: String
    @State private var failure: String?
    @State private var shown = false
    @State private var closing = false
    private var motion = PocketMotionPolicy()
    init(existing: JSON? = nil, context: AssistantContext?) {
        self.existing = existing; self.context = context
        var value = AssistantScheduleDraft(existing: existing)
        if existing == nil {
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: value.zone) ?? .current
            value.date = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: calendar.date(byAdding: .day, value: 1, to: Date())!)!
        }
        initialDraft = value; _draft = State(initialValue: value)
        _dateText = State(initialValue: AssistantScheduleFields.date(value)); _timeText = State(initialValue: AssistantScheduleFields.time(value))
        _intervalText = State(initialValue: String(value.interval))
    }
    private var project: Chat? { model.assistantWorkspaces.first { $0.id == projectID } }
    private var current: Bool { context?.matches(computer: model.computer?.id, state: model.assistant, generation: model.generation) == true }
    private var enabled: Bool { current && model.online && !draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.busy.contains("schedule-save") && (projectID.isEmpty || project != nil) }
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(shown ? 0.18 : 0).ignoresSafeArea().contentShape(Rectangle()).onTapGesture { finish() }
                VStack(alignment: .leading, spacing: 14) {
                    Text(existing == nil ? "创建定时事项" : "编辑定时事项").pocketText(PType.titleLarge).accessibilityAddTraits(.isHeader)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) { fields }
                    }.scrollDismissesKeyboard(.interactively).accessibilityIdentifier("assistant-schedule-fields")
                    HStack(spacing: 12) {
                        Spacer(minLength: 0)
                        Button("取消") { finish() }.buttonStyle(PocketButtonStyle()).accessibilityIdentifier("assistant-schedule-cancel")
                        Button(existing == nil ? "创建" : "保存") { save() }.buttonStyle(PocketButtonStyle(primary: true)).disabled(!enabled).accessibilityIdentifier("assistant-schedule-save")
                    }
                }.padding(20).frame(maxWidth: 360, maxHeight: max(0, geometry.size.height - 24) * 0.86)
                    .pocketGlass(in: RoundedRectangle(cornerRadius: 24), dense: true)
                    .scaleEffect(shown || !motion.allowed ? 1 : 0.92).opacity(shown || !motion.allowed ? 1 : 0).offset(y: shown || !motion.allowed ? 0 : 10)
                    .padding(12).accessibilityAddTraits(.isModal)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .onAppear { withAnimation(motion.animation(PocketMotion.morph)) { shown = true } }
        }.presentationBackground(.clear).interactiveDismissDisabled()
            .onChange(of: projectID) { _, _ in draft.writes = false; verifyProject() }
    }
    @ViewBuilder private var fields: some View {
        AssistantLabeledField(title: "事项") {
            TextField("事项", text: $draft.prompt, axis: .vertical).lineLimit(2...5).pocketTextField().accessibilityIdentifier("assistant-schedule-prompt")
        }
        if existing == nil {
            AssistantChoice(title: "执行范围", selection: $projectID, options: [("", "通用事项 · 助理工作区")] + model.assistantWorkspaces.map { ($0.id, $0.title) }, icon: "Folder").accessibilityIdentifier("assistant-schedule-workspace")
        } else { Text("保留原事项的执行范围与授权。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted).padding(.horizontal, 4) }
        if project != nil {
            VStack(alignment: .leading, spacing: 0) {
                Text(projectError ?? (checking ? "正在读取项目权限" : proof?.writable == true ? "项目已有写入权限" : "按只读范围处理")).pocketText(PType.bodySmall).foregroundStyle(PColor.muted).padding(.horizontal, 4)
                Button("重新核验项目权限") { verifyProject() }.pocketText(PType.labelSmall).frame(minHeight: 48).disabled(checking || !current || !model.online)
            }
        }
        Text("通用事项在助理工作区执行；关联项目需使用电脑核验的权限。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted).padding(.horizontal, 4)
        AssistantChoice(title: "重复方式", selection: $draft.kind, options: [("Once", "一次"), ("Daily", "每天"), ("Weekly", "每周"), ("Interval", "间隔")])
        if draft.kind == "Once" {
            AssistantLabeledField(title: "日期 · YYYY-MM-DD") { TextField("YYYY-MM-DD", text: $dateText).pocketTextField().accessibilityIdentifier("assistant-schedule-date") }
        }
        if ["Once", "Daily", "Weekly"].contains(draft.kind) {
            AssistantLabeledField(title: "时间 · HH:mm") { TextField("HH:mm", text: $timeText).pocketTextField().accessibilityIdentifier("assistant-schedule-time") }
        }
        if draft.kind == "Weekly" { AssistantChoice(title: "星期", selection: $draft.weekday, options: Array(["周一", "周二", "周三", "周四", "周五", "周六", "周日"].enumerated()).map { ($0.offset, $0.element) }) }
        if draft.kind == "Interval" {
            AssistantLabeledField(title: "每隔多少分钟") { TextField("60", text: $intervalText).keyboardType(.numberPad).pocketTextField().accessibilityIdentifier("assistant-schedule-interval") }
        }
        AssistantLabeledField(title: "创建时区") { TextField("Asia/Shanghai", text: $draft.zone).textInputAutocapitalization(.never).autocorrectionDisabled().pocketTextField().accessibilityIdentifier("assistant-schedule-timezone") }
        if existing == nil {
            Toggle("允许使用已有写入授权", isOn: Binding(get: { draft.writes && proof?.writable == true }, set: { draft.writes = $0 && proof?.writable == true }))
                .disabled(!current || !model.online || proof?.writable != true).accessibilityIdentifier("assistant-schedule-writes")
            if project != nil && proof?.writable != true { Text("所选项目将以只读方式处理。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted).padding(.horizontal, 4) }
        } else { Text(existing?["spec"]["writes"].bool == true ? "保留原有写入授权；新增权限仍需审批。" : "保留原有只读范围。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted).padding(.horizontal, 4) }
        if existing != nil { AssistantChoice(title: "错过执行时", selection: $draft.missedPolicy, options: [("skip", "跳过并记录"), ("run_once", "补执行一次")]).accessibilityIdentifier("assistant-schedule-missed") }
        if let failure { Text(failure).pocketText(PType.bodySmall).foregroundStyle(PColor.danger).padding(.horizontal, 4).accessibilityIdentifier("assistant-schedule-error") }
    }
    private func save() {
        guard let context else { return }
        let submitted: AssistantScheduleDraft
        do { submitted = try AssistantScheduleFields.applying(to: draft, original: initialDraft, date: dateText, time: timeText, interval: intervalText) }
        catch { failure = PocketModel.friendly(error); return }
        let selected = project
        model.run("schedule-save") {
            do { try await model.saveAssistantSchedule(submitted, existing: existing, project: selected, context: context); finish() }
            catch { failure = PocketModel.friendly(error) }
        }
    }
    private func finish() {
        guard !closing else { return }; closing = true
        withAnimation(motion.animation(PocketMotion.exit)) { shown = false }
        Task {
            if motion.allowed { try? await Task.sleep(for: .milliseconds(140)) }
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { dismiss() }
        }
    }
    private func verifyProject() {
        proof = nil; projectError = nil; proofRequest = UUID()
        guard let project, let context else { checking = false; return }
        checking = true; let selectedID = project.id, request = proofRequest
        Task { @MainActor in
            do { let result = try await model.readAssistantProject(project, context: context); if proofRequest == request, projectID == selectedID, current { proof = result; checking = false } }
            catch { if proofRequest == request, projectID == selectedID { projectError = PocketModel.friendly(error); checking = false; draft.writes = false } }
        }
    }
}

func assistantScheduleDate(_ value: JSON, zone: String) -> String {
    let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "MM-dd HH:mm"; formatter.timeZone = TimeZone(identifier: zone) ?? .current
    return formatter.string(from: Date(timeIntervalSince1970: Double(value.int) / 1000))
}
struct ScheduleHistoryView: View {
    @EnvironmentObject private var model: PocketModel
    let schedule: JSON
    private var runs: [JSON] { model.assistant.raw["scheduleRuns"].array.filter { $0["schedule_id"] == schedule["id"] }.sorted { $0["created_at_ms"].int > $1["created_at_ms"].int } }
    var body: some View {
        AssistantPage {
            Text(schedule["spec"]["prompt"].string).pocketText(PType.titleSmall)
            if runs.isEmpty { PocketEmpty(icon: "clock", title: "还没有执行记录", detail: "每次执行与错过的时间都会保留在这里。") }
            ForEach(runs, id: \.["id"]) { run in
                AssistantReadingCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(assistantScheduleDate(run["due_ms"], zone: schedule["spec"]["zone"]["name"].string))
                        Text((run["status"].string == "skipped" ? "已跳过" : statusLabel(run["status"].string)) + (run["manual"].bool ? " · 手动执行" : "")).pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                        if let id = run["task_id"].optionalString { NavigationLink("查看本次任务与成果") { AssistantTaskView(taskID: id) } }
                    }.padding(16)
                }
            }
        }.pocketNavigation(title: "执行历史")
    }
}

struct AssistantMemoryView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var editing: String?
    @State private var text = ""
    @State private var editor = false
    var body: some View {
        AssistantPage {
            if model.assistant.raw["memories"].array.isEmpty { PocketEmpty(icon: "sparkles", title: "让助理记得你的习惯", detail: "偏好、项目约定和想长期保留的事，都可以放在这里。") }
            ForEach(model.assistant.raw["memories"].array, id: \.["id"]) { memory in
                AssistantReadingCard { VStack(alignment: .leading, spacing: 12) {
                    MarkdownView(text: memory["text"].string)
                    HStack { Button("编辑") { editing = memory["id"].string; text = memory["text"].string; editor = true }; Spacer()
                        PocketActionMenu(title: "记忆选项", identifier: "assistant-memory-menu:" + memory["id"].string, actions: memoryActions(memory)).frame(width: 48, height: 48)
                    }.pocketText(PType.bodySmall)
                }.padding(16) }
            }
        }.pocketNavigation(title: "记忆") { PocketIconButton(icon: "plus", label: "新增记忆") { editing = nil; text = ""; editor = true } }
            .pocketSheet(isPresented: $editor, fraction: 0.86) {
                NavigationStack { AssistantPage { PSection { TextEditor(text: $text).pocketText(PType.body).scrollContentBackground(.hidden).frame(minHeight: 220).padding(10) }; Button("保存") { model.run("memory-save") {
                    var fields: [String: JSON] = ["text": .string(text)]; if let editing { fields["memoryId"] = .string(editing) }
                    _ = try await model.assistantAction(editing == nil ? "assistant/memory/add" : "assistant/memory/update", fields: fields); editor = false
                } }.buttonStyle(PocketButtonStyle(primary: true)).disabled(text.isEmpty) }.pocketNavigation(title: editing == nil ? "新增记忆" : "编辑记忆") }
            }
    }
    private func memoryActions(_ memory: JSON) -> [PocketMenuAction] {
        var actions: [PocketMenuAction] = []
        if model.supports("assistant/memory/undo") { actions.append(PocketMenuAction("撤销上次修改", icon: "Refresh") { model.run { _ = try await model.assistantAction("assistant/memory/undo", fields: ["memoryId": memory["id"]]) } }) }
        actions.append(PocketMenuAction("删除", icon: "DeleteOutline") { model.run { _ = try await model.assistantAction("assistant/memory/delete", fields: ["memoryId": memory["id"]]) } })
        return actions
    }
}

struct AssistantArtifactsView: View {
    @EnvironmentObject private var model: PocketModel
    var taskID: String? = nil
    @State private var preview: URL?
    private var artifacts: [JSON] { model.assistant.raw["artifacts"].array.filter { artifact in
        (taskID == nil || artifact["taskId"].string == taskID || artifact["task_id"].string == taskID) && !(artifact["kind"].string == "text" && artifact["id"].string == "result:" + artifact["operationId"].string)
    } }
    var body: some View {
        AssistantPage {
            if artifacts.isEmpty { PocketEmpty(icon: "doc.on.doc", title: "做好的东西，收在这里", detail: "助理交付的文档、图片和代码会跟随任务保留。") }
            ForEach(artifacts, id: \.["id"]) { artifact in
                AssistantReadingCard {
                    VStack(alignment: .leading, spacing: 12) {
                        PocketLabel(artifact["name"].optionalString ?? "成果", icon: "doc.text").pocketText(PType.titleSmall)
                        if artifact["kind"].string == "text" { MarkdownView(text: artifact["content"].string); ShareLink(item: artifact["content"].string) { PocketLabel("分享", icon: "square.and.arrow.up") } }
                        else if artifact["kind"].string == "link", let url = URL(string: artifact["uri"].string), ["http", "https"].contains(url.scheme ?? "") { Link("打开链接", destination: url) }
                        else if artifact["availability"].string == "available" { Button("打开文件") { model.run("artifact:" + artifact["id"].string) { preview = try await model.downloadArtifact(artifact) } }.buttonStyle(PocketButtonStyle()) }
                        else { Text("文件暂不可读取").pocketText(PType.bodySmall).foregroundStyle(PColor.muted) }
                    }.padding(16)
                }
            }
        }.pocketNavigation(title: "文件").quickLookPreview($preview)
    }
}

struct AssistantHistoryView: View {
    @EnvironmentObject private var model: PocketModel
    private var dismiss = PocketDismiss()
    @State private var history: [JSON] = []
    @State private var choosingFolder = false
    init() {}
    var body: some View {
        AssistantPage {
            VStack(spacing: 0) {
                Button { model.run("assistant-switch") { try await model.newAssistantConversation(); dismiss() } } label: { PRow(title: "新对话", icon: "Add", chevron: false) }
                Button { choosingFolder = true } label: { PRow(title: "在指定目录开始", icon: "Folder", chevron: false) }.accessibilityIdentifier("assistant-history-new-folder")
            }
            ForEach(history, id: \.["id"]) { conversation in Button { model.run("assistant-switch") { try await model.chooseAssistantConversation(conversation["id"].string); dismiss() } } label: {
                PRow(title: conversation["title"].optionalString ?? "新对话", icon: "ChatBubbleOutline", chevron: false)
            } }
        }.pocketNavigation(title: "历史对话")
            .task { model.run("assistant-history-list") { history = try await model.read("assistant/v2/conversation/list")["data"].array } }
            .pocketSheet(isPresented: $choosingFolder, fraction: 0.82) {
                NavigationStack { AssistantConversationFolderEditor(folders: Array(Set(history.compactMap { $0["folder"].optionalString })).sorted()) { folder in
                    model.run("assistant-switch") { try await model.newAssistantConversation(folder: folder); choosingFolder = false; dismiss() }
                } }
            }
    }
}

struct AssistantSettingsView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var personality = ""
    @State private var tone = ""
    @State private var catchphrase = ""
    @State private var zone = TimeZone.current.identifier
    @State private var permissions = "ask"
    @State private var completed = true
    @State private var failed = true
    @State private var waiting = true
    @State private var fullAccessConfirmation = false
    @State private var choosingDefaultFolder = false
    @State private var context: AssistantContext?
    private var current: Bool { context?.matches(computer: model.computer?.id, state: model.assistant, generation: model.generation) == true }
    var body: some View {
        AssistantPage {
            PSection("新对话的资料") {
                Button { choosingDefaultFolder = true } label: {
                    PRow(title: "默认资料目录", subtitle: model.assistant.raw["defaultFolder"].optionalString ?? "由电脑设置", icon: "folder")
                }.disabled(!current || !model.online || !model.supports("assistant/prepare")).accessibilityIdentifier("assistant-default-folder")
            }
            PSection("执行权限") {
                VStack(alignment: .leading, spacing: 12) {
                    PocketSegments(labels: ["按需确认", "完全访问"], selection: Binding(get: { permissions == "full_access" ? 1 : 0 }, set: { if $0 == 1 { fullAccessConfirmation = true } else { permissions = "ask" } }))
                        .accessibilityIdentifier("assistant-permission-mode")
                    Text(permissions == "full_access" ? "允许助理执行命令、读写文件和访问网络，不再逐次请求 Codex 执行确认。" : "由 Codex 在需要时请求执行确认。").pocketText(PType.bodySmall)
                    Text("保存后用于后续回复和任务。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                    Text("应用访问授权会在手机上询问，不必回电脑。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                }.padding(6)
            }
            Text("角色与说话方式").pocketText(PType.labelSmall).foregroundStyle(PColor.muted).padding(.leading, 4).padding(.top, 6)
            AssistantStarterLayout {
                Button("自然助理") { personality = "先理解我的需求，阅读并审阅成果，再给我结论和建议。"; tone = "自然口语、清楚直接。" }.frame(minHeight: 48)
                Button("简洁汇报") { personality = "帮我抓住重点，审阅成果后先讲结论和影响，再给必要的依据与建议。"; tone = "简洁直接，重点清楚。" }.frame(minHeight: 48)
                Button("轻松亲切") { personality = "像身边的助理一样帮我整理和推进事情，看过成果后用易懂的话解释。"; tone = "亲切自然、轻松好懂。" }.frame(minHeight: 48)
            }
            AssistantLabeledField(title: "角色定位") { TextField("希望助理如何协助你", text: $personality, axis: .vertical).lineLimit(3...8).pocketTextField() }
            AssistantLabeledField(title: "说话风格") { TextField("例如：自然口语、简洁直接", text: $tone, axis: .vertical).lineLimit(2...5).pocketTextField() }
            AssistantLabeledField(title: "口癖（可选）") { TextField("例如：好嘞，我来看看。留空不使用", text: $catchphrase, axis: .vertical).lineLimit(1...3).pocketTextField() }
            AssistantLabeledField(title: "时区") { TextField("Asia/Shanghai", text: $zone).textInputAutocapitalization(.never).autocorrectionDisabled().pocketTextField() }
            Button("使用手机时区 · \(TimeZone.current.identifier)") { zone = TimeZone.current.identifier }.pocketText(PType.label).foregroundStyle(PColor.muted).frame(minHeight: 48)
            Text("通知意向").pocketText(PType.labelSmall).foregroundStyle(PColor.muted).padding(.leading, 4).padding(.top, 6)
            AssistantReadingCard { VStack(spacing: 0) { Toggle("任务完成", isOn: $completed); Toggle("执行失败", isOn: $failed); Toggle("需要你确认", isOn: $waiting) }.padding(16) }
            if !model.assistant.raw["models"].array.isEmpty {
                if let context { AssistantModelSettings(context: context) }
            }
            Button("保存设置") { model.run("assistant-settings") {
                guard let context else { return }
                let patch: JSON = ["personality": .string(personality), "tone": .string(tone), "catchphrase": .string(catchphrase), "timezone": .string(zone), "permission_mode": .string(permissions), "notifications": ["completed": .bool(completed), "failed": .bool(failed), "waiting_user": .bool(waiting)]]
                _ = try await model.assistantAction("assistant/settings/update", fields: ["patch": patch], context: context)
            } }.buttonStyle(PocketButtonStyle(primary: true)).disabled(!current || !model.online || personality.isEmpty || tone.isEmpty)
            Button(model.assistant.raw["paused"].bool ? "恢复助理" : "暂停助理") { guard let context else { return }; model.run("assistant-pause") { _ = try await model.assistantAction(model.assistant.raw["paused"].bool ? "assistant/resume" : "assistant/pause", context: context) } }.buttonStyle(PocketButtonStyle()).disabled(!current || !model.online)
        }.pocketNavigation(title: "助理设置")
            .task { context = try? model.assistantContext(); let s = model.assistant.raw["settings"]; personality = s["personality"].string; tone = s["tone"].string; catchphrase = s["catchphrase"].string; zone = s["timezone"].optionalString ?? zone; permissions = s["permission_mode"].optionalString ?? "ask"; completed = s["notifications"]["completed"] != false; failed = s["notifications"]["failed"] != false; waiting = s["notifications"]["waiting_user"] != false }
            .pocketDialog("允许助理在电脑上完全访问文件并执行操作？", isPresented: $fullAccessConfirmation, confirm: "允许完全访问", onConfirm: { permissions = "full_access" })
            .pocketSheet(isPresented: $choosingDefaultFolder, fraction: 0.82, onDismiss: {
                if let captured = context, (try? model.checkAssistantFolderScope(captured)) != nil { context = try? model.assistantContext() }
            }) {
                if let context { NavigationStack { AssistantFolderEditor(initialFolder: model.assistant.raw["defaultFolder"].string, context: context) } }
            }
    }
}

struct AssistantModelSettings: View {
    @EnvironmentObject private var model: PocketModel
    let context: AssistantContext
    private var catalog: [JSON] { AssistantModels.catalog(model.assistant.raw["models"]) }
    private var settings: JSON { model.assistant.raw["settings"] }
    var body: some View {
        PSection("模型与思考") {
            ForEach([false, true], id: \.self) { coordinator in
                let chosen = AssistantModels.effective(settings: settings, models: catalog, coordinator: coordinator)
                let modelKey = coordinator ? "coordinator_model" : "model"
                let effortKey = coordinator ? "coordinator_effort" : "effort"
                AssistantChoice(title: coordinator ? "助理模型" : "任务模型", selection: Binding(
                    get: { settings[modelKey].string },
                    set: { select(coordinator: coordinator, model: $0.isEmpty ? nil : $0, selectingEffort: false) }),
                    options: [("", coordinator ? "跟随任务模型" : "跟随运行入口默认")] + catalog.map { (AssistantModels.name($0), $0["displayName"].optionalString ?? AssistantModels.name($0)) })
                AssistantChoice(title: coordinator ? "助理思考强度" : "任务思考强度", selection: Binding(
                    get: { settings[effortKey].string },
                    set: { select(coordinator: coordinator, effort: $0.isEmpty ? nil : $0, selectingEffort: true) }),
                    options: [("", coordinator ? "跟随任务强度" : "使用模型默认")] + (chosen.map(AssistantModels.efforts) ?? []).map { ($0, $0) })
            }
        }.disabled(!model.online || !context.matches(computer: model.computer?.id, state: model.assistant, generation: model.generation) || model.busy.contains("assistant-model"))
    }
    private func select(coordinator: Bool, model selected: String? = nil, effort: String? = nil, selectingEffort: Bool) {
        model.run("assistant-model") { try await model.updateAssistantModel(coordinator: coordinator, model: selected, effort: effort, selectingEffort: selectingEffort, context: context) }
    }
}
