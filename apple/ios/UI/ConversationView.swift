import SwiftUI
import UniformTypeIdentifiers
import PocketCore

struct ConversationView: View {
    @EnvironmentObject private var model: PocketModel
    @EnvironmentObject private var jumps: ConversationJumpStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.pocketBackAction) private var backAction
    @State private var follow = true
    @State private var position = ScrollPosition(idType: String.self)
    @State private var readingScope: String?
    @State private var userScrolling = false
    @State private var transcriptScrolling = false
    @State private var scrollEvidence = ConversationScrollEvidence()
    @State private var menuOpen = false
    @State private var controls = false
    @State private var importing = false
    @State private var references = false
    @State private var referenceCatalog: ReferenceContext?
    @State private var rename = false
    @State private var name = ""
    @State private var goalEditor = false
    @State private var collabKind: String?
    @State private var teamSheet: String?
    @State private var shownLink: CollabLink?
    @State private var children = false
    @State private var workspace = false
    @State private var permissions = false
    @State private var modePanel = false
    @State private var showLoading = false
    @State private var expandedProcesses = Set<String>()
    @State private var folding = false
    @State private var foldRevision = 0
    @State private var projectedRows: [ConversationRow] = []
    @State private var projectedInput: ConversationProjectionInput?
    @State private var changeCards: [String: [TurnChangeSummary]] = [:]
    @State private var changeDetail: TimelineItem?
    @State private var terminalsOpen = false
    @StateObject private var transcriptMotion = ConversationMotionState()
    @StateObject private var find = ConversationFindState()
    @StateObject private var mark = TranscriptMark()
    @StateObject private var recap = ConversationRecapController()
    @State private var recapBegun = false
    @State private var notice: String?
    @State private var noticeTask: Task<Void, Never>?
    @State private var openedKey: ThreadKey?
    private var motion = PocketMotionPolicy()
    private var projectionInput: ConversationProjectionInput {
        let blocked = Set(model.approvals.filter { $0.runtimeID == model.selected?.runtimeID && $0.threadID == model.selected?.key.thread }.compactMap {
            $0.params["turnId"].optionalString ?? model.timeline.activeTurn
        })
        return ConversationProjectionInput(timeline: model.timeline, expanded: expandedProcesses, blocked: blocked)
    }
    private var rows: [ConversationRow] { transcriptMotion.landed ? projectedRows : [] }
    private var awaitingRows: Bool { !transcriptMotion.settled && (model.historyLoading || !model.timeline.items.isEmpty) }
    /// The team of the open conversation, where it has one.
    private var teamRoom: TeamRoom? { model.teamFor() }
    private var teamLead: String { model.selected.flatMap { model.agentMark($0) } ?? "Codex" }
    /// The rounds of several the reader folded away: each is its head alone.
    private var shutRounds: Set<String> {
        Set(expandedProcesses.filter { $0.hasPrefix("team-round-shut:") }.map { String($0.dropFirst("team-round-shut:".count)) })
    }
    /// What the conversation shows: its own rows, and the turns of its team's members set among them by when each began.
    private struct TeamReading {
        var entries: [TeamEntry]
        var unsent: [TeamOutgoing]
    }
    private var teamReading: TeamReading {
        guard let chat = model.selected, let room = teamRoom else {
            return TeamReading(entries: rows.map { .row($0) }, unsent: [])
        }
        let computer = chat.key.computer
        var memberRows: [ThreadKey: [ConversationRow]] = [:]
        for member in room.members where member.begun {
            let thread = member.key(computer)
            guard let timeline = model.memberTimelines[thread] else { continue }
            memberRows[thread] = ConversationPresentation.rows(timeline, expanded: expandedProcesses)
        }
        let blocks = TeamTranscript.blocks(room: room, computerId: computer, timelines: model.memberTimelines, rows: memberRows)
        let entries = TeamTranscript.merge(rows: rows, lead: model.timeline, blocks: blocks, room: room, shut: shutRounds)
        return TeamReading(entries: entries, unsent: TeamTranscript.unsent(model.teamOutgoing, lead: chat.key, blocks: blocks))
    }
    /// The turn Pocket begins for the lead once the members it started have finished: nobody wrote it, so it is a mark, not a message.
    private func concludes(_ row: ConversationRow) -> Bool {
        guard row.processID == nil, let first = row.items.first, first.kind == "userMessage", let parsed = PocketContext.split(first.text) else { return false }
        return parsed.0.concludes && parsed.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// The members' conversations followed while this one is open, and read again as each of their turns ends.
    private var teamFollowKey: String {
        guard let chat = model.selected else { return "" }
        let members = teamRoom?.members.filter(\.begun).map(\.thread).joined(separator: ",") ?? ""
        return "\(chat.id)|\(members)"
    }
    /// The change cards a row carries; a turn the fresh snapshot now reports running never keeps its terminal card.
    private func changeCards(_ rowID: String) -> [TurnChangeSummary] {
        (changeCards[rowID] ?? []).filter { summary in
            summary.turnId != model.timeline.activeTurn && model.timeline.turns[summary.turnId]?.status != "inProgress"
        }
    }
    @ViewBuilder private func transcriptEntry(_ entry: TeamEntry) -> some View {
        switch entry {
        case .row(let row):
            if concludes(row) {
                TeamConcludeMark(room: teamRoom, lead: teamLead, leadAgent: model.selected?.agent ?? CodingAgents.codex)
                    .padding(.top, row.top).id(entry.key)
                    .transcriptMark(mark, key: entry.key)
                    .transition(folding ? .opacity : .identity)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ConversationRowMotion(key: row.id, user: row.processID == nil && row.items[0].kind == "userMessage", tail: rows.suffix(2).contains { $0.id == row.id },
                                          state: transcriptMotion, animations: .android) {
                        if let process = row.processID {
                            ConversationProcessHeader(row: row, expanded: expandedProcesses.contains(process)) { toggleProcess(process) }
                        } else if row.activity && row.items.count > 1 { ConversationActivityGroup(items: row.items, chat: model.selected) }
                        else { TimelineRow(item: row.items[0], sendAnimations: .android) }
                    }
                    // A finished turn's changes, summed up after the turn's final visible row.
                    ForEach(changeCards(row.id)) { summary in
                        TurnChangesCard(summary: summary) { item in changeDetail = item }
                    }
                }.padding(.top, row.top).id(row.id)
                    .transcriptMark(mark, key: row.id)
                    .transition(folding ? .opacity : .identity)
            }
        case .head(let round):
            TeamRoundHead(round: round, lead: teamLead, shut: shutRounds.contains(round.id),
                          onFold: { toggleProcess("team-round-shut:\(round.id)") },
                          onStop: { model.run("team-stop") { try await model.teamStop(members: round.working) } })
                .id(entry.key).transcriptMark(mark, key: entry.key)
                .transition(folding ? .opacity : .identity)
        case .block(let block, let round):
            TeamBlockView(block: block, expansions: expandedProcesses, onExpand: { toggleProcess($0) }, onMember: { teamSheet = $0.name },
                          round: round, nested: entry.nested,
                          onStop: model.online ? { member in model.run("team-stop") { try await model.teamStop(member: member.name) } } : nil,
                          onOpen: { member in model.run("open-collab") { await model.openMember(member) } })
                .id(entry.key).transcriptMark(mark, key: entry.key)
                .transition(folding ? .opacity : .identity)
        case .tail(let round, let latest):
            TeamRoundTail(round: round, next: latest && model.online && teamRoom != nil ? teamNext(model, room: teamRoom!, round: round, lead: teamLead) : [])
                .id(entry.key).transcriptMark(mark, key: entry.key)
                .transition(folding ? .opacity : .identity)
        }
    }
    private var history: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if !model.nextTurns.isNull { Button(model.historyLoading ? "正在读取…" : "更早的消息") { model.run("history") { try await model.loadHistory(older: true) } }.font(PFont.labelSmall).foregroundStyle(PColor.muted).frame(maxWidth: .infinity, minHeight: 40).disabled(model.historyLoading) }
                if model.timeline.items.isEmpty, !model.historyLoading {
                    if let failure = model.historyError { Text(failure).foregroundStyle(PColor.muted); Button("重新读取") { model.run("history") { try await model.loadHistory() } } }
                }
                let reading = teamReading
                ForEach(reading.entries) { entry in transcriptEntry(entry) }
                // Said to members a moment ago, and not yet told of by their own conversations.
                ForEach(reading.unsent) { sent in
                    TeamSendingView(outgoing: sent, room: teamRoom,
                                    onRetry: { model.run("team-retry") { try await model.teamRetry(sent.id) } },
                                    onForget: { model.teamForget(sent.id) })
                }
                if let edit = model.edit, !model.timeline.items.contains(where: { $0.id == edit.item.id }) { InlineEditView().id("message-edit") }
                ForEach(model.outbox.filter { $0.scope == model.selected?.id && $0.state.unresolved }) { entry in
                    VStack(alignment: .leading, spacing: 6) { if !entry.draft.isEmpty { Text(entry.draft) }; PocketLabel("正在确认发送结果", icon: "clock").font(PFont.bodySmall).foregroundStyle(PColor.muted) }.padding(14).background(PColor.sunken, in: RoundedRectangle(cornerRadius: 16))
                }
                ForEach(model.approvals.filter { $0.threadID == model.selected?.key.thread }) { ApprovalView(approval: $0) }
                if model.timeline.activeTurn != nil { ConversationLiveStatus(timeline: model.timeline, online: model.online).id(model.timeline.activeTurn) }
            }.scrollTargetLayout().padding(.top, 12).padding(.bottom, 20).frame(maxWidth: 720)
                .padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .top)
                .opacity(transcriptMotion.settled ? 1 : 0)
                .accessibilityHidden(!transcriptMotion.settled)
        }.background(PColor.background).scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("conversation-history")
            .scrollPosition($position, anchor: .top)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollGeometryChange(for: ConversationViewport.self) { geometry in
                ConversationViewport(height: geometry.contentSize.height, offset: geometry.contentOffset.y,
                                     viewport: geometry.containerSize.height, bottomInset: geometry.contentInsets.bottom)
            } action: { previous, viewport in
                transcriptMotion.viewport = viewport
                // A streamed paragraph can grow the same lazy row by more than a screen.
                // Follow its measured layout, including changes in the composer's height.
                guard follow, !userScrolling, viewport.needsFollow(after: previous),
                      let scope = readingScope, scope == model.selected?.id else { return }
                position.scrollTo(y: viewport.bottom)
            }
            .onScrollPhaseChange { _, phase, context in
                scrollEvidence.observe(phase)
                transcriptMotion.scrolling = phase != .idle
                transcriptScrolling = phase == .interacting || phase == .decelerating || phase == .animating
                if phase == .interacting, !model.timeline.items.isEmpty {
                    readingScope = model.selected?.id
                    userScrolling = true
                } else if phase == .idle, userScrolling {
                    userScrolling = false
                    let geometry = context.geometry
                    if ReadingPosition.isNearLatest(contentHeight: geometry.contentSize.height, offset: geometry.contentOffset.y,
                                                    viewportHeight: geometry.containerSize.height, bottomInset: geometry.contentInsets.bottom) {
                        returnToLatest()
                    } else {
                        rememberReadingRow(position.viewID(type: String.self))
                        persistReading()
                    }
                }
            }
            .onChange(of: position.viewID(type: String.self)) { _, row in
                if userScrolling { rememberReadingRow(row) }
                observeRecap(row)
            }
            .onChange(of: model.historyLoading) { _, loading in
                if !loading { placeTranscript() }
            }
            .onChange(of: rows.map(\.id)) { _, keys in
                guard !follow, !userScrolling, let scope = readingScope,
                      let saved = model.readingPositions[scope]?.rowID, !keys.contains(saved) else { return }
                let target = ConversationPresentation.anchor(saved, in: rows)
                guard keys.contains(target) else { return }
                position.scrollTo(id: target, anchor: .top)
            }
    }
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            history
            if !follow {
                PocketIconButton(icon: "arrow.down", label: "回到最新消息", action: returnToLatest)
                    .padding(16)
            }
        }
            .overlay {
                if transcriptMotion.landed, projectedInput == projectionInput, model.timeline.items.isEmpty, !model.historyLoading, model.historyError == nil, model.timeline.activeTurn == nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("接下来做点什么？").pocketText(PType.titleLarge)
                        Text("在手机上继续电脑里的对话。").pocketText(PType.body).foregroundStyle(PColor.muted)
                    }.padding(30).frame(maxWidth: 420).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                if showLoading {
                    ConversationLoadingPicture().padding(.horizontal, 16).padding(.top, 28)
                        .transition(.opacity).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                if let notice {
                    Text(notice).pocketText(PType.bodySmall).foregroundStyle(PColor.onSolid)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(PColor.solid, in: Capsule())
                        .padding(.bottom, 16)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("conversation-notice")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    // The conversations this one works with: what it was handed on to, the tasks it gave, where it came from.
                    if let chat = model.selected {
                        let links = model.collabFor(chat)
                        if !links.isEmpty, model.edit == nil {
                            CollabStrip(links: links, chat: chat) { shownLink = $0 }.padding(.top, 2)
                                .transition(.opacity)
                        }
                        // A member's own conversation says whose it is, and leads back to the one its team works in.
                        if let memberOf = model.teamOf(chat.key), model.edit == nil {
                            let name = memberOf.members.first { $0.begun && $0.key(chat.key.computer) == chat.key }?.name ?? ""
                            Button {
                                model.run("open-lead") {
                                    await model.openCollab(CollabEnd(store: memberOf.leadStore, thread: memberOf.leadThread, agent: memberOf.leadAgent,
                                                                     name: memberOf.leadName, title: memberOf.title))
                                }
                            } label: {
                                HStack(spacing: 0) {
                                    PocketGlyph(icon: "ArrowBack", size: 15).foregroundStyle(PColor.inkMuted).padding(.trailing, 6)
                                    Text("这是小组成员 \(name) 的对话 · 回到主会话").pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(1)
                                }.padding(.horizontal, 8).frame(minHeight: 36).contentShape(Rectangle())
                            }.buttonStyle(PocketRowButtonStyle()).accessibilityIdentifier("team-member-back")
                        }
                        // The team of this conversation: its members, each a tap away, and the team itself at the end of the row.
                        if let room = model.teamFor(chat), model.edit == nil {
                            let proposals = model.teamProposals ? room.proposed : []
                            if !proposals.isEmpty {
                                VStack(spacing: 6) {
                                    ForEach(proposals) { proposal in
                                        TeamProposalCard(proposal: proposal, lead: teamLead, enabled: model.online && model.canTeam(chat) && room.members.count < 8,
                                                         onJoin: { model.run("team-proposal") { try await model.teamProposal(proposal.id, accept: true) } },
                                                         onEdit: { teamSheet = TeamProposalPage + proposal.id },
                                                         onDecline: { model.run("team-proposal") { try await model.teamProposal(proposal.id, accept: false) } })
                                    }
                                }.padding(.horizontal, 16).padding(.vertical, 4).frame(maxWidth: 720)
                            }
                            // Asked by one of the team and not started: said here, decided in the team's sheet.
                            if !room.held.isEmpty || room.notice == "chain_limit" {
                                Button { teamSheet = "" } label: {
                                    HStack(spacing: 0) {
                                        PocketGlyph(icon: "PendingActions", size: 15).foregroundStyle(PColor.warning).padding(.trailing, 6)
                                        Text(!room.held.isEmpty ? "\(room.held.count) 个请求没有开始，等你决定" : "成员之间已经接力到了上限，接下来叫谁由你来定")
                                            .pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(1)
                                    }.padding(.horizontal, 8).frame(minHeight: 36).contentShape(Rectangle())
                                }.buttonStyle(PocketRowButtonStyle()).accessibilityIdentifier("team-notice")
                            }
                            TeamDock(room: room, chat: chat, onOpen: { member in teamSheet = member.name }, onManage: { teamSheet = "" }).padding(.top, 2)
                        }
                    }
                    // What the conversation left running on the computer: one capsule, and the panel behind it.
                    let runningTerminals = ConversationTerminals.shown(model.terminals, model.timeline, model.selected?.key, model.terminals.readAt)
                    TerminalsCapsuleSlot(count: runningTerminals.count) { terminalsOpen = true }
                        .padding(.horizontal, 16).frame(maxWidth: 720, alignment: .trailing)
                    if !model.queue.isEmpty { QueueView().frame(maxWidth: 720).padding(.horizontal, 16).padding(.top, 6) }
                    // A proposed plan takes the composer's place until it is implemented, answered or skipped.
                    if let plan = dockPlan { PlanConfirmationView(plan: plan) }
                    else { composer }
                }
            }
            .toolbar(.hidden, for: .navigationBar).pocketTransitions()
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    header
                    ConversationGoalStrip(goal: model.goal, onOpen: model.supports("thread/goal/set") ? { goalEditor = true } : nil)
                    if find.open {
                        ConversationFindBar(find: find, rows: rows, keys: ["history-control"] + rows.map(\.id),
                                           top: { position.viewID(type: String.self) },
                                           more: olderPages, reading: model.historyLoading, exhausted: model.nextTurns.isNull,
                                           onOlder: { model.run("history") { try await model.loadHistory(older: true) } },
                                           onGo: { goToRow($0) })
                            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)
                            .transition(.opacity)
                    } else {
                        // Where the recap lies when there is one: the two are never there together.
                        ConversationRecapLayer(summary: transcriptMotion.settled ? recap.summary : nil, waiting: recapWaiting,
                                               onJump: recapRow != nil ? { jumpToRecap() } : nil,
                                               onDismiss: { dismissRecap() })
                            .padding(.horizontal, 16).padding(.top, 4)
                    }
                }
            }
            .background(ConversationAppearance(state: transcriptMotion).allowsHitTesting(false))
            .onChange(of: motion.allowed, initial: true) { _, allowed in transcriptMotion.motionAllowed = allowed }
            .onChange(of: follow, initial: true) { _, value in transcriptMotion.following = value }
            .onChange(of: transcriptMotion.landed) { _, landed in if landed { placeTranscript() } }
            .task(id: projectionInput) {
                let input = projectionInput
                let timeline = model.timeline
                let work = Task.detached(priority: .userInitiated) {
                    let rows = input.rows()
                    let recap = rows.map { RecapRow(id: $0.id, keys: $0.items.map(\.id), folded: $0.processID != nil) }
                    return (rows, changeSummaryRows(timeline: timeline, rows: recap))
                }
                let result = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
                guard !Task.isCancelled, input == projectionInput else { return }
                transcriptMotion.prepare(result.0.map(\.id))
                var transaction = Transaction(animation: folding ? motion.animation(PocketMotion.state) : nil)
                transaction.disablesAnimations = !folding
                withTransaction(transaction) { projectedRows = result.0; changeCards = result.1; projectedInput = input; placeTranscript() }
            }
            .task(id: awaitingRows) {
                guard awaitingRows else { withAnimation(motion.animation(PocketMotion.entrance)) { showLoading = false }; return }
                do { try await Task.sleep(for: .milliseconds(150)); try Task.checkCancellation(); withAnimation(motion.animation(PocketMotion.entrance)) { showLoading = true } }
                catch { }
            }
            .task(id: foldRevision) {
                guard foldRevision > 0 else { return }
                do { try await Task.sleep(for: .milliseconds(900)); folding = false } catch { }
            }
            .pocketSheet(isPresented: $controls) { NavigationStack { ConversationControls() } }
            .pocketSheet(isPresented: $permissions) { NavigationStack { ConversationPermissionsView() } }
            .pocketSheet(isPresented: $modePanel, fraction: 0.66) {
                NavigationStack {
                    if let chat = model.selected, let modes = model.agentModesFor(chat) {
                        let agent = model.agentName(chat.agent)
                        AgentModePanel(agent: agent, agentId: chat.agent, modes: modes, enabled: model.canSetAgentMode(chat),
                                       pending: model.agentModePending.contains(chat.key), note: agentModeNote(chat, agent)) { id in
                            modePanel = false
                            model.run("agent-mode") { try await model.setAgentMode(id) }
                        }.pocketNavigation(title: "模式")
                    }
                }
            }
            .pocketSheet(isPresented: $references, fraction: 0.8) { NavigationStack { NoteReferencePicker { note in model.updateDraft(model.draft + (model.draft.isEmpty ? "" : " ") + note.marker); references = false } } }
            .pocketSheet(item: $referenceCatalog, fraction: 0.8) { context in NavigationStack { ReferenceCatalogPicker(context: context) } }
            .pocketSheet(item: $changeDetail, fraction: 0.8) { item in
                NavigationStack { ConversationChangeDetail(item: item) }
            }
            .pocketSheet(isPresented: $terminalsOpen, fraction: 0.82) { NavigationStack { TerminalsSheet() } }
            .pocketDialog("重命名", isPresented: $rename, confirm: "保存", enabled: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          onConfirm: { if let chat = model.selected { model.run("rename") { try await model.rename(chat, name: name) } } }) {
                TextField("名称", text: $name).pocketTextField()
            }
            .pocketSheet(isPresented: $goalEditor, fraction: 0.6) {
                NavigationStack { ConversationGoalSheet(objective: model.goal.map(ConversationGoal.objective) ?? "").pocketNavigation(title: "目标") }
            }
            .pocketSheet(isPresented: Binding(get: { collabKind != nil }, set: { if !$0 { collabKind = nil } }), fraction: 0.86) {
                NavigationStack {
                    CollabSheet(initialKind: collabKind ?? "handoff") { kind, agent, note in
                        collabKind = nil
                        model.run("collab") { try await model.collaborate(kind: kind, agent: agent, note: note) }
                    }.pocketNavigation(title: collabKind == "delegate" ? "派一个任务" : "交给其他 Agent")
                }
            }
            .pocketSheet(item: $shownLink, fraction: 0.78) { link in
                NavigationStack {
                    if let chat = model.selected {
                        CollabDetailSheet(link: link, chat: chat, onDismiss: { shownLink = nil },
                                          onOpen: { end in model.run("open-collab") { await model.openCollab(end) } },
                                          onTakeBack: { result in model.takeBackCollab(link, result: result) })
                            .pocketNavigation(title: collabLabel(link, chat))
                    }
                }
            }
            .pocketSheet(isPresented: Binding(get: { teamSheet != nil }, set: { if !$0 { teamSheet = nil } }), fraction: 0.92) {
                NavigationStack { TeamPanel(initial: teamSheet, onDismiss: { teamSheet = nil }) }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .plainText, .sourceCode, .json, .commaSeparatedText], allowsMultipleSelection: true) { result in model.run("attachment") { for url in try result.get() { try await model.addInputAttachment(url: url) } } }
            .onDisappear {
                if let key = openedKey, let jump = jumps.pending, jump.key == key { jumps.consume(jump) }
                if let id = model.selected?.id { model.conversationHidden(id) }
                recap.leave(now: recapNow)
                persistReading(); Task { await model.saveDrafts() }
            }
            .onAppear {
                openedKey = model.selected?.key
                if let id = model.selected?.id { model.conversationShown(id) }
            }
            .task(id: model.selected?.id) {
                guard model.selected != nil else { return }
                await openRecap()
            }
            .task(id: teamFollowKey) { model.followTeam() }
            .task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(Int(ConversationRecapController.beatMilliseconds))) } catch { return }
                    recap.beat(now: recapNow)
                }
            }
            .onChange(of: recapDrive, initial: true) { _, drive in
                recap.update(timeline: model.timeline, caughtUp: drive.caughtUp, now: recapNow)
            }
            .onChange(of: recapRow) { _, _ in recapBegun = false }
            .task(id: jumpWork) {
                guard let jump = jumpWork.jump, jumpWork.ready else { return }
                await takeJump(jump)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    persistReading()
                    recap.leave(now: recapNow)
                } else if phase == .active {
                    Task { await openRecap() }
                }
            }
            .navigationDestination(isPresented: $children) { SubagentsView() }
            .navigationDestination(isPresented: $workspace) { WorkspaceView() }
    }
    private func placeTranscript() {
        guard transcriptMotion.landed, projectedInput != nil,
              !projectedRows.isEmpty || !model.historyLoading else { return }
        restoreReading()
        transcriptMotion.placed = true
    }
    private func restoreReading() {
        guard !userScrolling, transcriptMotion.landed, !projectedRows.isEmpty, let chat = model.selected, !model.timeline.items.isEmpty else { return }
        let previous = model.readingPositions[chat.id] ?? ReadingPosition()
        let saved = previous.restored(in: model.timeline.items.map(\.id))
        // Refreshing or prepending history keeps the current viewport. Only a
        // removed checkpoint needs a new target after the initial restoration.
        guard readingScope == nil || (!model.historyLoading && saved != previous) else { return }
        follow = saved.followsLatest
        // A partial cache may not contain the saved row yet. Show its first
        // row provisionally until the read finishes or the reader takes over.
        if !model.historyLoading || previous.followsLatest || saved == previous {
            readingScope = chat.id
            model.readingPositions[chat.id] = saved
        }
        if follow { position.scrollTo(edge: .bottom) }
        else if let row = saved.rowID { position.scrollTo(id: ConversationPresentation.anchor(row, in: rows), anchor: .top) }
    }
    private var olderPages: Bool {
        !rows.isEmpty && model.online && (model.supports("thread/turns/list") || model.historySource == .persisted) && !model.nextTurns.isNull
    }
    /// The jump this page has to take up: one meant for this conversation, once the transcript has settled (or is
    /// known to be empty).
    private struct JumpWork: Equatable {
        let jump: ConversationJump?
        let ready: Bool
    }
    private var jumpReady: Bool {
        guard transcriptMotion.landed, projectedInput == projectionInput else { return false }
        if transcriptMotion.settled { return true }
        return rows.isEmpty && !model.historyLoading && (model.timeline.items.isEmpty || model.historyError != nil)
    }
    private var jumpWork: JumpWork {
        let jump = jumps.pending.flatMap { $0.key == model.selected?.key ? $0 : nil }
        return JumpWork(jump: jump, ready: jumpReady)
    }
    /// Takes up a jump from a content search: finds the message in what the phone holds, reading older pages if it
    /// has to, then takes the reader to its row and tints it. A message that cannot be shown is said to be missing.
    private func takeJump(_ jump: ConversationJump) async {
        defer { jumps.consume(jump) }
        guard let item = await locateJump(jump) else {
            if !Task.isCancelled, model.selected?.key == jump.key { announce("没有找到这条消息") }
            return
        }
        let deadline = Date().addingTimeInterval(3)
        while !Task.isCancelled, Date() < deadline {
            if model.selected?.key == jump.key, transcriptMotion.landed, projectedInput == projectionInput {
                let findRows = rows.map { FindRow(id: $0.id, items: $0.items, folded: $0.processID != nil) }
                if let row = ConversationFinds.row(rows: findRows, item: item.id) {
                    goToRow(row)
                    return
                }
            }
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
        }
        if !Task.isCancelled, model.selected?.key == jump.key { announce("没有找到这条消息") }
    }
    /// The message a jump names in what is held of the conversation; nil when the conversation is no longer the one
    /// open, the computer is offline with more to read, or the pages run out without it.
    private func locateJump(_ jump: ConversationJump) async -> TimelineItem? {
        guard model.selected?.key == jump.key else { return nil }
        if let found = jump.find(in: model.timeline) { return found }
        for _ in 0..<12 {
            guard !Task.isCancelled, model.selected?.key == jump.key, model.online, !model.nextTurns.isNull, model.historyError == nil else { return nil }
            while model.historyLoading {
                guard !Task.isCancelled else { return nil }
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return nil }
            }
            guard model.selected?.key == jump.key else { return nil }
            let count = model.timeline.items.count, next = model.nextTurns
            do { try await model.loadHistory(older: true) } catch { return nil }
            guard model.selected?.key == jump.key else { return nil }
            if let found = jump.find(in: model.timeline) { return found }
            if model.timeline.items.count == count, model.nextTurns == next { return nil }
        }
        return nil
    }
    private func announce(_ text: String) {
        noticeTask?.cancel()
        withAnimation(motion.animation(PocketMotion.entrance)) { notice = text }
        noticeTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(2200)) } catch { return }
            if !Task.isCancelled { withAnimation(motion.animation(PocketMotion.exit)) { notice = nil } }
        }
    }
    /// Takes the reader to the row a find or a search names: stops following, scrolls the row to the head of the
    /// transcript and tints it for a moment.
    private func goToRow(_ row: String) {
        guard rows.contains(where: { $0.id == row }) else { return }
        if let scope = model.selected?.id, readingScope == nil || readingScope == scope { readingScope = scope }
        userScrolling = false
        follow = false
        position.scrollTo(id: row, anchor: .top)
        mark.show(row)
    }
    private func returnToLatest() {
        guard let scope = model.selected?.id, readingScope == nil || readingScope == scope else { return }
        readingScope = scope
        userScrolling = false
        follow = true
        model.readingPositions[scope] = ReadingPosition()
        position.scrollTo(edge: .bottom)
        persistReading()
        if recapBegun, recapRow != nil { dismissRecap() }
    }
    // MARK: - What happened while away

    private var recapNow: Int64 { ConversationRecapController.currentMilliseconds() }
    /// What the controller is told has changed: a row arrived or a turn ended, or the conversation has been read
    /// from the computer again. Never a character of a reply being written.
    private struct RecapDrive: Equatable {
        let chat: String?
        let items: Int
        let active: String?
        let completed: Int
        let last: String
        let lastComplete: Bool
        let caughtUp: Bool
    }
    private var recapCaughtUp: Bool {
        model.online && !model.historyLoading && model.historyError == nil && model.busy.isEmpty && transcriptMotion.landed
    }
    private var recapDrive: RecapDrive {
        let items = model.timeline.items
        return RecapDrive(chat: model.selected?.id, items: items.count, active: model.timeline.activeTurn,
                          completed: model.timeline.completedTurns.count, last: items.last?.id ?? "",
                          lastComplete: items.last?.complete ?? false, caughtUp: recapCaughtUp)
    }
    /// The row to take up reading at: the one holding the earliest item not seen.
    private var recapRow: String? {
        guard let summary = recap.summary else { return nil }
        return ConversationRecaps.row(rows: rows.map { RecapRow(id: $0.id, keys: $0.items.map(\.id), folded: $0.processID != nil) },
                                      summary: summary)
    }
    /// What waits for the reader now: approvals of this conversation that are not hooks.
    private var recapWaiting: Int {
        guard let chat = model.selected else { return 0 }
        let hooks: Set<String> = ["hook", "hooks", "hookprompt", "hookstarted", "hookcompleted", "hook_started", "hook_completed", "hook_prompt"]
        return model.approvals.filter { approval in
            guard approval.runtimeID == chat.runtimeID, approval.threadID == chat.key.thread else { return false }
            return hooks.isDisjoint(with: approval.method.lowercased().split(separator: "/").map(String.init))
        }.count
    }
    private func openRecap() async {
        guard let chat = model.selected else { return }
        await recap.open(chat: chat.key, timeline: model.timeline, store: model.store, now: recapNow)
    }
    private func dismissRecap() {
        recapBegun = false
        recap.dismiss(now: recapNow)
    }
    /// Takes the reader to the first row not seen, and puts the absence away.
    private func jumpToRecap() {
        guard let row = recapRow, rows.contains(where: { $0.id == row }) else { return }
        recapBegun = true
        goToRow(row)
        recap.dismiss(now: recapNow)
    }
    /// Puts an absence away once its reader has read through it: the first row not seen was reached while they were
    /// reading (a finger on the transcript, or away from its end), and the end was reached after that.
    private func observeRecap(_ top: String?) {
        guard !recapBegun, let first = recapRow, let top, userScrolling || !follow,
              let at = rows.firstIndex(where: { $0.id == first }), let seen = rows.firstIndex(where: { $0.id == top }),
              seen <= at else { return }
        recapBegun = true
    }
    private func rememberReadingRow(_ row: String?) {
        guard let scope = readingScope, scope == model.selected?.id,
              let row else { return }
        // Persist a native identity even when its visible representative is a process header.
        let native = rows.first(where: { $0.id == row })?.items.first?.id ?? row
        guard model.timeline.items.contains(where: { $0.id == native }) else { return }
        follow = false
        model.readingPositions[scope] = ReadingPosition(rowID: native, followsLatest: false)
    }
    private func toggleProcess(_ id: String) {
        folding = true; foldRevision += 1
        withAnimation(motion.animation(PocketMotion.state)) {
            if expandedProcesses.contains(id) { expandedProcesses.remove(id) } else { expandedProcesses.insert(id) }
        }
    }
    private func persistReading() {
        guard let scope = readingScope, let store = model.store else { return }
        Task {
            guard let saved = model.readingPositions[scope] else { return }
            do { try await store.put(saved, bucket: "reading", key: scope) }
            catch { model.storageError = PocketModel.friendly(error) }
        }
    }
    private var menuActions: [PocketMenuAction] {
        var actions: [PocketMenuAction] = []
        // Another agent's background program can be stopped from here once the computer can do that; it starts again when next needed.
        if let chat = model.selected, model.agentMark(chat) != nil, model.capabilities.contains(Collab.agentStopCapability),
           model.online, model.agentRuntime(chat)?.id == chat.runtimeID {
            actions.append(PocketMenuAction("停止后台", icon: "stop.circle") {
                model.run("agent-stop") { let said = await model.stopAgent(chat.agent); announce(said) }
            })
        }
        actions.append(PocketMenuAction("模型与思考", icon: "slider.horizontal.3") { controls = true })
        actions.append(PocketMenuAction("在对话中查找", icon: "magnifyingglass") { find.show() })
        if model.supports("thread/name/set") { actions.append(PocketMenuAction("重命名", icon: "pencil") { name = model.selected?.title ?? ""; rename = true }) }
        if model.supports("thread/goal/set") { actions.append(PocketMenuAction("目标", icon: "checklist") { goalEditor = true }) }
        if let chat = model.selected, model.supports(chat.archived ? "thread/unarchive" : "thread/archive") {
            actions.append(PocketMenuAction(chat.archived ? "取消归档" : "归档", icon: "archivebox") { model.run("archive") { try await model.archive(chat) } })
        }
        // Working with another agent: the conversation handed on, or a task given out. Both begin a conversation of their own.
        if model.collaborates, let chat = model.selected, !chat.subagent {
            let reason: String? = model.canCollaborate(chat) ? nil : !model.online ? "连接电脑后可用" : model.collabPending ? "正在交接" : "这条对话现在不能交接"
            actions.append(PocketMenuAction("交给其他 Agent", icon: "arrow.triangle.branch", enabled: reason == nil) { collabKind = "handoff" })
            // Where the computer keeps teams a task is given to a member, in this conversation: the way out to another one is the hand-over's.
            if !model.teams { actions.append(PocketMenuAction("派一个任务", icon: "text.append", enabled: reason == nil) { collabKind = "delegate" }) }
        }
        // A team in this very conversation: members with parts of their own, addressed with an @.
        if model.teams, let chat = model.selected, !chat.subagent, !model.teamMemberKeys().contains(chat.key) {
            let reason: String? = model.canTeam(chat) ? nil : !model.online ? "连接电脑后可用" : model.teamPending ? "正在保存" : "这条对话现在不能带小组"
            actions.append(PocketMenuAction("小组", icon: "person.2", enabled: reason == nil) { teamSheet = "" })
        }
        actions.append(PocketMenuAction("子任务", icon: "person.2") { children = true })
        actions.append(PocketMenuAction("项目文件", icon: "folder") { workspace = true })
        #if DEBUG
        if model.testFixture, ProcessInfo.processInfo.arguments.contains("reading-loading") {
            if model.historyLoading {
                actions.append(PocketMenuAction("完成历史读取（测试）", icon: "checkmark") { model.finishReadingFixture() })
            } else {
                actions.append(PocketMenuAction("追加流式内容（测试）", icon: "text.append") { model.streamReadingFixture() })
            }
        }
        #endif
        return actions
    }
    private var header: some View {
        HStack(spacing: 8) {
            PocketIconButton(icon: "ArrowBack", label: "返回") {
                if let backAction { backAction() } else { dismiss() }
            }.accessibilityIdentifier("pocket-back")
            Button { controls = true } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(conversationTitle).pocketText(PType.titleSmall).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("conversation-title")
                    if follow {
                        HStack(spacing: 4) {
                            Circle().fill(model.online ? PColor.accent : PColor.inkFaint).frame(width: 5, height: 5)
                            Text(model.computer?.name ?? "").pocketText(PType.labelSmall).foregroundStyle(PColor.muted).lineLimit(1)
                        }.frame(height: 20)
                    }
                }.padding(.horizontal, 13).padding(.vertical, 7).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .pocketGlass(in: Capsule(), dense: true)
            }.buttonStyle(.plain).accessibilityLabel("会话与模型设置")
            PocketActionMenu(title: "对话菜单", identifier: "conversation-menu", actions: menuActions, onPresented: { menuOpen = $0 })
                .frame(width: 48, height: 48).pocketGlass(in: Circle())
        }.padding(.horizontal, 14).padding(.vertical, follow ? 14 : 6)
            .animation(motion.animation(PocketMotion.entrance), value: follow)
    }
    /// What the header calls the open conversation: a member's own is named by its member and its team; one whose title is only
    /// Pocket's words for an instruction has none yet.
    private var conversationTitle: String {
        if let member = model.memberTitle() { return member }
        let shown = model.selected?.title.shownTitle ?? ""
        return shown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名对话" : shown
    }
    /// The plan the conversation waits on: the last native proposal, once its turn ended, that was not acted on yet.
    private var proposedPlan: ProposedPlan? {
        guard let latest = PlanPresentation.latest(model.timeline), !model.resolvedPlans.contains(latest.revision) else { return nil }
        return latest
    }
    /// The proposal the confirmation dock shows, unless the reader skipped it or is editing an earlier message.
    private var dockPlan: ProposedPlan? {
        guard let plan = proposedPlan, !model.dismissedPlans.contains(plan.revision), model.edit == nil else { return nil }
        return plan
    }
    private var composer: some View {
        ConversationComposer(readingHistory: !follow, transcriptScrolling: transcriptScrolling,
                             interactionOpen: menuOpen || controls || importing || references || referenceCatalog != nil || permissions || modePanel || rename || children || workspace || find.open || goalEditor || collabKind != nil || shownLink != nil || teamSheet != nil,
                             scrollEvidence: scrollEvidence.description,
                             permissionsOpen: permissions || modePanel,
                             onModels: { controls = true }, onAttach: { importing = true },
                             onNotes: { references = true }, onReferences: {
            do { referenceCatalog = try model.referenceContext() }
            catch { model.error = PocketModel.friendly(error) }
        }, onPermissions: {
            // Another agent's conversation has its agent's modes where Codex's has permissions.
            if model.agentModesFor() != nil { modePanel = true } else { permissions = true }
        }, onWillSend: { transcriptMotion.arm(rows.map(\.id)) },
                             onTextFrame: { transcriptMotion.source = $0 })
    }
    /// Why no other mode can be chosen just now, where that is so.
    private func agentModeNote(_ chat: Chat, _ agent: String) -> String? {
        if model.agentModePending.contains(chat.key) { return "正在切换模式" }
        if !model.online { return "连接电脑后可切换模式" }
        if model.unresolved { return "先确认上一条消息的发送结果" }
        if !model.canSetAgentMode(chat) { return "等待 \(agent) 就绪" }
        return nil
    }
}

