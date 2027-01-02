import SwiftUI
import PocketCore

/// ProjectCreation.kt: directory first, optional runtime controls in the same outlined group.
struct CreateConversationView: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    @State private var runtime = ""
    @State private var cwd = ""
    @State private var newPath = ""
    @State private var project: String?
    @State private var projects: [JSON] = []
    @State private var mode = "desktop"
    @State private var choseRuntime = false
    @State private var register = false
    @State private var directoryKind = 0
    @State private var advanced = false
    @State private var editingPath = false
    @State private var pickingProject = false
    @State private var query = ""
    @State private var chosenAgent = CodingAgents.codex
    @State private var moreAgents = false
    @State private var importingHistory = false
    private let onCreated: ((Chat) async throws -> Void)?
    private var motion = PocketMotionPolicy()
    init(initialDirectory: String = "", onCreated: ((Chat) async throws -> Void)? = nil) {
        _cwd = State(initialValue: initialDirectory)
        self.onCreated = onCreated
    }
    private var makeDirectory: Bool { directoryKind == 1 && codex }
    /// Who takes the new conversation: Codex, or another agent this computer has. Only a computer's helper hosts them.
    private var offeredAgents: [AgentInfo] { model.agents.filter { $0.installed && $0.reason != "adapter_missing" } }
    private var otherAgents: [AgentInfo] { model.agents.filter { !($0.installed && $0.reason != "adapter_missing") } }
    /// The agent that takes the new conversation; nil where the computer still has the one remembered as Codex's.
    private var agent: AgentInfo? { offeredAgents.first { $0.id == chosenAgent } }
    private var codex: Bool { agent == nil }
    private var canSubmit: Bool {
        if creating || !model.online { return false }
        if codex { return target != nil && !((register || makeDirectory) && path.isEmpty) && !(makeDirectory && !canMakeDirectory) }
        // Another agent works in a directory the computer already has.
        return !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var available: [Runtime] { model.runtimes.filter { $0.online && $0.role != "managedHost" && $0.supports("thread/start") } }
    var target: Runtime? { available.first { $0.id == runtime } }
    private var creating: Bool { model.busy.contains("create-chat") || model.busy.contains("runtime-ensure") }
    private var path: String { makeDirectory ? newPath : cwd }
    private var canMakeDirectory: Bool { target.map { ProjectCreation.canRegister($0) && $0.supports("fs/createDirectory") } ?? false }
    private var recentPaths: [String] {
        var seen = Set<String>()
        return (SessionsPresentation.ordered(model.chats.filter { $0.key.computer == model.computer?.id }).map(\.cwd) + projects.flatMap { $0["roots"].array.map { $0["path"].string } })
            .filter { !$0.isEmpty && seen.insert(ProjectCreation.pathKey($0)).inserted }
    }
    var body: some View {
        PocketForm {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    PocketGlyph(icon: "Computer", size: 17).foregroundStyle(PColor.muted)
                    Text(model.computer?.name ?? "当前电脑").font(PFont.labelSmall).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    if model.connectingSince != nil && !model.online { QuietWorking() }
                    else { Circle().fill(model.online ? PColor.positive : PColor.inkFaint).frame(width: 6, height: 6) }
                    Text(model.online ? "已连接" : model.connectingSince == nil ? "离线" : "连接中").font(PFont.labelSmall).foregroundStyle(PColor.muted)
                }.padding(.horizontal, 16).frame(height: 48).background(PColor.sunken, in: Capsule())
                // What is Codex's alone folds away under another agent, and opens again with Codex.
                if codex {
                    PocketSlideRow(selection: $directoryKind, count: 2, height: 48, radius: 24, tint: PColor.surface) { index, selected in
                        PocketLabel(index == 0 ? "已有目录" : "新建目录", icon: index == 0 ? "FolderOpen" : "Add")
                            .font(PFont.label).foregroundStyle(selected ? PColor.ink : PColor.muted)
                    }.padding(4).background(PColor.sunken, in: Capsule())
                }
            }
            if model.hostsAgents { agentSection }
            // What the agent was asked in its own command line can be brought in and gone on with here.
            if let agent, model.historyImport {
                PSection {
                    Button { importingHistory = true } label: {
                        HStack(spacing: 12) {
                            PocketGlyph(icon: "Download", size: 19)
                            Text("导入 \(agent.name) 的历史会话").font(PFont.body).frame(maxWidth: .infinity, alignment: .leading)
                            PocketGlyph(icon: "ChevronRight", size: 17).foregroundStyle(PColor.muted)
                        }.padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 50)
                    }.accessibilityIdentifier("creation-import")
                }
            }
            if makeDirectory {
                VStack(alignment: .leading, spacing: 12) {
                    pathField("新项目保存到", text: $newPath, hint: "输入完整路径")
                    Text("创建时会在「\(model.computer?.name ?? "当前电脑")」上生成目录。")
                        .font(PFont.bodySmall).foregroundStyle(PColor.muted).padding(.horizontal, 4)
                    PSection {
                        creationChoice(title: newPath.isEmpty ? "你的新项目" : SessionsPresentation.pathName(newPath),
                                       subtitle: "\(model.computer?.name ?? "当前电脑") · 创建后开始新对话", selected: true, action: {})
                    }
                    if !canMakeDirectory { Text("当前运行端不支持创建项目目录。").font(PFont.bodySmall).foregroundStyle(PColor.muted) }
                }.transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            } else {
                PSection("工作目录") {
                    Button { pickingProject = true } label: {
                        HStack(spacing: 12) {
                            folderBadge(selected: true)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(cwd.isEmpty ? (codex ? "默认目录" : "选择目录") : SessionsPresentation.pathName(cwd)).font(PFont.body).lineLimit(1)
                                Text(cwd.isEmpty ? (codex ? "也可以从最近项目中选择" : "电脑上已有的项目目录") : cwd).font(PFont.caption).foregroundStyle(PColor.muted).lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            PocketGlyph(icon: "ChevronRight", size: 18).foregroundStyle(PColor.muted)
                        }.padding(.horizontal, 10).padding(.vertical, 8).frame(minHeight: 60)
                    }.accessibilityIdentifier("project-picker-open").pocketMorphSource("creation-projects", radius: 16)
                    if !recentPaths.isEmpty {
                        divider
                        HStack(spacing: 0) {
                            Button { pickingProject = true } label: { PocketLabel("所有项目", icon: "Search").font(PFont.labelSmall).frame(maxWidth: .infinity, minHeight: 48) }
                            Button { withAnimation(motion.animation(PocketMotion.unfold)) { editingPath.toggle() } } label: { PocketLabel(editingPath ? "收起路径" : "输入路径", icon: "Edit").font(PFont.labelSmall).frame(maxWidth: .infinity, minHeight: 48) }
                                .accessibilityIdentifier("project-manual")
                        }
                    }
                }
                if editingPath || recentPaths.isEmpty { pathField("目录路径", text: $cwd, hint: codex ? "留空使用默认目录" : "电脑上已有目录的完整路径") }
                else {
                    PSection("最近使用") {
                        ForEach(Array(recentPaths.prefix(3)), id: \.self) { value in
                            creationChoice(title: SessionsPresentation.pathName(value), subtitle: value, selected: ProjectCreation.pathKey(cwd) == ProjectCreation.pathKey(value)) { selectPath(value) }
                        }
                    }
                }
            }
            // Desktop or CLI, and which of Codex's runtimes: none of it is asked of another agent.
            if codex {
            PSection {
                Button { withAnimation(motion.animation(PocketMotion.unfold)) { advanced.toggle() } } label: {
                    HStack(spacing: 12) {
                        PocketGlyph(icon: "Tune", size: 19)
                        Text(advanced ? "收起高级选项" : "高级选项").font(PFont.body).frame(maxWidth: .infinity, alignment: .leading)
                        Text(target?.label ?? (mode == "desktop" ? "跟随桌面" : "独立 CLI")).font(PFont.caption).foregroundStyle(PColor.muted)
                        PocketGlyph(icon: "ExpandMore", size: 17).rotationEffect(.degrees(advanced ? 180 : 0)).foregroundStyle(PColor.muted)
                    }.padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 50)
                }.accessibilityIdentifier("project-advanced")
                if advanced {
                    divider
                    ForEach(available) { item in
                        Button { choseRuntime = true; runtime = item.id; mode = item.source } label: { PRow(title: item.label, subtitle: item.raw["version"].optionalString, icon: runtime == item.id ? "CheckCircle" : "RadioButtonUnchecked", chevron: false) }
                    }
                    if available.isEmpty {
                        HStack(spacing: 8) {
                            if !model.capabilities.contains("runtime.desktop.unavailable") { Button("跟随桌面") { choseRuntime = true; mode = "desktop" }.buttonStyle(PocketButtonStyle(primary: mode == "desktop")) }
                            Button("独立 CLI") { choseRuntime = true; mode = "cli" }.buttonStyle(PocketButtonStyle(primary: mode == "cli"))
                        }.padding(6)
                        Button("启动运行端") { prepareRuntime() }.buttonStyle(PocketButtonStyle()).padding(12).disabled(!model.capabilities.contains("runtime/ensure"))
                    }
                    if let target, ProjectCreation.canRegister(target), !makeDirectory { Toggle("登记为项目", isOn: $register) }
                }
            }
            }
        }.disabled(creating).accessibilityIdentifier("project-creation")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button { create() } label: {
                    HStack(spacing: 12) {
                        Text(creating ? "正在创建…" : makeDirectory ? "创建项目并开始" : "开始对话").frame(maxWidth: .infinity, alignment: .leading)
                        if creating { QuietWorking() } else { PocketGlyph(icon: "ArrowForward") }
                    }.frame(minHeight: 30)
                }.buttonStyle(PocketButtonStyle(primary: true))
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("project-submit").padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 16)
            }
            .pocketNavigation(title: "新建对话")
            .navigationDestination(isPresented: $pickingProject) { projectPicker }
            .pocketSheet(isPresented: $importingHistory, fraction: 0.92) { NavigationStack { HistoryImportView(initialAgent: chosenAgent) } }
            .animation(motion.animation(PocketMotion.unfold), value: directoryKind)
            .task(id: model.computer?.id) {
                let computer = model.computer?.id
                mode = SessionMode.initial(preferred: .desktop, capabilities: model.capabilities, runtimes: model.runtimes).rawValue
                runtime = available.first(where: { $0.source == mode })?.id ?? ""
                do {
                    let initial = try await model.initialCreationSessionMode()
                    guard !Task.isCancelled, model.computer?.id == computer, !choseRuntime else { return }
                    mode = initial.rawValue; runtime = available.first(where: { $0.source == mode })?.id ?? ""
                } catch is CancellationError {} catch PocketError.staleConnection {} catch { model.error = PocketModel.friendly(error) }
            }
            .task(id: model.hostsAgents) {
                if model.hostsAgents { await model.refreshAgents() }
            }
            .task(id: runtime) {
                projects = []; project = nil; register = false
                let requested = runtime
                if codex, let target, target.supports("project/list"), target.field("projectId", method: "thread/start") {
                    do { let loaded = try await model.projects(runtime: target); if runtime == requested, !Task.isCancelled { projects = loaded; synchronizeProject() } }
                    catch is CancellationError {} catch { model.error = PocketModel.friendly(error) }
                }
            }
            .onChange(of: available.map(\.id)) { _, values in if !creating, !values.contains(runtime) { runtime = values.first ?? "" } }
            .onChange(of: cwd) { _, _ in synchronizeProject() }
    }
    private var divider: some View { Rectangle().fill(PColor.line.opacity(0.55)).frame(height: 1).padding(.horizontal, 10).padding(.vertical, 2) }
    private func pathField(_ label: String, text: Binding<String>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(PFont.label).padding(.horizontal, 4)
            HStack(spacing: 10) {
                PocketGlyph(icon: "FolderOpen", size: 18).foregroundStyle(PColor.muted)
                TextField(hint, text: text).textInputAutocapitalization(.never).autocorrectionDisabled().pocketTextField(bare: true)
            }.padding(15).frame(minHeight: 54).background(PColor.sunken, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(PColor.line.opacity(0.5), lineWidth: 1))
                .accessibilityIdentifier("project-path")
        }
    }
    private func folderBadge(selected: Bool) -> some View {
        PocketGlyph(icon: "FolderOpen", size: 19).foregroundStyle(selected ? PColor.accent : PColor.muted)
            .frame(width: 38, height: 38).background(selected ? PColor.accentSoft : PColor.sunken, in: Circle())
    }
    private func creationChoice(title: String, subtitle: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                folderBadge(selected: selected)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(PFont.body).lineLimit(1)
                    if let subtitle, !subtitle.isEmpty { Text(subtitle).font(PFont.caption).foregroundStyle(PColor.muted).lineLimit(1) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                PocketGlyph(icon: "Check", size: 18).foregroundStyle(PColor.accent).opacity(selected ? 1 : 0).scaleEffect(selected ? 1 : 0.5)
            }.padding(.horizontal, 10).padding(.vertical, 8).frame(minHeight: 56)
                .background(selected ? PColor.accentSoft.opacity(0.42) : Color.clear, in: RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(PocketRowButtonStyle()).accessibilityAddTraits(selected ? [.isSelected] : [])
    }
    private var projectPicker: some View {
        PocketForm {
            TextField("搜索名称或路径", text: $query).textInputAutocapitalization(.never).autocorrectionDisabled().pocketTextField().accessibilityIdentifier("project-search")
            if query.isEmpty && codex { creationChoice(title: "使用默认目录", subtitle: nil, selected: cwd.isEmpty) { selectPath(""); pickingProject = false } }
            let matches = recentPaths.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
            Text(query.isEmpty ? "最近项目 · \(recentPaths.count)" : "搜索结果 · \(matches.count)").font(PFont.labelSmall).foregroundStyle(PColor.muted).padding(.horizontal, 4)
            if matches.isEmpty { Text(query.isEmpty ? "暂无最近项目，可返回输入目录路径。" : "没有匹配的项目").foregroundStyle(PColor.muted).padding(10) }
            VStack(spacing: 2) {
                ForEach(matches, id: \.self) { value in
                    creationChoice(title: SessionsPresentation.pathName(value), subtitle: value, selected: ProjectCreation.pathKey(cwd) == ProjectCreation.pathKey(value)) { selectPath(value); pickingProject = false }
                }
            }
        }.pocketNavigation(title: "选择项目").accessibilityIdentifier("project-picker")
    }
    private func selectPath(_ value: String) { cwd = value; directoryKind = 0; editingPath = false; synchronizeProject() }
    private func synchronizeProject() { project = projects.first { ProjectCreation.contains($0, directory: cwd) }?["id"].optionalString }
    private func prepareRuntime() {
        model.run("runtime-ensure") {
            _ = try await model.mutate(WireAction("runtime/ensure", ["source": .string(mode)]), scope: "global")
            let reply = try await model.read("runtimes/list"); model.runtimes = reply["data"].array.map(Runtime.init)
            runtime = available.first(where: { $0.source == mode })?.id ?? available.first?.id ?? ""
        }
    }
    private var agentSection: some View {
        PSection("由谁来做") {
            VStack(spacing: 2) {
                agentRow(id: CodingAgents.codex, name: "Codex", note: nil, selected: codex) { chosenAgent = CodingAgents.codex }
                ForEach(offeredAgents) { info in
                    agentRow(id: info.id, name: info.name, note: creationAgentNote(info), selected: !codex && chosenAgent == info.id,
                             caution: agentCaution(info), running: info.online && info.reason == nil) { chosenAgent = info.id }
                }
            }
            if !otherAgents.isEmpty {
                divider
                Button { withAnimation(motion.animation(PocketMotion.unfold)) { moreAgents.toggle() } } label: {
                    HStack(spacing: 8) {
                        Text(moreAgents ? "收起" : "更多 Agent").font(PFont.labelSmall).foregroundStyle(PColor.muted).frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(otherAgents.count)").font(PFont.labelSmall).foregroundStyle(PColor.muted)
                        PocketGlyph(icon: "ExpandMore", size: 17).rotationEffect(.degrees(moreAgents ? 180 : 0)).foregroundStyle(PColor.muted)
                    }.padding(.horizontal, 12).padding(.vertical, 6).frame(minHeight: 44)
                }.accessibilityIdentifier("creation-agents-more")
                if moreAgents {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(otherAgents) { info in
                            HStack(spacing: 12) {
                                AgentMark(agent: info.id, size: 17, tint: PColor.inkMuted)
                                Text(info.name).font(PFont.body).foregroundStyle(PColor.muted).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                Text(creationAgentNote(info) ?? "").font(PFont.caption).foregroundStyle(PColor.muted).lineLimit(1)
                            }.padding(.horizontal, 12).frame(minHeight: 40)
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("creation-agent-other:\(info.id)")
                        }
                    }.padding(.bottom, 6).accessibilityIdentifier("creation-agents-others")
                }
            }
        }.accessibilityIdentifier("creation-agents")
    }
    /// One agent a conversation can be given to: its own mark in a well, its name, and what is worth saying of it just
    /// now. What stands in the way of one is in the caution colour, since the reader can do something about it.
    private func agentRow(id: String, name: String, note: String?, selected: Bool, caution: Bool = false, running: Bool = false,
                          action: @escaping () -> Void) -> some View {
        let own = AgentLooks.accent(id)
        let fill: Color = selected ? (own?.opacity(0.1) ?? PColor.accentSoft.opacity(0.42)) : Color.clear
        return Button(action: action) {
            HStack(spacing: 12) {
                AgentWell(agent: id, selected: selected, size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(PFont.body).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    if let note, !note.isEmpty {
                        HStack(spacing: 5) {
                            if running { Circle().fill(PColor.positive).frame(width: 6, height: 6) }
                            Text(note).font(PFont.caption).foregroundStyle(caution ? PColor.warning : PColor.muted).lineLimit(1)
                        }
                    }
                }
                PocketGlyph(icon: "Check", size: 18).foregroundStyle(own ?? PColor.accent).opacity(selected ? 1 : 0).scaleEffect(selected ? 1 : 0.5)
            }.padding(.horizontal, 10).padding(.vertical, 8).frame(minHeight: 60)
                .background(fill, in: RoundedRectangle(cornerRadius: 16))
                .opacity(creating ? 0.5 : 1)
        }.buttonStyle(PocketRowButtonStyle()).disabled(creating)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityIdentifier("creation-agent:\(id)")
    }
    private func create() {
        let directory = path, selectedProject = makeDirectory ? nil : project
        let priorChats = Set(model.chats.map(\.id)), computer = model.computer?.id
        // A conversation with another agent runs through Pocket on the computer, in a directory that already exists there.
        if let agent {
            choseRuntime = true
            model.run("create-chat") {
                try await model.createWithAgent(agent.id, cwd: directory)
                defer { dismiss() }
                if let onCreated {
                    guard let chat = model.selected, !priorChats.contains(chat.id), chat.key.computer == computer,
                          chat.agent == agent.id else { throw PocketError.staleConnection }
                    try await onCreated(chat)
                }
            }
            return
        }
        guard let target else { return }
        choseRuntime = true
        model.run("create-chat") {
            try await model.createChat(runtime: target, cwd: directory, project: selectedProject, register: makeDirectory || register, makeDirectory: makeDirectory)
            // The chat now exists. A staging failure must not leave a Create
            // button that would create it again; model.run still reports it.
            defer { dismiss() }
            if let onCreated {
                guard let chat = model.selected, !priorChats.contains(chat.id), chat.key.computer == computer,
                      chat.key.store == target.storeID, chat.runtimeID == target.id else { throw PocketError.staleConnection }
                try await onCreated(chat)
            }
        }
    }
}
