import SwiftUI
import PocketCore
import QuickLook

struct AssistantSchedulesView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var create = false
    var body: some View {
        PocketPage {
            if model.assistant.raw["schedules"].array.isEmpty { PocketEmpty(icon: "calendar.badge.clock", title: "到时候，助理接着做", detail: "安排一次提醒，或让助理按固定时间处理事情。") }
            ForEach(model.assistant.raw["schedules"].array, id: \.["id"]) { schedule in
                PSection {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(schedule["spec"]["prompt"].string).font(.headline)
                        if schedule["next_ms"].int > 0 { Text(Date(timeIntervalSince1970: Double(schedule["next_ms"].int) / 1000), style: .date).font(.footnote).foregroundStyle(PColor.muted) }
                        if let error = schedule["error"].optionalString { Text(error).font(.footnote).foregroundStyle(PColor.danger) }
                        HStack {
                            Button(schedule["paused"].bool ? "恢复" : "暂停") { control(schedule, action: schedule["paused"].bool ? "resume" : "pause") }
                            Button("现在运行") { control(schedule, action: "run") }
                            Spacer()
                            Menu { Button("删除", role: .destructive) { control(schedule, action: "delete") } } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                        }.font(.subheadline)
                    }.padding(16)
                }
            }
        }.navigationTitle("定时事项").toolbar { Button { create = true } label: { Image(systemName: "plus") }.accessibilityLabel("新增定时事项") }
            .sheet(isPresented: $create) { NavigationStack { ScheduleEditor() } }
    }
    private func control(_ schedule: JSON, action: String) { model.run("schedule:" + schedule["id"].string) { _ = try await model.assistantAction("assistant/schedule/\(action)", fields: ["scheduleId": schedule["id"]]) } }
}

struct ScheduleEditor: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var kind = "Once"
    @State private var date = Date().addingTimeInterval(3600)
    @State private var zone = TimeZone.current.identifier
    @State private var interval = 60
    var body: some View {
        PocketPage {
            PSection("要做的事") { TextEditor(text: $prompt).frame(minHeight: 120).padding(10) }
            PSection("时间") {
                Picker("重复", selection: $kind) { Text("一次").tag("Once"); Text("每天").tag("Daily"); Text("每周").tag("Weekly"); Text("间隔").tag("Interval") }.padding()
                if kind == "Interval" { Stepper("每 \(interval) 分钟", value: $interval, in: 1...527040).padding() }
                else { DatePicker("时间", selection: $date, displayedComponents: kind == "Daily" ? [.hourAndMinute] : [.date, .hourAndMinute]).padding() }
                Picker("时区", selection: $zone) { ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { Text($0).tag($0) } }.padding()
            }
            Text("这项安排按只读权限执行；需要修改项目时，助理会先取得授权。").font(.footnote).foregroundStyle(PColor.muted)
            Button("创建安排") { model.run("schedule-create") {
                let spec = try AssistantSchedule.spec(prompt: prompt, kind: kind, date: date, zone: zone, interval: interval)
                _ = try await model.assistantAction("assistant/schedule/create", fields: ["spec": spec]); dismiss()
            } }.buttonStyle(PocketButtonStyle(primary: true)).disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy.contains("schedule-create"))
        }.navigationTitle("新增定时事项").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    }
}

struct AssistantMemoryView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var editing: String?
    @State private var text = ""
    @State private var editor = false
    var body: some View {
        PocketPage {
            if model.assistant.raw["memories"].array.isEmpty { PocketEmpty(icon: "sparkles", title: "让助理记得你的习惯", detail: "偏好、项目约定和想长期保留的事，都可以放在这里。") }
            ForEach(model.assistant.raw["memories"].array, id: \.["id"]) { memory in
                PSection { VStack(alignment: .leading, spacing: 12) {
                    MarkdownView(text: memory["text"].string)
                    HStack { Button("编辑") { editing = memory["id"].string; text = memory["text"].string; editor = true }; Spacer(); Menu {
                        if model.supports("assistant/memory/undo") { Button("撤销上次修改") { model.run { _ = try await model.assistantAction("assistant/memory/undo", fields: ["memoryId": memory["id"]]) } } }
                        Button("删除", role: .destructive) { model.run { _ = try await model.assistantAction("assistant/memory/delete", fields: ["memoryId": memory["id"]]) } }
                    } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) } }.font(.footnote)
                }.padding(16) }
            }
        }.navigationTitle("记忆").toolbar { Button { editing = nil; text = ""; editor = true } label: { Image(systemName: "plus") }.accessibilityLabel("新增记忆") }
            .sheet(isPresented: $editor) {
                NavigationStack { VStack { TextEditor(text: $text).padding(); Button("保存") { model.run("memory-save") {
                    var fields: [String: JSON] = ["text": .string(text)]; if let editing { fields["memoryId"] = .string(editing) }
                    _ = try await model.assistantAction(editing == nil ? "assistant/memory/add" : "assistant/memory/update", fields: fields); editor = false
                } }.buttonStyle(PocketButtonStyle(primary: true)).disabled(text.isEmpty).padding() }.navigationTitle(editing == nil ? "新增记忆" : "编辑记忆").toolbar { Button("取消") { editor = false } } }
            }
    }
}