/// Records existing phase callbacks without publishing or scheduling a render.
/// Only the UI-test fixture exposes it through the composer's accessibility value.
private final class ConversationScrollEvidence {
    #if DEBUG
    private var phases: [String] = []
    func observe(_ phase: ScrollPhase) {
        phases.append(String(describing: phase))
        if phases.count > 12 { phases.removeFirst() }
    }
    var description: String { "phases=" + phases.joined(separator: ",") }
    #else
    func observe(_ phase: ScrollPhase) { }
    var description: String { "" }
    #endif
}

struct InlineEditView: View {
    @EnvironmentObject private var model: PocketModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.edit?.reverted == true ? "修改消息后重新发送" : "编辑这条消息").font(PFont.caption).foregroundStyle(PColor.muted)
            ReferenceEditor(text: Binding(get: { model.edit?.text ?? "" }, set: { model.edit?.text = $0; Task { do { try await model.persistEdit() } catch { model.storageError = PocketModel.friendly(error) } } }), placeholder: "编辑消息", minHeight: 90).disabled(model.busy.contains("edit-send"))
            if let phase = model.edit?.phase, phase == .expired { Text("编辑凭据已过期，草稿仍在；请在电脑上确认记录后重新编辑。").font(PFont.bodySmall).foregroundStyle(PColor.muted) }
            else if model.edit?.canSubmit == false { Text("正在确认这次编辑的结果").font(PFont.bodySmall).foregroundStyle(PColor.muted) }
            HStack { Button("取消") { model.run { try await model.cancelEdit() } }.disabled(model.busy.contains("edit-send") || model.unresolved); Spacer(); Button("保存并发送") { model.run("edit-send") { try await model.submitEdit() } }.buttonStyle(PocketButtonStyle(primary: true)).disabled(model.edit?.canSubmit != true || model.unresolved || model.busy.contains("edit-send")) }
        }.padding(16).background(PColor.accentSoft, in: RoundedRectangle(cornerRadius: 20))
    }
}
struct ReferenceMessage: View {
    @EnvironmentObject private var model: PocketModel
    let text: String
    @State private var note: StashNote?
    var body: some View {
        rendered.pocketText(PType.body).textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "pocket-stash", let id = Int(url.host ?? ""), let found = model.notes.first(where: { $0.id == id }) else { return .systemAction }
                note = found; return .handled
            })
            .pocketSheet(item: $note, fraction: 0.8) { found in NavigationStack { StashEditorView(noteID: found.id) } }
    }
    private var rendered: Text {
        guard let expression = try? NSRegularExpression(pattern: #"\[Stash #(\d{1,9})\]"#) else { return Text(text) }
        var result = Text(""), cursor = text.startIndex
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), let digits = Range(match.range(at: 1), in: text),
                  let id = Int(text[digits]), let found = model.notes.first(where: { $0.id == id }) else { continue }
            result = result + Text(String(text[cursor..<range.lowerBound]))
            var label = AttributedString(found.title)
            label.link = URL(string: "pocket-stash://\(id)")
            label.foregroundColor = PColor.accent
            result = result + Text(Image(pocket: "Lightbulb")) + Text(" ") + Text(label)
            cursor = range.upperBound
        }
        return result + Text(String(text[cursor...]))
    }
}

