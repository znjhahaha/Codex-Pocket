import SwiftUI
import PocketCore

struct SessionsView: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var search = ""
    @State private var archived = false
    @State private var project = ""
    @State private var pairing = false
    @State private var creation = false
    @State private var opening: String?
    @Namespace private var cards
    var shown: [Chat] { model.chats.filter { !$0.subagent && (project.isEmpty || $0.project == project) }.sorted { model.pinned.contains($0.id) && !model.pinned.contains($1.id) } }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if model.computer == nil {
                    PocketMark(size: 72).padding(.top, 30)
                    PocketEmpty(icon: "iphone.and.arrow.forward", title: "把电脑上的事，带在身边", detail: "接着聊、看进展，或把一个念头交给助理。连接你的 Windows、Mac 或 Linux SSH 主机就能开始。")
                    Button("连接电脑") { pairing = true }.buttonStyle(PocketButtonStyle(primary: true)).accessibilityIdentifier("pair-computer")
                } else {
                    HStack {
                        Menu {
                            ForEach(model.computers) { computer in Button(computer.name) { model.run("switch-computer") { try await model.chooseComputer(computer) } } }
                            Divider(); Button("连接另一台电脑", systemImage: "plus") { pairing = true }
                        } label: { Label(model.computer?.name ?? "电脑", systemImage: "desktopcomputer").font(.subheadline.weight(.medium)) }
                        Spacer(); if !model.online { QuietWorking() }
                    }.padding(.top, 8)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in if let label = model.offlineLabel { Text(label).font(.footnote).foregroundStyle(PColor.muted) } }
                    let projects = Array(Set(model.chats.map(\.project).filter { !$0.isEmpty })).sorted()
                    if !projects.isEmpty {
                        ScrollView(.horizontal) {
                            HStack { projectChip("全部", id: ""); ForEach(projects, id: \.self) { item in projectChip(URL(fileURLWithPath: item).lastPathComponent, id: item) } }.padding(.vertical, 2)
                        }.scrollIndicators(.hidden)
                    }
                    if shown.isEmpty { PocketEmpty(icon: "bubble.left", title: search.isEmpty ? "从一个新对话开始" : "没有找到对话", detail: search.isEmpty ? "电脑上已有的对话会出现在这里。" : "换个词，或看看已归档的对话。") }
                    ForEach(shown) { chat in
                        Button {
                            opening = chat.id
                            model.run("open-chat") { defer { opening = nil }; try await model.open(chat) }
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .firstTextBaseline) { Text(chat.title).font(.headline).foregroundStyle(PColor.ink); Spacer(); if opening == chat.id { QuietWorking() } }
                                if !chat.preview.isEmpty { Text(chat.preview).font(.subheadline).foregroundStyle(PColor.muted).lineLimit(2).multilineTextAlignment(.leading) }
                                if !chat.cwd.isEmpty { Text(URL(fileURLWithPath: chat.cwd).lastPathComponent).font(.caption).foregroundStyle(PColor.muted) }
                            }.padding(18).frame(maxWidth: .infinity, alignment: .leading).background(PColor.surface, in: RoundedRectangle(cornerRadius: 19)).overlay(RoundedRectangle(cornerRadius: 19).stroke(PColor.line, lineWidth: 0.7))
                        }.buttonStyle(.plain).matchedTransitionSource(id: chat.id, in: cards)
                            .contextMenu { Button(model.pinned.contains(chat.id) ? "取消置顶" : "置顶", systemImage: "pin") { model.run { try await model.togglePin(chat) } } }
                    }
                    if !model.nextChats.isNull { Button("更多对话") { model.run("more-chats") { try await model.loadChats(more: true) } }.buttonStyle(PocketButtonStyle()) }
                }
            }.padding(20).frame(maxWidth: 760)
        }.background(PColor.background).navigationTitle("对话")
            .searchable(text: $search, prompt: "搜索对话")
            .task(id: search) { do { try await Task.sleep(for: .milliseconds(300)); if model.online { try await model.loadChats(search: search, archived: archived) } } catch {} }
            .refreshable { do { if model.online { try await model.loadChats(search: search, archived: archived) } else { model.startConnection() } } catch { model.error = PocketModel.friendly(error) } }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Menu { Toggle("已归档", isOn: $archived) } label: { Image(systemName: "line.3.horizontal.decrease") }.accessibilityLabel("筛选对话") }
                ToolbarItem(placement: .topBarTrailing) { Button { creation = true } label: { Image(systemName: "square.and.pencil") }.disabled(!model.online).accessibilityLabel("新对话") }
            }
            .onChange(of: archived) { _, value in model.run("filter") { try await model.loadChats(search: search, archived: value) } }
            .sheet(isPresented: $pairing) { NavigationStack { PairingView() } }
            .sheet(isPresented: $creation) { NavigationStack { CreateConversationView() } }
            .navigationDestination(isPresented: Binding(get: { model.selected != nil }, set: { if !$0 { Task { await model.closeChat() } } })) {
                ConversationView().navigationTransition(.zoom(sourceID: model.selected?.id ?? "", in: cards))
            }
    }
    private func projectChip(_ title: String, id: String) -> some View {
        Button { withAnimation(reduceMotion || contrast == .increased || ProcessInfo.processInfo.isLowPowerModeEnabled ? nil : .snappy(duration: 0.2)) { project = id } } label: { Text(title).font(.subheadline).padding(.horizontal, 14).padding(.vertical, 9).background(project == id ? PColor.accentSoft : PColor.fill, in: Capsule()).foregroundStyle(project == id ? PColor.accent : PColor.muted) }.frame(minHeight: 44)
    }
}

