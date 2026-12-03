import SwiftUI
import PocketCore

struct SessionsView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var search = ""
    @State private var archived = false
    @State private var project = ""
    @State private var pairing = false
    @State private var creation = false
    @State private var opening: String?
    @State private var searching = false
    private var motion = PocketMotionPolicy()
    @Namespace private var projectPill
    var shown: [Chat] { model.chats.filter { !$0.subagent && (project.isEmpty || $0.project == project) }.sorted { model.pinned.contains($0.id) && !model.pinned.contains($1.id) } }
    var body: some View {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            if model.computer == nil {
                VStack(alignment: .leading, spacing: 18) {
                    PocketMark(size: 72).padding(.top, 30)
                    PocketEmpty(icon: "iphone.and.arrow.forward", title: "把电脑上的事，带在身边", detail: "接着聊、看进展，或把一个念头交给助理。连接你的 Windows、Mac 或 Linux SSH 主机就能开始。")
                    Button("连接电脑") { pairing = true }.buttonStyle(PocketButtonStyle(primary: true)).accessibilityIdentifier("pair-computer")
                }.padding(20)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    if searching {
                        HStack {
                            TextField("搜索对话", text: $search).textFieldStyle(PocketTextFieldStyle())
                            Menu { Toggle("已归档", isOn: $archived) } label: {
                                Image(pocket: "line.3.horizontal.decrease").resizable().scaledToFit().frame(width: 21, height: 21).frame(width: 48, height: 48)
                            }.accessibilityLabel("筛选对话")
                        }.padding(.horizontal, 20)
                    }
                    let projects = Array(Set(model.chats.map(\.project).filter { !$0.isEmpty })).sorted()
                    if !projects.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                projectChip("", title: "全部项目")
                                ForEach(projects, id: \.self) { item in projectChip(item, title: URL(fileURLWithPath: item).lastPathComponent) }
                            }.padding(.horizontal, 20).padding(.vertical, 10)
                        }
                    }
                }
                HStack(spacing: 22) {
                    ForEach([false, true], id: \.self) { value in
                        Button { archived = value } label: {
                            VStack(spacing: 10) {
                                Text(value ? "已归档" : "最近聊天").font(PFont.label)
                                    .foregroundStyle(archived == value ? PColor.ink : PColor.muted)
                                Capsule().fill(archived == value ? PColor.ink : Color.clear).frame(width: 24, height: 2)
                            }
                        }.buttonStyle(.plain).accessibilityAddTraits(archived == value ? [.isSelected] : [])
                    }
                    Spacer()
                    Text("\(shown.count) 个").font(PFont.labelSmall).foregroundStyle(PColor.muted)
                }.padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 16)
                if !shown.isEmpty {
                    HStack(spacing: 8) {
                        Text(archived ? "已归档" : "最近").font(PFont.label).foregroundStyle(PColor.muted)
                        Text("\(shown.count)").font(PFont.labelSmall).foregroundStyle(PColor.inkFaint)
                    }.padding(.horizontal, 22).padding(.bottom, 8)
                }
                Group {
                    if shown.isEmpty { PocketEmpty(icon: "bubble.left", title: search.isEmpty ? "从一个新对话开始" : "没有找到对话", detail: search.isEmpty ? "电脑上已有的对话会出现在这里。" : "换个词，或看看已归档的对话。") }
                    ForEach(shown) { chat in
                        Button {
                            opening = chat.id
                            model.run("open-chat") { defer { opening = nil }; try await model.open(chat) }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    if model.pinned.contains(chat.id) { Image(pocket: "pin").resizable().frame(width: 14, height: 14).foregroundStyle(PColor.muted) }
                                    Text(chat.title).font(PFont.body.weight(.medium)).foregroundStyle(PColor.ink).lineLimit(1)
                                    Spacer(); if opening == chat.id { QuietWorking() }
                                }
                                if !chat.preview.isEmpty { Text(chat.preview).font(PFont.body).foregroundStyle(PColor.muted).lineLimit(1) }
                            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(.horizontal, 12).padding(.vertical, 10).contentShape(RoundedRectangle(cornerRadius: 16))
                        }
                            .buttonStyle(.plain).padding(.horizontal, 10)
                            .contextMenu { Button(model.pinned.contains(chat.id) ? "取消置顶" : "置顶", systemImage: "pin") { model.run { try await model.togglePin(chat) } } }
                    }
                    if !model.nextChats.isNull { Button("更多对话") { model.run("more-chats") { try await model.loadChats(more: true) } }.buttonStyle(PocketButtonStyle()) }
                }
            }
          }.padding(.bottom, 16)
        }.pocketScreen()
            .pocketHeader(back: false) {
                Menu {
                    ForEach(model.computers) { computer in Button(computer.name) { model.run("switch-computer") { try await model.chooseComputer(computer) } } }
                    Divider(); Button("连接另一台电脑", systemImage: "plus") { pairing = true }
                } label: {
                    HStack(spacing: 8) {
                        Text("Codex").font(PFont.titleLarge).foregroundStyle(PColor.ink)
                        Circle().fill(model.online ? PColor.positive : PColor.inkFaint).frame(width: 6, height: 6)
                        Text(model.computer?.name ?? "选择电脑").font(PFont.bodySmall).foregroundStyle(PColor.muted).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(pocket: "chevron.down").resizable().scaledToFit().frame(width: 14, height: 14).foregroundStyle(PColor.muted)
                    }.padding(.horizontal, 16).frame(minHeight: 48).pocketGlass(in: Capsule(), clear: true)
                }.accessibilityIdentifier("home-host")
            } trailing: {
                PocketIconButton(icon: searching ? "xmark" : "magnifyingglass", label: "搜索对话") { searching.toggle() }
                PocketIconButton(icon: "pencil", label: "新对话", solid: true) { creation = true }.disabled(!model.online)
            }
            .task(id: search) { do { try await Task.sleep(for: .milliseconds(300)); if model.online { try await model.loadChats(search: search, archived: archived) } } catch {} }
            .refreshable { do { if model.online { try await model.loadChats(search: search, archived: archived) } else { model.startConnection() } } catch { model.error = PocketModel.friendly(error) } }
            .onChange(of: archived) { _, value in model.run("filter") { try await model.loadChats(search: search, archived: value) } }
            .sheet(isPresented: $pairing) { NavigationStack { PairingView() } }
            .navigationDestination(isPresented: $creation) { CreateConversationView() }
            .navigationDestination(isPresented: Binding(get: { model.selected != nil }, set: { if !$0 { Task { await model.closeChat() } } })) {
                ConversationView().id(model.selected?.id)
            }
    }
    private func projectChip(_ value: String, title: String) -> some View {
        Button { withAnimation(motion.animation(PocketMotion.follow)) { project = value } } label: {
            Text(title).font(PFont.labelSmall).foregroundStyle(project == value ? PColor.ink : PColor.muted)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background { if project == value { Capsule().fill(PColor.fillStrong).matchedGeometryEffect(id: "project", in: projectPill) } }
        }.buttonStyle(.plain)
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
        PocketForm {
            PSection("运行端") {
                ForEach(available) { item in Button { runtime = item.id } label: { HStack { PRow(title: item.label, subtitle: item.id, icon: "desktopcomputer", chevron: false); if runtime == item.id { Image(pocket: "checkmark").padding(.trailing, 16) } } } }
                if available.isEmpty {
                    Text("电脑尚未启动运行端。").padding()
                    Picker("会话方式", selection: $mode) { if !model.capabilities.contains("runtime.desktop.unavailable") { Text("跟随桌面").tag("desktop") }; Text("独立 CLI").tag("cli") }
                    Button("启动运行端") { model.run("runtime-ensure") {
                        _ = try await model.mutate(WireAction("runtime/ensure", ["source": .string(mode)]), scope: "global")
                        let reply = try await model.read("runtimes/list"); model.runtimes = reply["data"].array.map(Runtime.init)
                    } }.buttonStyle(PocketButtonStyle()).padding().disabled(!model.capabilities.contains("runtime/ensure"))
                }
            }
            PSection("项目与目录") {
                TextField("电脑上的工作目录（可选）", text: $cwd).textInputAutocapitalization(.never).autocorrectionDisabled()
                if let target, ProjectCreation.canRegister(target) {
                    Toggle("登记为项目", isOn: $register)
                    if register, project == nil, target.supports("fs/createDirectory") {
                        Toggle("同时创建这个目录", isOn: $makeDirectory)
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
        }.pocketNavigation(title: "新对话")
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
