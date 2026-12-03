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
    var body: some View {
        AssistantPage {
            VStack(alignment: .leading, spacing: 4) {
                Text("把事项放在合适的时间").font(PFont.title)
                Text("按所选时区执行；默认跳过错过的时间，可在每项中设置补执行。").font(PFont.bodySmall).foregroundStyle(PColor.muted)
            }.padding(.horizontal, 4)
            Button { if let context = try? model.assistantContext() { editor = Editor(schedule: nil, context: context) } } label: {
                PocketLabel("创建定时事项", icon: "plus").frame(maxWidth: .infinity)
            }.buttonStyle(PocketButtonStyle(primary: true)).disabled(!model.online || !model.supports("assistant/schedule/create")).accessibilityIdentifier("assistant-schedule-add")
            if model.assistant.raw["schedules"].array.isEmpty { PocketEmpty(icon: "calendar.badge.clock", title: "到时候，助理接着做", detail: "安排一次提醒，或让助理按固定时间处理事情。") }
            ForEach(model.assistant.raw["schedules"].array, id: \.["id"]) { schedule in
                PSection {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(schedule["spec"]["prompt"].string).font(PFont.titleSmall)
                        if schedule["next_ms"].int > 0 { Text("下次 · " + assistantScheduleDate(schedule["next_ms"], zone: schedule["spec"]["zone"]["name"].string)).font(PFont.bodySmall).foregroundStyle(PColor.muted) }
                        Text(schedule["missed_policy"].string == "run_once" ? "错过后补执行一次" : "错过后跳过并记录").font(PFont.bodySmall).foregroundStyle(PColor.muted)
                        if let error = schedule["error"].optionalString { Text(error).font(PFont.bodySmall).foregroundStyle(PColor.danger) }
                        HStack {
                            if model.supports("assistant/schedule/update") { Button("编辑") { if let context = try? model.assistantContext() { editor = Editor(schedule: schedule, context: context) } } }
                            Button(schedule["paused"].bool ? "恢复" : "暂停") { control(schedule, action: schedule["paused"].bool ? "resume" : "pause") }
                            Button("现在运行") { control(schedule, action: "run") }.disabled(model.assistant.raw["paused"] == true)
                            Spacer()
                            Menu { Button("删除", role: .destructive) { deleteContext = try? model.assistantContext(); deleting = schedule } } label: { Image(pocket: "ellipsis").resizable().scaledToFit().frame(width: 18, height: 18).frame(width: 44, height: 44) }
                        }.font(PFont.bodySmall).disabled(!model.online || model.busy.contains("schedule:" + schedule["id"].string))
                        NavigationLink { ScheduleHistoryView(schedule: schedule) } label: { PocketLabel("执行历史", icon: "clock").font(PFont.labelSmall).frame(minHeight: 48) }
                    }.padding(16)
                }
            }
        }.pocketNavigation(title: "计划与提醒")
            .sheet(item: $editor) { selection in NavigationStack { ScheduleEditor(existing: selection.schedule, context: selection.context) } }
            .confirmationDialog("删除这项定时安排？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) { Button("删除", role: .destructive) { if let schedule = deleting, let context = deleteContext { control(schedule, action: "delete", context: context) }; deleting = nil } }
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
    @State private var draft: AssistantScheduleDraft
    let context: AssistantContext?
    @State private var projectID = ""
    @State private var proof: AssistantProjectProof?
    @State private var checking = false
    @State private var projectError: String?
    @State private var confirmWrites = false
    @State private var proofRequest = UUID()
    @FocusState private var editingPrompt: Bool
    init(existing: JSON? = nil, context: AssistantContext?) { self.existing = existing; self.context = context; _draft = State(initialValue: AssistantScheduleDraft(existing: existing)) }
    private var project: Chat? { model.assistantWorkspaces.first { $0.id == projectID } }
    private var current: Bool { context?.matches(computer: model.computer?.id, state: model.assistant, generation: model.generation) == true }
    var body: some View {
        AssistantPage {
            PSection("要做的事") { TextEditor(text: $draft.prompt).font(PFont.body).scrollContentBackground(.hidden).focused($editingPrompt).frame(minHeight: 120).padding(10).accessibilityIdentifier("schedule-prompt") }
            PSection("执行范围") {
                if let existing {
                    Text(existing["spec"]["directory"].string).textSelection(.enabled)
                    Text(existing["spec"]["writes"].bool ? "保留原有工作区与写入授权。" : "保留原有项目与只读范围。").font(PFont.bodySmall).foregroundStyle(PColor.muted)
                } else {
                    AssistantChoice(title: "工作区", selection: $projectID, options: [("", "助理自己的工作区")] + model.assistantWorkspaces.map { ($0.id, $0.title) }, icon: "folder").accessibilityIdentifier("schedule-workspace")
                    if projectID.isEmpty {
                        Text("可以在助理自己的工作区创建和修改文件。访问外部项目需要已有授权。").font(PFont.bodySmall).foregroundStyle(PColor.muted)
                    } else {
                        Text(projectError ?? (checking ? "正在读取项目权限" : proof?.writable == true ? "项目已有写入权限" : "按只读范围处理")).font(PFont.bodySmall).foregroundStyle(PColor.muted).padding(.horizontal)
                        Button("重新读取权限") { verifyProject() }.padding(.horizontal).disabled(checking)
                        Toggle("使用此项目已有的写入权限", isOn: Binding(get: { draft.writes }, set: { if $0 { confirmWrites = true } else { draft.writes = false } }))
                            .disabled(proof?.writable != true || !current || checking)
                    }
                }
            }
            PSection("时间") {
                if let existing, draft.retainsOneShot(existing), draft.date <= Date() {
                    Text("保留原定时间；修改内容或错过策略不会把这项安排改到未来。").font(PFont.bodySmall).foregroundStyle(PColor.muted).accessibilityIdentifier("schedule-retains-expired-time")
                }
                AssistantChoice(title: "重复", selection: $draft.kind, options: [("Once", "一次"), ("Daily", "每天"), ("Weekly", "每周"), ("Interval", "间隔")])
                if draft.kind == "Interval" {
                    HStack {
                        Text("每 \(draft.interval) 分钟").font(PFont.body).frame(maxWidth: .infinity, alignment: .leading)
                        Button { draft.interval -= 1 } label: {
                            Capsule().fill(PColor.ink).frame(width: 14, height: 1.5).frame(width: 48, height: 48).pocketGlass(in: Circle(), interactive: true)
                        }.buttonStyle(.plain).accessibilityLabel("减少一分钟").disabled(draft.interval <= 1)
                        PocketIconButton(icon: "plus", label: "增加一分钟") { draft.interval += 1 }.disabled(draft.interval >= 527040)
                    }.padding(.horizontal, 12)
                    if let existing, existing["spec"]["kind"]["Interval"]["every_ms"].int % 60_000 != 0,
                       draft.interval == AssistantScheduleDraft(existing: existing).interval {
                        Text("保留原间隔：\(existing["spec"]["kind"]["Interval"]["every_ms"].int / 1000) 秒；调整分钟数后更换间隔。").font(PFont.bodySmall).foregroundStyle(PColor.muted).padding(.horizontal)
                    }
                }
                else { DatePicker("时间", selection: $draft.date, displayedComponents: draft.kind == "Once" ? [.date, .hourAndMinute] : [.hourAndMinute]).datePickerStyle(.compact).font(PFont.body).padding(12).environment(\.timeZone, TimeZone(identifier: draft.zone) ?? .current) }
                if draft.kind == "Weekly" { AssistantChoice(title: "星期", selection: $draft.weekday, options: Array(["周一", "周二", "周三", "周四", "周五", "周六", "周日"].enumerated()).map { ($0.offset, $0.element) }) }
                AssistantChoice(title: "时区", selection: $draft.zone, options: Array(Set(TimeZone.knownTimeZoneIdentifiers + [draft.zone])).sorted().map { ($0, $0) })
                if existing != nil { AssistantChoice(title: "错过执行时", selection: $draft.missedPolicy, options: [("skip", "跳过并记录"), ("run_once", "补执行一次")]).accessibilityIdentifier("schedule-missed-policy") }
                else { Text("错过后默认跳过并记录；创建后可修改。").font(PFont.bodySmall).foregroundStyle(PColor.muted) }
            }
            Button(existing == nil ? "创建安排" : "保存安排") {
                guard let context else { return }; let submitted = draft, selected = project
                model.run("schedule-save") { try await model.saveAssistantSchedule(submitted, existing: existing, project: selected, context: context); dismiss() }
            }.buttonStyle(PocketButtonStyle(primary: true)).disabled(!current || !model.online || draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy.contains("schedule-save") || (!projectID.isEmpty && project == nil)).accessibilityIdentifier("schedule-save")
        }.pocketNavigation(title: existing == nil ? "新增定时事项" : "编辑定时事项")
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成输入") { editingPrompt = false }.accessibilityIdentifier("schedule-keyboard-done") }
            }
            .onChange(of: projectID) { _, _ in draft.writes = false; verifyProject() }
            .confirmationDialog("允许这项定时安排使用所选项目已有的写入权限？", isPresented: $confirmWrites) { Button("允许使用") { if proof?.writable == true, current { draft.writes = true } } }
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

private func assistantScheduleDate(_ value: JSON, zone: String) -> String {
    let formatter = DateFormatter(); formatter.dateStyle = .medium; formatter.timeStyle = .short; formatter.timeZone = TimeZone(identifier: zone) ?? .current
    return formatter.string(from: Date(timeIntervalSince1970: Double(value.int) / 1000))
}
struct ScheduleHistoryView: View {
    @EnvironmentObject private var model: PocketModel
    let schedule: JSON
    private var runs: [JSON] { model.assistant.raw["scheduleRuns"].array.filter { $0["schedule_id"] == schedule["id"] }.sorted { $0["created_at_ms"].int > $1["created_at_ms"].int } }
    var body: some View {
        AssistantPage {
            Text(schedule["spec"]["prompt"].string).font(PFont.titleSmall)
            if runs.isEmpty { PocketEmpty(icon: "clock", title: "还没有执行记录", detail: "每次执行与错过的时间都会保留在这里。") }
            ForEach(runs, id: \.["id"]) { run in
                PSection {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(assistantScheduleDate(run["due_ms"], zone: schedule["spec"]["zone"]["name"].string))
                        Text((run["status"].string == "skipped" ? "已跳过" : statusLabel(run["status"].string)) + (run["manual"].bool ? " · 手动执行" : "")).font(PFont.bodySmall).foregroundStyle(PColor.muted)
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
                PSection { VStack(alignment: .leading, spacing: 12) {
                    MarkdownView(text: memory["text"].string)
                    HStack { Button("编辑") { editing = memory["id"].string; text = memory["text"].string; editor = true }; Spacer(); Menu {
                        if model.supports("assistant/memory/undo") { Button("撤销上次修改") { model.run { _ = try await model.assistantAction("assistant/memory/undo", fields: ["memoryId": memory["id"]]) } } }
                        Button("删除", role: .destructive) { model.run { _ = try await model.assistantAction("assistant/memory/delete", fields: ["memoryId": memory["id"]]) } }
                    } label: { Image(pocket: "ellipsis").resizable().scaledToFit().frame(width: 18, height: 18).frame(width: 44, height: 44) } }.font(PFont.bodySmall)
                }.padding(16) }
            }
        }.pocketNavigation(title: "记忆") { PocketIconButton(icon: "plus", label: "新增记忆") { editing = nil; text = ""; editor = true } }
            .sheet(isPresented: $editor) {
                NavigationStack { AssistantPage { PSection { TextEditor(text: $text).font(PFont.body).scrollContentBackground(.hidden).frame(minHeight: 220).padding(10) }; Button("保存") { model.run("memory-save") {
                    var fields: [String: JSON] = ["text": .string(text)]; if let editing { fields["memoryId"] = .string(editing) }
                    _ = try await model.assistantAction(editing == nil ? "assistant/memory/add" : "assistant/memory/update", fields: fields); editor = false
                } }.buttonStyle(PocketButtonStyle(primary: true)).disabled(text.isEmpty) }.pocketNavigation(title: editing == nil ? "新增记忆" : "编辑记忆") }
            }
    }
}

struct AssistantArtifactsView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var preview: URL?
    var body: some View {
        AssistantPage {
            if model.assistant.raw["artifacts"].array.isEmpty { PocketEmpty(icon: "doc.on.doc", title: "做好的东西，收在这里", detail: "助理交付的文档、图片和代码会跟随任务保留。") }
            ForEach(model.assistant.raw["artifacts"].array, id: \.["id"]) { artifact in
                PSection {
                    VStack(alignment: .leading, spacing: 12) {
                        PocketLabel(artifact["name"].optionalString ?? "成果", icon: "doc.text").font(PFont.titleSmall)
                        if artifact["kind"].string == "text" { MarkdownView(text: artifact["content"].string); ShareLink(item: artifact["content"].string) { PocketLabel("分享", icon: "square.and.arrow.up") } }
                        else if artifact["kind"].string == "link", let url = URL(string: artifact["uri"].string), ["http", "https"].contains(url.scheme ?? "") { Link("打开链接", destination: url) }
                        else if artifact["availability"].string == "available" { Button("打开文件") { model.run("artifact:" + artifact["id"].string) { preview = try await model.downloadArtifact(artifact) } }.buttonStyle(PocketButtonStyle()) }
                        else { Text("文件暂不可读取").font(PFont.bodySmall).foregroundStyle(PColor.muted) }
                    }.padding(16)
                }
            }
        }.pocketNavigation(title: "文件").quickLookPreview($preview)
    }
}

struct AssistantHistoryView: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    @State private var history: [JSON] = []
    @State private var folder = ""
    @State private var choosingFolder = false
    var body: some View {
        AssistantPage {
            PSection {
                Button { model.run("assistant-switch") { try await model.newAssistantConversation(); dismiss() } } label: { PRow(title: "新对话", icon: "square.and.pencil") }
                Button { choosingFolder = true } label: { PRow(title: "在指定目录开始", icon: "folder.badge.plus") }
            }
            ForEach(history, id: \.["id"]) { conversation in Button { model.run("assistant-switch") { try await model.chooseAssistantConversation(conversation["id"].string); dismiss() } } label: { PSection { PRow(title: conversation["title"].optionalString ?? "新对话", subtitle: conversation["folder"].optionalString, icon: "bubble.left") } } }
        }.pocketNavigation(title: "历史对话")
            .task { model.run("assistant-history-list") { history = try await model.read("assistant/v2/conversation/list")["data"].array } }
            .alert("新对话的资料目录", isPresented: $choosingFolder) { TextField("电脑上的目录", text: $folder); Button("创建") { model.run("assistant-switch") { try await model.newAssistantConversation(folder: folder); dismiss() } }; Button("取消", role: .cancel) {} }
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
            PSection("怎么与你相处") {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("角色定位", text: $personality, axis: .vertical).lineLimit(3...8).pocketTextField()
                    TextField("说话风格", text: $tone, axis: .vertical).lineLimit(2...5).pocketTextField()
                    TextField("口头禅（可选）", text: $catchphrase).pocketTextField()
                }.padding(6)
            }
            PSection("执行与通知") {
                AssistantChoice(title: "执行权限", selection: Binding(get: { permissions }, set: { value in if value == "full_access" { fullAccessConfirmation = true } else { permissions = value } }), options: [("ask", "需要时询问"), ("full_access", "完全访问")], icon: "checkmark.shield")
                AssistantChoice(title: "时区", selection: $zone, options: TimeZone.knownTimeZoneIdentifiers.map { ($0, $0) }, icon: "globe")
                Toggle("完成时告诉我", isOn: $completed); Toggle("失败时告诉我", isOn: $failed); Toggle("需要我时告诉我", isOn: $waiting)
            }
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
            .confirmationDialog("允许助理在电脑上完全访问文件并执行操作？", isPresented: $fullAccessConfirmation) { Button("允许完全访问") { permissions = "full_access" } }
            .sheet(isPresented: $choosingDefaultFolder, onDismiss: {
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
                Menu {
                    Button(coordinator ? "跟随任务模型" : "跟随运行入口默认") { select(coordinator: coordinator, selectingEffort: false) }
                    ForEach(Array(catalog.enumerated()), id: \.offset) { _, item in
                        Button(item["displayName"].optionalString ?? AssistantModels.name(item)) { select(coordinator: coordinator, model: AssistantModels.name(item), selectingEffort: false) }
                    }
                } label: { PRow(title: coordinator ? "助理模型" : "任务模型", subtitle: settings[modelKey].optionalString ?? (coordinator ? "跟随任务模型" : "运行入口默认"), icon: "sparkle") }
                Menu {
                    Button(coordinator ? "跟随任务强度" : "使用模型默认") { select(coordinator: coordinator, selectingEffort: true) }
                    ForEach(chosen.map(AssistantModels.efforts) ?? [], id: \.self) { effort in
                        Button(effort) { select(coordinator: coordinator, effort: effort, selectingEffort: true) }
                    }
                } label: { PRow(title: coordinator ? "助理思考强度" : "任务思考强度", subtitle: settings[effortKey].optionalString ?? (coordinator ? settings["effort"].optionalString ?? "跟随任务强度" : "模型默认"), icon: "slider.horizontal.3") }
            }
        }.disabled(!model.online || !context.matches(computer: model.computer?.id, state: model.assistant, generation: model.generation) || model.busy.contains("assistant-model"))
    }
    private func select(coordinator: Bool, model selected: String? = nil, effort: String? = nil, selectingEffort: Bool) {
        model.run("assistant-model") { try await model.updateAssistantModel(coordinator: coordinator, model: selected, effort: effort, selectingEffort: selectingEffort, context: context) }
    }
}