struct CreateConversationView: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    @State private var runtime = ""
    @State private var cwd = ""
    @State private var project: String?
    @State private var projects: [JSON] = []
    @State private var mode = "desktop"
    @State private var register = false
    @State private var makeDirectory = false
    var available: [Runtime] { model.runtimes.filter { $0.online && $0.role != "managedHost" && $0.supports("thread/start") } }
    var target: Runtime? { available.first { $0.id == runtime } }
    var body: some View {
        PocketPage {
            Text("开始一段新对话").font(.largeTitle.weight(.semibold)).padding(.top, 10)
            PSection("运行端") {
                ForEach(available) { item in Button { runtime = item.id } label: { HStack { PRow(title: item.label, subtitle: item.id, icon: "desktopcomputer", chevron: false); if runtime == item.id { Image(systemName: "checkmark").padding(.trailing, 16) } } } }
                if available.isEmpty {
                    Text("电脑尚未启动运行端。").padding()
                    Picker("会话方式", selection: $mode) { if !model.capabilities.contains("runtime.desktop.unavailable") { Text("跟随桌面").tag("desktop") }; Text("独立 CLI").tag("cli") }.padding()
                    Button("启动运行端") { model.run("runtime-ensure") {
                        _ = try await model.mutate(WireAction("runtime/ensure", ["source": .string(mode)]), scope: "global")
                        let reply = try await model.read("runtimes/list"); model.runtimes = reply["data"].array.map(Runtime.init)
                    } }.buttonStyle(PocketButtonStyle()).padding().disabled(!model.capabilities.contains("runtime/ensure"))
                }
            }
            PSection("项目与目录") {
                TextField("电脑上的工作目录（可选）", text: $cwd).textInputAutocapitalization(.never).autocorrectionDisabled().padding(16)
                if let target, ProjectCreation.canRegister(target) {
                    Toggle("登记为项目", isOn: $register).padding(.horizontal, 16).padding(.bottom, 12)
                    if register, project == nil, target.supports("fs/createDirectory") {
                        Toggle("同时创建这个目录", isOn: $makeDirectory).padding(.horizontal, 16).padding(.bottom, 12)
                    }
                }
                ForEach(projects, id: \.["id"]) { item in
                    Button { project = item["id"].string; cwd = item["roots"].array.first?["path"].string ?? cwd } label: { PRow(title: item["name"].optionalString ?? item["id"].string, subtitle: item["roots"].array.first?["path"].string, icon: project == item["id"].string ? "checkmark.circle" : "folder", chevron: false) }
                }
            }
            Button("创建对话") { model.run("create-chat") {
                guard let target = available.first(where: { $0.id == runtime }) else { return }
                try await model.createChat(runtime: target, cwd: cwd, project: project, register: register, makeDirectory: register && makeDirectory); dismiss()
            } }.buttonStyle(PocketButtonStyle(primary: true)).disabled(runtime.isEmpty || (register && cwd.isEmpty) || model.busy.contains("create-chat"))
        }.navigationTitle("新对话").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .task { runtime = available.first?.id ?? "" }
            .task(id: runtime) {
                projects = []; project = nil; register = false; makeDirectory = false
                let requested = runtime
                if let target, target.supports("project/list"), target.field("projectId", method: "thread/start") {
                    do { let loaded = try await model.projects(runtime: target); if runtime == requested, !Task.isCancelled { projects = loaded } }
                    catch is CancellationError {} catch { model.error = PocketModel.friendly(error) }
                }
            }
            .onChange(of: cwd) { _, value in
                if let project, let chosen = projects.first(where: { $0["id"].string == project }), !ProjectCreation.contains(chosen, directory: value) { self.project = nil }
            }
    }
}
