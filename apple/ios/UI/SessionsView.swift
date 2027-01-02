import SwiftUI
import PocketCore

struct SessionsView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var search = ""
    @State private var archived = false
    @State private var project: SessionsProject?
    @State private var agentFilter: String?
    @State private var importingHistory: String?
    @State private var pairing = false
    @State private var creation = false
    @State private var opening: String?
    @State private var searching = false
    @State private var projectsOpen = false
    @State private var projectSearch = ""
    @State private var collapsed = Set<String>()
    @State private var actionChat: Chat?
    @State private var directoryLoading = false
    @State private var directoryFailure: String?
    @StateObject private var contentSearch = ContentSearchModel()
    @StateObject private var jumpStore = ConversationJumpStore()
    private var motion = PocketMotionPolicy()
    @Namespace private var projectPill
    @Namespace private var scopeUnderline

    /// The members' own conversations are read in the one they are members of, and are not listed.
    private var listed: [Chat] { model.listedChats() }
    /// The agents the listed conversations are with, Codex first, then the most used: what the header filters by.
    private var agents: [String] {
        var counts: [String: Int] = [:]
        for chat in listed { counts[chat.agent, default: 0] += 1 }
        return counts.keys.sorted { left, right in
            let leftCodex = left == CodingAgents.codex, rightCodex = right == CodingAgents.codex
            if leftCodex != rightCodex { return leftCodex }
            if counts[left] != counts[right] { return (counts[left] ?? 0) > (counts[right] ?? 0) }
            return left < right
        }
    }
    private var activeAgent: String? { agentFilter.flatMap { agents.contains($0) ? $0 : nil } }
    private var byAgent: [Chat] { activeAgent.map { chosen in listed.filter { $0.agent == chosen } } ?? listed }
    private var shown: [Chat] { SessionsPresentation.filtered(byAgent, computer: model.computer?.id, project: project, search: search, archived: archived) }
    private var projects: [SessionsProject] { SessionsPresentation.projects(byAgent, computer: model.computer?.id, selected: project) }
    /// The team of the conversation a row names, where it has one.
    private func teamOf(_ chat: Chat) -> TeamRoom? {
        guard model.computer?.id == chat.key.computer else { return nil }
        return model.teamRooms.first { $0.leadStore == chat.key.store && $0.leadThread == chat.key.thread }
    }
    private var pending: Set<String> {
        Set(model.chats.filter { chat in model.approvals.contains { !$0.deliveryPending && $0.runtimeID == chat.runtimeID && $0.threadID == chat.key.thread } }.map(\.id))
    }
    private var groups: [SessionsGroup] { SessionsPresentation.groups(shown, project: project, search: search, archived: archived, pinned: model.pinned, pending: pending) }
    private var canCreate: Bool { model.online && (model.capabilities.contains("runtime/ensure") || model.runtimes.contains { $0.online && $0.role != "managedHost" && $0.supports("thread/start") }) }
    /// What was said in conversations: the computer's answer for the words in the field, under this page's filters.
    private var contentRows: [ContentMatch] {
        let matches = homeContentMatches(contentSearch.state, search: search, archived: archived, computerID: model.computer?.id ?? "", project: project)
        return activeAgent.map { chosen in matches.filter { $0.agent == chosen } } ?? matches
    }
    private var contentShown: Bool {
        guard let query = ContentSearch.query(search) else { return false }
        return contentSearch.state.query == query && contentSearch.state.archived == archived
    }
    private var contentLoading: Bool { contentShown && contentSearch.state.loading }

    var body: some View {
        VStack(spacing: 0) {
            if model.computer == nil { welcome }
            else {
                projectFilters
                libraryHeader
                if searching {
                    searchField.padding(.horizontal, 20).padding(.bottom, 8)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else if !search.isEmpty {
                    Button("搜索：" + search) { withAnimation(motion.animation(PocketMotion.unfold)) { searching = true } }
                        .font(PFont.labelSmall).padding(.horizontal, 14).padding(.vertical, 7)
                        .background(PColor.fillStrong, in: Capsule()).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20).padding(.bottom, 4)
                }
                directory
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).pocketScreen()
            .pocketHeader(back: false) {
                PocketAnchoredMenu(title: "选择电脑", identifier: "home-host", actions: hostActions) {
                    HStack(spacing: 8) {
                        Text("Codex").font(PFont.titleLarge).foregroundStyle(PColor.ink)
                        Circle().fill(model.online ? PColor.connection : PColor.inkFaint).frame(width: 6, height: 6).frame(width: 26, height: 18)
                        Text(model.computer?.name ?? "选择电脑").font(PFont.bodySmall).foregroundStyle(PColor.muted).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        PocketGlyph(icon: "ExpandMore", size: 14).foregroundStyle(PColor.muted)
                    }.padding(.leading, 16).padding(.trailing, 12).frame(minHeight: 48).pocketGlass(in: Capsule(), clear: true)
                }.accessibilityIdentifier("home-host")
            } trailing: {
                PocketIconButton(icon: searching ? "Close" : "Search", label: searching ? "收起搜索" : "搜索对话") {
                    withAnimation(motion.animation(PocketMotion.unfold)) { searching.toggle() }
                }.accessibilityIdentifier("home-header-search")
                PocketIconButton(icon: "Edit", label: "新对话", solid: true) { creation = true }
                    .disabled(!canCreate).accessibilityIdentifier("home-new-chat")
                    .pocketMorphSource("new-chat", radius: 24)
            }
            .task(id: DirectoryRequest(search: search, archived: archived, computer: model.computer?.id, online: model.online)) {
                directoryFailure = nil
                #if DEBUG
                if model.testFixture { directoryLoading = false; return }
                #endif
                guard model.online else { directoryLoading = false; return }
                directoryLoading = true
                do {
                    try await Task.sleep(for: .milliseconds(350))
                    try await model.loadChats(search: search, archived: archived)
                    try Task.checkCancellation(); directoryLoading = false
                } catch is CancellationError { }
                catch { if !Task.isCancelled { directoryLoading = false; directoryFailure = PocketModel.friendly(error) } }
            }
            .task(id: ContentRequest(search: search, archived: archived, computer: model.computer?.id, online: model.online, capability: model.capabilities.contains(ContentSearch.capability))) {
                contentSearch.search(text: search, archived: archived, model: model)
            }
            .onChange(of: model.computer?.id) { _, _ in project = nil; collapsed = []; agentFilter = nil }
            .navigationDestination(isPresented: $pairing) { PairingView() }
            .pocketSheet(isPresented: $projectsOpen) { NavigationStack { projectPicker } }
            .pocketSheet(item: $actionChat) { chat in NavigationStack { chatActions(chat) } }
            .pocketSheet(isPresented: Binding(get: { importingHistory != nil }, set: { if !$0 { importingHistory = nil } }), fraction: 0.92) {
                NavigationStack { HistoryImportView(initialAgent: importingHistory ?? CodingAgents.codex) }
            }
            .navigationDestination(isPresented: $creation) { CreateConversationView() }
            .navigationDestination(isPresented: Binding(get: { model.selected != nil }, set: { if !$0 { Task { await model.closeChat() } } })) {
                ConversationView().id(model.selected?.id).environmentObject(jumpStore)
            }
    }

    private var hostActions: [PocketMenuAction] {
        model.computers.map { computer in
            PocketMenuAction(computer.name, icon: computer.id == model.computer?.id ? "Check" : "Computer") {
                model.run("switch-computer") { try await model.chooseComputer(computer) }
            }
        } + [PocketMenuAction("连接另一台电脑", icon: "Add") { pairing = true }]
    }

    private var directory: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let failure = directoryFailure {
                    HStack(spacing: 10) {
                        PocketGlyph(icon: "ErrorOutline", size: 18)
                        Text(failure).font(PFont.bodySmall).frame(maxWidth: .infinity, alignment: .leading)
                        Button("重新读取") { refresh() }.font(PFont.labelSmall)
                    }.foregroundStyle(PColor.muted).padding(.horizontal, 20).padding(.vertical, 8)
                }
                if !archived && search.isEmpty {
                    Button { model.taskCenterOpen = true } label: { PRow(title: "任务中心", icon: "Checklist") }
                        .padding(.horizontal, 8).accessibilityIdentifier("home-task-center")
                }
                // With one agent's conversations shown, what it was asked without Pocket is a tap away.
                if let agent = activeAgent, agent != CodingAgents.codex, model.historyImport, !archived, search.isEmpty {
                    Button { importingHistory = agent } label: { PRow(title: "导入 \(model.agentName(agent)) 的历史会话", icon: "Download") }
                        .padding(.horizontal, 8).accessibilityIdentifier("home-import")
                }
                if shown.isEmpty && !directoryLoading && contentRows.isEmpty && !contentLoading { emptyDirectory }
                // Each lazy identity owns exactly one interactive row. A header
                // and its nested chat buttons must not share a lazy item's frame.
                ForEach(SessionsPresentation.directoryRows(groups, collapsed: collapsed)) { row in
                    switch row {
                    case .group(let group): groupHeader(group)
                    case .chat(let chat): chatRow(chat)
                    }
                }
                if !model.nextChats.isNull, model.online {
                    Button("更多对话") { model.run("more-chats") { try await model.loadChats(more: true) } }
                        .buttonStyle(PocketButtonStyle()).disabled(model.busy.contains("more-chats"))
                        .frame(maxWidth: .infinity).padding(.horizontal, 20).padding(.vertical, 16)
                }
                // Under the conversations whose titles match: those in which something said does.
                if contentShown && (!contentRows.isEmpty || contentLoading || contentSearch.state.more) {
                    HomeContentHeader(count: contentRows.count, loading: contentLoading)
                    ForEach(contentRows, id: \.key.encoded) { match in
                        ContentHomeRow(match: match) { hit in openContentMatch(match, hit: hit) }
                    }
                    if contentSearch.state.more {
                        HomeContentMore(truncated: contentSearch.state.truncated, loading: contentLoading) { contentSearch.more(model: model) }
                    }
                }
            }.padding(.top, 2).padding(.bottom, 24).frame(maxWidth: .infinity, alignment: .leading)
        }.accessibilityIdentifier("chats-home").scrollDismissesKeyboard(.interactively)
            .refreshable {
                do { if model.online { try await model.loadChats(search: search, archived: archived) } else { model.startConnection() } }
                catch { directoryFailure = PocketModel.friendly(error) }
            }
    }
    private var projectFilters: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    projectChip(nil, title: "全部项目")
                    ForEach(projects) { value in projectChip(value, title: value.title) }
                }.padding(.leading, 20).padding(.trailing, 6)
            }
            Button { projectSearch = ""; projectsOpen = true } label: {
                PocketGlyph(icon: "FolderOpen").foregroundStyle(PColor.muted).frame(width: 48, height: 48)
            }.accessibilityLabel("选择项目").accessibilityIdentifier("home-project-filter")
        }.padding(.trailing, 8).padding(.top, 4).accessibilityIdentifier("home-project-chips")
    }
    private func projectChip(_ value: SessionsProject?, title: String) -> some View {
        Button { withAnimation(motion.animation(PocketMotion.morph)) { project = value } } label: {
            Text(title).font(project == value ? PFont.label.weight(.semibold) : PFont.label)
                .foregroundStyle(project == value ? PColor.ink : PColor.muted).lineLimit(1)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background { if project == value { Capsule().fill(PColor.fillStrong).matchedGeometryEffect(id: "project", in: projectPill) } }
                .frame(minWidth: 56, maxWidth: 168, minHeight: 44)
        }.buttonStyle(.plain).accessibilityAddTraits(project == value ? [.isSelected] : [])
            .accessibilityLabel(value.map { $0.title + "，" + $0.path } ?? title)
    }
    private var libraryHeader: some View {
        HStack(spacing: 10) {
            scopeTab(false, title: "最近聊天")
            scopeTab(true, title: "已归档")
            if agents.count > 1 { agentFilterRow }
            Spacer(minLength: 8)
            Text("\(shown.count) 个").font(PFont.labelSmall).foregroundStyle(PColor.muted.opacity(0.7))
        }.padding(.horizontal, 20)
    }
    /// One circle per agent the conversations are with: choosing one shows only its conversations, and what it was
    /// asked without Pocket is a tap away in the directory.
    private var agentFilterRow: some View {
        HStack(spacing: 0) {
            ForEach(agents, id: \.self) { id in
                let selected = activeAgent == id
                Button { withAnimation(motion.animation(PocketMotion.state)) { agentFilter = selected ? nil : id } } label: {
                    AgentWell(agent: id, selected: selected, size: 30).frame(width: 40, height: 40).contentShape(Circle())
                }.buttonStyle(PocketRowButtonStyle())
                    .accessibilityLabel("只看 \(model.agentName(id)) 的对话")
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .accessibilityIdentifier("home-agent:\(id)")
            }
        }.accessibilityIdentifier("home-agent-filter")
    }
    private func scopeTab(_ value: Bool, title: String) -> some View {
        Button { withAnimation(motion.animation(PocketMotion.state)) { archived = value } } label: {
            Text(title).font(PFont.label).foregroundStyle(archived == value ? PColor.ink : PColor.muted)
                .padding(.horizontal, 2).frame(minWidth: 64, minHeight: 48)
                .overlay(alignment: .bottom) {
                    if archived == value { Capsule().fill(PColor.ink).frame(width: 26, height: 2).matchedGeometryEffect(id: "scope", in: scopeUnderline) }
                }
        }.buttonStyle(.plain).accessibilityAddTraits(archived == value ? [.isSelected] : [])
            .accessibilityIdentifier(value ? "home-filter-archive" : "home-filter-all")
    }
    private var searchField: some View {
        HStack(spacing: 10) {
            PocketGlyph(icon: "Search").foregroundStyle(PColor.muted)
            TextField("搜索对话", text: $search).pocketTextField(bare: true).submitLabel(.search)
            if !search.isEmpty {
                Button { search = "" } label: { PocketGlyph(icon: "Close").frame(width: 48, height: 48) }.accessibilityLabel("清空搜索")
            }
        }.padding(.leading, 14).padding(.trailing, 4).frame(minHeight: 48)
            .background(PColor.sunken.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(PColor.line.opacity(0.25), lineWidth: 0.7))
    }
    private func groupHeader(_ group: SessionsGroup) -> some View {
        let expanded = !collapsed.contains(group.id)
        return Button {
            withAnimation(motion.animation(PocketMotion.unfold)) {
                if expanded { collapsed.insert(group.id) } else { collapsed.remove(group.id) }
            }
        } label: {
            HStack(spacing: 8) {
                if group.path != nil { PocketGlyph(icon: "Folder", size: 15) }
                Text(group.title).font(PFont.label.weight(.semibold)).lineLimit(1)
                Text("\(group.chats.count)").font(PFont.labelSmall).opacity(0.7)
                Spacer(minLength: 0)
                PocketGlyph(icon: "ChevronRight", size: 14).rotationEffect(.degrees(expanded ? 90 : 0))
            }.foregroundStyle(PColor.muted).padding(.horizontal, 12).padding(.top, 6).frame(minHeight: 44)
                .contentShape(Rectangle())
        }.buttonStyle(PocketRowButtonStyle()).padding(.horizontal, 10)
            .accessibilityAddTraits(.isHeader).accessibilityValue(expanded ? "已展开，\(group.chats.count) 个会话" : "已收起，\(group.chats.count) 个会话")
            .accessibilityIdentifier("home-group-" + group.id)
    }
    private func chatRow(_ chat: Chat) -> some View {
        let status = SessionsPresentation.status(chat, pending: pending)
        let preview = SessionsPresentation.preview(chat.preview)
        // Another agent's conversation carries its agent's mark, at work while the conversation is; it says so in the spinner's stead.
        let agent = model.agentMark(chat)
        let marked = agent != nil && agentHasMark(chat.agent)
        let team = teamOf(chat)
        let state = status == "inProgress" ? "运行中" : status == "pending" ? "等待确认" : status == "failed" ? "没能完成" : ""
        // Members at work while the conversation itself rests are said where its own state would be.
        let members = team.flatMap { teamHomeState($0) }
        let line = [state.isEmpty ? (members ?? "") : state, preview].filter { !$0.isEmpty }.joined(separator: " · ")
        let title = chat.title.shownTitle
        let shownTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名对话" : title
        return Button {
            opening = chat.id
            model.run("open-chat") { defer { opening = nil }; try await model.open(chat) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if (status != "idle" || model.pinned.contains(chat.id)) && !(marked && status == "inProgress") {
                        PocketGlyph(icon: status == "inProgress" ? "PlayCircle" : status == "pending" ? "PendingActions" : status == "failed" ? "ErrorOutline" : "PushPin", size: 15, working: status == "inProgress")
                            .foregroundStyle(status == "failed" ? PColor.danger : status == "pending" ? PColor.accent : PColor.muted)
                    }
                    // Another agent's runtime says "cli" too, and its conversation is not Codex CLI's: it carries its agent's mark instead.
                    if let agent {
                        AgentTag(agent: chat.agent, name: agent, working: status == "inProgress")
                            .accessibilityIdentifier("home-agent-" + chat.id)
                    } else if chat.raw["source"].string == "cli" { PocketGlyph(icon: "CliOrigin", size: 14).foregroundStyle(PColor.muted.opacity(0.65)) }
                    Text(shownTitle).font(PFont.body.weight(.medium)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    if let team { TeamHomeMark(room: team).accessibilityIdentifier("home-team-" + chat.id) }
                    if opening == chat.id { QuietWorking() }
                    if let time = SessionsPresentation.relativeTime(SessionsPresentation.updated(chat)) { Text(time).font(PFont.labelSmall).foregroundStyle(PColor.muted).lineLimit(1) }
                }
                if !line.isEmpty { Text(line).font(PFont.body).foregroundStyle(status == "failed" ? PColor.danger : PColor.muted).lineLimit(1) }
            }.padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(PocketRowButtonStyle()).pocketMorphSource("chat:" + chat.id, radius: 16)
            .contentShape(RoundedRectangle(cornerRadius: 16)).padding(.horizontal, 10)
            .accessibilityIdentifier("home-chat-" + chat.id)
            .onLongPressGesture { actionChat = chat }
            .accessibilityAction(named: "聊天操作") { actionChat = chat }
    }
    private var emptyDirectory: some View {
        let filtered = !search.isEmpty || project != nil
        return VStack(spacing: 12) {
            PocketGlyph(icon: filtered ? "Search" : archived ? "Inventory2" : "ChatBubbleOutline", size: 24)
                .foregroundStyle(PColor.muted).frame(width: 52, height: 52)
                .background(PColor.sunken, in: RoundedRectangle(cornerRadius: 18))
            Text(filtered ? "没有找到匹配的对话。" : archived ? "还没有归档的聊天" : "你的对话会显示在这里。").pocketText(PType.title)
            Text(filtered ? "试试其他关键词，或清除项目筛选。" : !model.online ? "连接电脑后，已有的对话会出现在这里。" : archived ? "归档后的对话会保留在这里，随时可以移回。" : "从一个问题开始，或继续电脑上的工作。")
                .font(PFont.body).foregroundStyle(PColor.muted).fixedSize(horizontal: false, vertical: true)
            if filtered { Button("清除筛选") { search = ""; project = nil }.buttonStyle(PocketButtonStyle()) }
            else if archived { Button("最近聊天") { archived = false }.buttonStyle(PocketButtonStyle()) }
            else if canCreate { Button("新对话") { creation = true }.buttonStyle(PocketButtonStyle(primary: true)) }
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.horizontal, 28).padding(.vertical, 40)
    }
    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PocketMark(size: 72).padding(.top, 30)
                PocketEmpty(icon: "PhoneAndroid", title: "把电脑上的事，带在身边", detail: "接着聊、看进展，或把一个念头交给助理。连接你的 Windows、Mac 或 Linux SSH 主机就能开始。")
                Button("连接电脑") { pairing = true }.buttonStyle(PocketButtonStyle(primary: true)).accessibilityIdentifier("pair-computer")
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private var projectPicker: some View {
        PocketForm {
            TextField("搜索项目名称或路径", text: $projectSearch).pocketTextField()
            PSection {
                Button { project = nil; projectsOpen = false } label: { PRow(title: "全部项目", icon: project == nil ? "Check" : "FolderOpen", chevron: false) }
                ForEach(projects.filter { projectSearch.isEmpty || $0.path.localizedCaseInsensitiveContains(projectSearch) || $0.title.localizedCaseInsensitiveContains(projectSearch) }) { value in
                    Button { withAnimation(motion.animation(PocketMotion.morph)) { project = value }; projectsOpen = false } label: {
                        PRow(title: value.title, subtitle: value.path, icon: value == project ? "Check" : "Folder", chevron: false)
                    }
                }
            }
        }.pocketNavigation(title: "项目")
    }
    private func chatActions(_ chat: Chat) -> some View {
        PocketForm {
            PSection("聊天操作") {
                Button { actionChat = nil; model.run { try await model.togglePin(chat) } } label: {
                    PRow(title: model.pinned.contains(chat.id) ? "取消置顶" : "置顶", subtitle: model.pinned.contains(chat.id) ? "恢复到最近聊天排序" : "在这台手机上优先显示", icon: "PushPin", chevron: false)
                }
                Button { actionChat = nil; model.run { try await archiveFromDirectory(chat) } } label: {
                    PRow(title: chat.archived ? "取消归档" : "归档", subtitle: chat.archived ? "移回最近聊天，保留对话内容" : "移到已归档，对话内容仍会保留", icon: "Inventory2", chevron: false)
                }.disabled(!model.online || !model.runtimes.contains { $0.id == chat.runtimeID && $0.supports(chat.archived ? "thread/unarchive" : "thread/archive") })
            }
        }.pocketNavigation(title: chat.title, subtitle: chat.cwd)
    }
    /// Opens the conversation a content match names and holds the message found in it for the page to jump to.
    private func openContentMatch(_ match: ContentMatch, hit: ContentHit?) {
        guard match.key.computer == model.computer?.id else { return }
        let title = match.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let chat = model.chats.first { $0.id == match.key.encoded } ?? Chat(key: match.key, runtimeID: match.runtimeID, raw: [
            "id": .string(match.key.thread), "configStoreId": .string(match.key.store), "runtimeId": .string(match.runtimeID),
            "name": .string(title.isEmpty ? "新对话" : title), "cwd": .string(match.cwd), "updatedAt": .integer(match.updatedAt),
            "archived": .bool(match.archived), "source": .string(match.source)
        ])
        let query = contentSearch.state.query
        if let hit, !query.isEmpty {
            jumpStore.request(key: match.key, role: hit.role, query: query, turnID: hit.turnID, itemID: hit.itemID)
        }
        opening = chat.id
        model.run("open-chat") { defer { opening = nil }; try await model.open(chat) }
    }
    private func refresh() { model.run("directory") { do { try await model.loadChats(search: search, archived: archived); directoryFailure = nil } catch { directoryFailure = PocketModel.friendly(error) } } }
    @MainActor private func archiveFromDirectory(_ chat: Chat) async throws {
        let generation = model.generation
        guard model.online, chat.key.computer == model.computer?.id,
              !model.outbox.contains(where: { $0.state.unresolved && ($0.scope == chat.id || $0.scope == "global") }) else { throw PocketError.staleConnection }
        var owner = chat
        if model.capabilities.contains("thread/access/read") {
            let proof = try await model.read("thread/access/read", ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread)])
            guard proof["threadId"].string == chat.key.thread, proof["phase"].string == "ready", proof["canSend"].bool,
                  let runtime = model.runtimes.first(where: { $0.id == proof["ownerRuntimeId"].string && $0.storeID == chat.key.store && $0.online && $0.source == proof["mode"].string }) else {
                throw PocketError.unavailable("请在电脑上打开并确认这段会话后再归档。")
            }
            owner.runtimeID = runtime.id
        } else if chat.conflict { throw PocketError.unavailable("请先在电脑上确认这段会话。") }
        guard model.generation == generation, model.computer?.id == chat.key.computer,
              model.runtimes.contains(where: { $0.id == owner.runtimeID && $0.storeID == chat.key.store && $0.online }) else { throw PocketError.staleConnection }
        _ = try await model.mutate(Payloads.native(runtime: owner.runtimeID, method: chat.archived ? "thread/unarchive" : "thread/archive", params: ["threadId": .string(chat.key.thread)]), scope: chat.id)
        if model.computer?.id == chat.key.computer { try await model.loadChats(search: search, archived: archived) }
    }
    private struct DirectoryRequest: Equatable { let search: String; let archived: Bool; let computer: String?; let online: Bool }
    private struct ContentRequest: Equatable { let search: String; let archived: Bool; let computer: String?; let online: Bool; let capability: Bool }
}