struct AssistantArtifactsView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var preview: URL?
    var body: some View {
        PocketPage {
            if model.assistant.raw["artifacts"].array.isEmpty { PocketEmpty(icon: "doc.on.doc", title: "做好的东西，收在这里", detail: "助理交付的文档、图片和代码会跟随任务保留。") }
            ForEach(model.assistant.raw["artifacts"].array, id: \.["id"]) { artifact in
                PSection {
                    VStack(alignment: .leading, spacing: 12) {
                        Label(artifact["name"].optionalString ?? "成果", systemImage: "doc.text").font(.headline)
                        if artifact["kind"].string == "text" { MarkdownView(text: artifact["content"].string); ShareLink(item: artifact["content"].string) { Label("分享", systemImage: "square.and.arrow.up") } }
                        else if artifact["kind"].string == "link", let url = URL(string: artifact["uri"].string), ["http", "https"].contains(url.scheme ?? "") { Link("打开链接", destination: url) }
                        else if artifact["availability"].string == "available" { Button("打开文件") { model.run("artifact:" + artifact["id"].string) { preview = try await model.downloadArtifact(artifact) } }.buttonStyle(PocketButtonStyle()) }
                        else { Text("文件暂不可读取").font(.footnote).foregroundStyle(PColor.muted) }
                    }.padding(16)
                }
            }
        }.navigationTitle("文件与成果").quickLookPreview($preview)
    }
}

struct AssistantHistoryView: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    @State private var history: [JSON] = []
    @State private var folder = ""
    @State private var choosingFolder = false
    var body: some View {
        PocketPage {
            PSection {
                Button { model.run("assistant-switch") { try await model.newAssistantConversation(); dismiss() } } label: { PRow(title: "新对话", icon: "square.and.pencil") }
                Button { choosingFolder = true } label: { PRow(title: "在指定目录开始", icon: "folder.badge.plus") }
            }
            ForEach(history, id: \.["id"]) { conversation in Button { model.run("assistant-switch") { try await model.chooseAssistantConversation(conversation["id"].string); dismiss() } } label: { PSection { PRow(title: conversation["title"].optionalString ?? "新对话", subtitle: conversation["folder"].optionalString, icon: "bubble.left") } } }
        }.navigationTitle("对话历史")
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
    var body: some View {
        PocketPage {
            PSection("怎么与你相处") {
                TextField("角色定位", text: $personality, axis: .vertical).padding()
                TextField("说话风格", text: $tone, axis: .vertical).padding()
                TextField("口头禅（可选）", text: $catchphrase).padding()
            }
            PSection("执行与通知") {
                Picker("执行权限", selection: Binding(get: { permissions }, set: { value in if value == "full_access" { fullAccessConfirmation = true } else { permissions = value } })) { Text("需要时询问").tag("ask"); Text("完全访问").tag("full_access") }.padding()
                Picker("时区", selection: $zone) { ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { Text($0).tag($0) } }.padding()
                Toggle("完成时告诉我", isOn: $completed).padding(); Toggle("失败时告诉我", isOn: $failed).padding(); Toggle("需要我时告诉我", isOn: $waiting).padding()
            }
            if !model.assistant.raw["models"].array.isEmpty {
                PSection("模型") {
                    ForEach([("model", "任务模型"), ("coordinator_model", "助理模型")], id: \.0) { key, title in
                        Menu {
                            Button("跟随默认") { patch(key, .null) }
                            ForEach(model.assistant.raw["models"].array, id: \.["id"]) { raw in let item = NativeModel(raw); Button(item.name) { patch(key, .string(item.id)) } }
                        } label: { PRow(title: title, subtitle: model.assistant.raw["settings"][key].optionalString ?? "跟随默认", icon: "sparkle") }
                    }
                }
            }
            Button("保存设置") { model.run("assistant-settings") {
                let patch: JSON = ["personality": .string(personality), "tone": .string(tone), "catchphrase": .string(catchphrase), "timezone": .string(zone), "permission_mode": .string(permissions), "notifications": ["completed": .bool(completed), "failed": .bool(failed), "waiting_user": .bool(waiting)]]
                _ = try await model.assistantAction("assistant/settings/update", fields: ["patch": patch])
            } }.buttonStyle(PocketButtonStyle(primary: true)).disabled(personality.isEmpty || tone.isEmpty)
            Button(model.assistant.raw["paused"].bool ? "恢复助理" : "暂停助理") { model.run("assistant-pause") { _ = try await model.assistantAction(model.assistant.raw["paused"].bool ? "assistant/resume" : "assistant/pause") } }.buttonStyle(PocketButtonStyle())
        }.navigationTitle("助理设置")
            .task { let s = model.assistant.raw["settings"]; personality = s["personality"].string; tone = s["tone"].string; catchphrase = s["catchphrase"].string; zone = s["timezone"].optionalString ?? zone; permissions = s["permission_mode"].optionalString ?? "ask"; completed = s["notifications"]["completed"] != false; failed = s["notifications"]["failed"] != false; waiting = s["notifications"]["waiting_user"] != false }
            .confirmationDialog("允许助理在电脑上完全访问文件并执行操作？", isPresented: $fullAccessConfirmation) { Button("允许完全访问") { permissions = "full_access" } }
    }
    private func patch(_ key: String, _ value: JSON) { model.run("assistant-model") { _ = try await model.assistantAction("assistant/settings/update", fields: ["patch": .object([key: value])]) } }
}