struct QueueView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var editing: JSON?
    @State private var text = ""
    @State private var expanded = false
    private var motion = PocketMotionPolicy()
    private var entries: [JSON] {
        var seen = Set<String>()
        return model.queue.filter { !$0["id"].string.isEmpty && seen.insert($0["id"].string).inserted }
    }
    private var shown: [JSON] { expanded || entries.count <= 3 ? entries : Array(entries.prefix(2)) }
    private var enabled: Bool { model.canSend && !model.busy.contains("queue") && model.selected?.conflict == false && model.selected?.archived == false }
    var body: some View {
        VStack(spacing: 0) {
            ForEach(shown.map { QueueEntry(raw: $0) }) { value in
                let entry = value.raw
                let index = entries.firstIndex { $0["id"].string == value.id } ?? 0
                if index > 0 { queueDivider }
                HStack(spacing: 0) {
                    PocketGlyph(icon: "PlaylistPlay", size: 15).foregroundStyle(PColor.muted).padding(.trailing, 10)
                    Text(queueText(entry).isEmpty ? "附件" : queueText(entry)).pocketText(PType.body).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    if model.timeline.activeTurn != nil, model.supports("turn/steer") {
                        Button { model.run("queue") { try await model.steerQueued(entry["id"].string) } } label: {
                            HStack(spacing: 3) { PocketGlyph(icon: "SubdirectoryArrowRight", size: 14); Text("引导").font(PFont.labelSmall) }.padding(.horizontal, 8).frame(minHeight: 44)
                        }.buttonStyle(PocketRowButtonStyle()).disabled(!enabled)
                    }
                    ChatGlyphAction(icon: "DeleteOutline", label: "移除排队消息", size: 17, target: 36) {
                        model.run("queue") { try await model.queueAction("thread/queue/delete", id: entry["id"].string) }
                    }.disabled(!enabled || !model.supports("thread/queue/delete"))
                    PocketAnchoredMenu(title: "队列消息操作", identifier: "queue-menu:" + value.id, actions: queueActions(entry, index: index)) {
                        PocketGlyph(icon: "MoreHoriz", size: 17).frame(width: 36, height: 44)
                    }
                        .accessibilityLabel("队列消息操作").disabled(!enabled)
                }.padding(.leading, 14).padding(.trailing, 2).frame(minHeight: 44)
            }
            if entries.count > shown.count || (expanded && entries.count > 3) {
                queueDivider
                Button { withAnimation(motion.animation(PocketMotion.unfold)) { expanded.toggle() } } label: {
                    Text(expanded ? "收起" : "还有 \(entries.count - shown.count) 条").pocketText(PType.labelSmall).foregroundStyle(PColor.muted)
                        .padding(.leading, 40).frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                }.buttonStyle(.plain)
            }
        }.padding(.vertical, 2).pocketGlass(in: RoundedRectangle(cornerRadius: 20), dense: true)
            .pocketSheet(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
                NavigationStack {
                    PocketForm {
                        ReferenceEditor(text: $text, placeholder: "编辑排队消息", minHeight: 90)
                        Button("保存") {
                            guard let editing else { return }
                            model.run("queue") { try await model.queueAction("thread/queue/update", id: editing["id"].string, text: text); self.editing = nil }
                        }.buttonStyle(PocketButtonStyle(primary: true)).disabled(!enabled || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }.pocketNavigation(title: "编辑排队消息")
                }
            }
    }
    private var queueDivider: some View { Rectangle().fill(PColor.line.opacity(0.5)).frame(height: 0.5).padding(.leading, 40).padding(.trailing, 12) }
    private struct QueueEntry: Identifiable { let raw: JSON; var id: String { raw["id"].string } }
    private func queueActions(_ entry: JSON, index: Int) -> [PocketMenuAction] {
        [
            PocketMenuAction("编辑", icon: "Edit", enabled: enabled && model.supports("thread/queue/update")) { editing = entry; text = queueText(entry) },
            PocketMenuAction("上移", icon: "ArrowUpward", enabled: enabled && index > 0 && model.supports("thread/queue/reorder")) {
                model.run("queue") { try await model.moveQueued(entry["id"].string, delta: -1) }
            },
            PocketMenuAction("下移", icon: "ArrowDownward", enabled: enabled && index < entries.count - 1 && model.supports("thread/queue/reorder")) {
                model.run("queue") { try await model.moveQueued(entry["id"].string, delta: 1) }
            }
        ]
    }
    private func queueText(_ entry: JSON) -> String { entry["input"].array.filter { $0["type"].string == "text" }.map { $0["text"].string }.joined(separator: "\n") }
}

