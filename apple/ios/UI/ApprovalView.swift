import SwiftUI
import PocketCore

struct ApprovalView: View {
    @EnvironmentObject private var model: PocketModel
    let approval: PendingApproval
    @State private var answers: [String: String] = [:]
    private var command: Bool { ["item/commandExecution/requestApproval", "item/fileChange/requestApproval"].contains(approval.method) }
    private var question: Bool { approval.method == "item/tool/requestUserInput" }
    private var enabled: Bool { model.online && !approval.deliveryPending && !model.busy.contains("approval:" + approval.id) }
    var body: some View {
        PSection {
            VStack(alignment: .leading, spacing: 14) {
                PocketLabel(command ? "需要你的允许" : question ? "想请你补充一点信息" : "请在电脑上处理这项请求", icon: command ? "checkmark.shield" : "bubble.left").font(PFont.title)
                if command {
                    if !approval.params["reason"].string.isEmpty { Text(approval.params["reason"].string) }
                    if !approval.params["command"].string.isEmpty { CodeBlock(text: approval.params["command"].string, language: "shell") }
                    ForEach(approval.params["changes"].array, id: \.["path"]) { change in Text(change["path"].string).font(.system(.footnote, design: .monospaced)) }
                    if !approval.params["cwd"].string.isEmpty { Text(approval.params["cwd"].string).font(PFont.caption).foregroundStyle(PColor.muted) }
                    ViewThatFits(in: .horizontal) { decisions; VStack(alignment: .leading, spacing: 8) { decision("accept", "允许一次"); decision("acceptForSession", "本会话允许"); decision("decline", "拒绝"); decision("cancel", "取消任务") } }
                } else if question {
                    ForEach(approval.params["questions"].array, id: \.["id"]) { q in
                        VStack(alignment: .leading, spacing: 9) {
                            Text(q["question"].optionalString ?? q["header"].string).font(PFont.body.weight(.medium))
                            ForEach(q["options"].array, id: \.["label"]) { option in
                                Button { answers[q["id"].string] = option["label"].string } label: { PRow(title: option["label"].string, subtitle: option["description"].optionalString, icon: answers[q["id"].string] == option["label"].string ? "checkmark.circle.fill" : "circle", chevron: false) }.background(PColor.sunken, in: RoundedRectangle(cornerRadius: 12))
                            }
                            if q["isSecret"].bool { SecureField("输入回答", text: answer(q["id"].string)).textFieldStyle(PocketTextFieldStyle()) }
                            else { TextField("填写回答或补充说明", text: answer(q["id"].string), axis: .vertical).textFieldStyle(PocketTextFieldStyle()) }
                        }
                    }
                    Button("提交回答") {
                        let values = answers.mapValues { JSON.object(["answers": .array([.string($0)])]) }
                        model.run("approval:" + approval.id) { try await model.respond(approval, response: ["answers": .object(values)]) }
                    }.buttonStyle(PocketButtonStyle(primary: true)).disabled(!enabled || approval.params["questions"].array.contains { (answers[$0["id"].string] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                }
                if approval.deliveryPending { PocketLabel("回答已送出，等待确认", icon: "clock").font(PFont.bodySmall).foregroundStyle(PColor.muted) }
            }.padding(16)
        }
    }
    private var decisions: some View { HStack { decision("accept", "允许一次"); decision("acceptForSession", "本会话允许"); decision("decline", "拒绝"); decision("cancel", "取消任务") } }
    @ViewBuilder private func decision(_ value: String, _ label: String) -> some View {
        let advertised = approval.params["availableDecisions"]
        if advertised.isNull ? ["accept", "decline", "cancel"].contains(value) : advertised.array.contains(.string(value)) {
            Button(label) { model.run("approval:" + approval.id) { try await model.respond(approval, response: ["decision": .string(value)]) } }.buttonStyle(PocketButtonStyle(primary: value == "accept")).disabled(!enabled)
        }
    }
    private func answer(_ id: String) -> Binding<String> { Binding(get: { answers[id] ?? "" }, set: { answers[id] = $0 }) }
}

struct SubagentsView: View {
    @EnvironmentObject private var model: PocketModel
    var parent: Chat? = nil
    var observed: Timeline? = nil
    var children: [Chat] {
        guard let root = parent ?? model.selected else { return [] }
        return ChildRoster.chats(parent: root, timeline: observed ?? model.timeline, directory: model.chats)
    }
    var body: some View {
        PocketForm {
            if children.isEmpty { PocketEmpty(icon: "person.2", title: "子任务会在这里出现", detail: "这段对话派出的任务，可在这里查看原始进展。") }
            ForEach(children) { child in
                NavigationLink { SubagentReader(chat: child) } label: {
                    Label { VStack(alignment: .leading, spacing: 4) { Text(child.title); if !child.preview.isEmpty { Text(child.preview).font(PFont.bodySmall).foregroundStyle(PColor.muted).lineLimit(2) } } } icon: { Image(pocket: "person") }
                }
            }
        }.pocketNavigation(title: "子任务")
    }
}

struct WorkspaceView: View {
    @EnvironmentObject private var model: PocketModel
    var path = ""
    var directory = true
    @State private var entries: [JSON] = []
    @State private var content: String?
    @State private var failure: String?
    var body: some View {
        Group {
            if directory {
                PocketForm {
                    if let failure { Text(failure).foregroundStyle(PColor.muted) }
                    ForEach(entries, id: \.["path"]) { entry in
                        NavigationLink { WorkspaceView(path: entry["path"].string, directory: entry["kind"].string == "directory") } label: {
                            PRow(title: entry["name"].optionalString ?? URL(fileURLWithPath: entry["path"].string).lastPathComponent, icon: entry["kind"].string == "directory" ? "folder" : "doc.text")
                        }
                    }
                }
            } else {
                PocketPage { if let content { MarkdownView(text: content) }; if let failure { Text(failure).foregroundStyle(PColor.muted) } }
            }
        }.pocketNavigation(title: path.isEmpty ? "项目文件" : URL(fileURLWithPath: path).lastPathComponent)
            .task { await load() }
    }
    private func load() async {
        guard let chat = model.selected else { return }
        var params: JSON = ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread)]
        if !path.isEmpty { params["path"] = .string(path) }
        do {
            if directory {
                let reply = try await model.read("workspace/list", params)
                entries = reply["entries"].array
                if reply["truncated"].bool { failure = "此目录内容较多，只显示电脑返回的部分文件。" }
            } else {
                let reply = try await model.read("workspace/read", params)
                content = reply["text"].string
                if reply["truncated"].bool { failure = "文件较大，只显示前面的内容。" }
            }
        } catch {
            failure = PocketModel.friendly(error)
        }
    }
}