struct ConversationControls: View {
    @EnvironmentObject private var model: PocketModel
    private var dismiss = PocketDismiss()
    @State private var modelPicker = false
    init() { }
    var body: some View {
        PocketForm {
            if model.capabilities.contains("thread/access/update"), let chat = model.selected {
                PSection("会话运行方式") {
                    let proof = model.access[chat.id] ?? [:]
                    if !model.capabilities.contains("runtime.desktop.unavailable") { Button { changeMode("desktop", chat: chat) } label: { PRow(title: "跟随桌面", icon: proof["mode"].string == "desktop" ? "checkmark.circle" : "desktopcomputer", chevron: false) } }
                    Button { changeMode("cli", chat: chat) } label: { PRow(title: "独立 CLI", icon: proof["mode"].string == "cli" ? "checkmark.circle" : "terminal", chevron: false) }
                }
            }
            PSection {
                NavigationLink { ConversationPermissionsView() } label: { PRow(title: "会话权限", icon: "checkmark.shield") }
                    .accessibilityIdentifier("conversation-permissions-entry")
            }
            PSection("模型") {
                if model.models.isEmpty { Text("电脑尚未提供模型目录。").foregroundStyle(PColor.muted) }
                else {
                    Button { modelPicker = true } label: {
                        PRow(title: model.models.first(where: { $0.id == model.settings.model })?.name ?? model.settings.model ?? "沿用会话设置", icon: "sparkles")
                    }.accessibilityIdentifier("conversation-model-picker")
                }
            }
            if let selected = model.models.first(where: { $0.id == model.settings.model }) {
                if !selected.raw["description"].string.isEmpty { Text(selected.raw["description"].string).font(PFont.bodySmall).foregroundStyle(PColor.muted) }
                let efforts = effortChoices(selected)
                if !efforts.isEmpty {
                    PSection("思考强度") {
                        if let current = model.settings.effort, !efforts.contains(current) {
                            PRow(title: AssistantModelPresentation.effortLabel(current), chevron: false).foregroundStyle(PColor.muted)
                        }
                        ForEach(efforts, id: \.self) { effort in
                            Button {
                                model.pendingSettings = true; model.settings.effort = effort; model.settings.effortKnown = true
                            } label: {
                                PRow(title: AssistantModelPresentation.effortLabel(effort), icon: model.settings.effort == effort ? "checkmark.circle" : "circle", chevron: false)
                                    .foregroundStyle(effort == persistentEffort ? PColor.persistentInk : PColor.ink)
                            }.accessibilityAddTraits(model.settings.effort == effort ? [.isSelected] : [])
                                .accessibilityIdentifier("conversation-effort-" + effort)
                        }
                    }
                }
                PSection {
                    if model.modes.contains(where: { $0["mode"].string == "plan" }) { Toggle("Plan · 先做计划", isOn: Binding(get: { model.settings.plan }, set: { model.settings.plan = $0; model.settings.modeKnown = true; model.pendingSettings = true })) }
                    if selected.fast, model.selectedRuntime?.field("serviceTier", method: "thread/settings/update") == true { Toggle("Fast", isOn: Binding(get: { model.settings.fast }, set: { model.settings.fast = $0; model.settings.serviceTierKnown = true; model.pendingSettings = true })) }
                }
            }
        }.pocketNavigation(title: "模型与思考") {
            Button("完成") { Task { await model.saveDrafts() }; dismiss() }.font(PFont.label)
        }
            .navigationDestination(isPresented: $modelPicker) {
                PocketForm {
                    PSection {
                        if !model.models.contains(where: { $0.id == model.settings.model }) {
                            PRow(title: model.settings.model ?? "沿用会话设置", chevron: false).foregroundStyle(PColor.muted)
                        }
                        ForEach(model.models) { item in
                            Button { chooseModel(item.id); modelPicker = false } label: {
                                PRow(title: item.name, subtitle: item.raw["description"].optionalString,
                                     icon: model.settings.model == item.id ? "checkmark.circle" : "circle", chevron: false)
                            }.accessibilityIdentifier("conversation-model-option-" + item.id)
                                .accessibilityAddTraits(model.settings.model == item.id ? [.isSelected] : [])
                        }
                    }
                }.pocketNavigation(title: "模型")
            }
            .task { do { try await model.loadCatalog() } catch { model.error = PocketModel.friendly(error) } }
    }
    private func effortChoices(_ item: NativeModel) -> [String] {
        let ordinary = ["low", "medium", "high", "xhigh", "max"].filter(item.efforts.contains)
        return item.supportsEffort(persistentEffort) ? ordinary + [persistentEffort] : ordinary
    }
    private func chooseModel(_ id: String?) {
        guard let item = model.models.first(where: { $0.id == id }) else { return }
        model.pendingSettings = true; model.settings.model = item.id
        if let effort = model.settings.effort, !item.supportsEffort(effort) { model.settings.effort = item.defaultEffort }
        if !item.fast { model.settings.fast = false; model.settings.serviceTierKnown = true }
    }
    private func changeMode(_ mode: String, chat: Chat) {
        model.run("access-mode") {
            _ = try await model.mutate(WireAction("thread/access/update", ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread), "mode": .string(mode)]), scope: chat.id)
            try await model.refreshAccess()
        }
    }
}
