import SwiftUI
import UniformTypeIdentifiers
import PocketCore

struct ConversationView: View {
    @EnvironmentObject private var model: PocketModel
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
    @State private var children = false
    @State private var workspace = false
    @State private var permissions = false
    @State private var showLoading = false
    @State private var expandedProcesses = Set<String>()
    @State private var folding = false
    @State private var foldRevision = 0
    @State private var projectedRows: [ConversationRow] = []
    @State private var projectedInput: ConversationProjectionInput?
    @StateObject private var transcriptMotion = ConversationMotionState()
    private var motion = PocketMotionPolicy()
    private var projectionInput: ConversationProjectionInput {
        let blocked = Set(model.approvals.filter { $0.runtimeID == model.selected?.runtimeID && $0.threadID == model.selected?.key.thread }.compactMap {
            $0.params["turnId"].optionalString ?? model.timeline.activeTurn
        })
        return ConversationProjectionInput(timeline: model.timeline, expanded: expandedProcesses, blocked: blocked)
    }
    private var rows: [ConversationRow] { transcriptMotion.landed ? projectedRows : [] }
    private var awaitingRows: Bool { !transcriptMotion.settled && (model.historyLoading || !model.timeline.items.isEmpty) }
    private var history: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if !model.nextTurns.isNull { Button(model.historyLoading ? "正在读取…" : "更早的消息") { model.run("history") { try await model.loadHistory(older: true) } }.font(PFont.labelSmall).foregroundStyle(PColor.muted).frame(maxWidth: .infinity, minHeight: 40).disabled(model.historyLoading) }
                if model.timeline.items.isEmpty, !model.historyLoading {
                    if let failure = model.historyError { Text(failure).foregroundStyle(PColor.muted); Button("重新读取") { model.run("history") { try await model.loadHistory() } } }
                }
                ForEach(rows) { row in
                    ConversationRowMotion(key: row.id, user: row.processID == nil && row.items[0].kind == "userMessage", tail: rows.suffix(2).contains { $0.id == row.id },
                                          state: transcriptMotion, animations: .android) {
                        if let process = row.processID {
                            ConversationProcessHeader(row: row, expanded: expandedProcesses.contains(process)) { toggleProcess(process) }
                        } else if row.activity && row.items.count > 1 { ConversationActivityGroup(items: row.items, chat: model.selected) }
                        else { TimelineRow(item: row.items[0], sendAnimations: .android) }
                    }.padding(.top, row.top).id(row.id)
                        .transition(folding ? .opacity : .identity)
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
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if !model.queue.isEmpty { QueueView().frame(maxWidth: 720).padding(.horizontal, 16).padding(.top, 6) }
                    composer
                }
            }
            .toolbar(.hidden, for: .navigationBar).pocketTransitions()
            .safeAreaInset(edge: .top, spacing: 0) { header }
            .background(ConversationAppearance(state: transcriptMotion).allowsHitTesting(false))
            .onChange(of: motion.allowed, initial: true) { _, allowed in transcriptMotion.motionAllowed = allowed }
            .onChange(of: follow, initial: true) { _, value in transcriptMotion.following = value }
            .onChange(of: transcriptMotion.landed) { _, landed in if landed { placeTranscript() } }
            .task(id: projectionInput) {
                let input = projectionInput
                let work = Task.detached(priority: .userInitiated) { input.rows() }
                let result = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
                guard !Task.isCancelled, input == projectionInput else { return }
                transcriptMotion.prepare(result.map(\.id))
                var transaction = Transaction(animation: folding ? motion.animation(PocketMotion.state) : nil)
                transaction.disablesAnimations = !folding
                withTransaction(transaction) { projectedRows = result; projectedInput = input; placeTranscript() }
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
            .pocketSheet(isPresented: $references, fraction: 0.8) { NavigationStack { NoteReferencePicker { note in model.updateDraft(model.draft + (model.draft.isEmpty ? "" : " ") + note.marker); references = false } } }
            .pocketSheet(item: $referenceCatalog, fraction: 0.8) { context in NavigationStack { ReferenceCatalogPicker(context: context) } }
            .pocketDialog("重命名", isPresented: $rename, confirm: "保存", enabled: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          onConfirm: { if let chat = model.selected { model.run("rename") { try await model.rename(chat, name: name) } } }) {
                TextField("名称", text: $name).pocketTextField()
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .plainText, .sourceCode, .json, .commaSeparatedText], allowsMultipleSelection: true) { result in model.run("attachment") { for url in try result.get() { try await model.addInputAttachment(url: url) } } }
            .onDisappear { persistReading(); Task { await model.saveDrafts() } }
            .onChange(of: scenePhase) { _, phase in if phase == .background { persistReading() } }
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
    private func returnToLatest() {
        guard let scope = model.selected?.id, readingScope == nil || readingScope == scope else { return }
        readingScope = scope
        userScrolling = false
        follow = true
        model.readingPositions[scope] = ReadingPosition()
        position.scrollTo(edge: .bottom)
        persistReading()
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
        var actions = [PocketMenuAction("模型与思考", icon: "slider.horizontal.3") { controls = true }]
        if model.supports("thread/name/set") { actions.append(PocketMenuAction("重命名", icon: "pencil") { name = model.selected?.title ?? ""; rename = true }) }
        if let chat = model.selected, model.supports(chat.archived ? "thread/unarchive" : "thread/archive") {
            actions.append(PocketMenuAction(chat.archived ? "取消归档" : "归档", icon: "archivebox") { model.run("archive") { try await model.archive(chat) } })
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
                    Text(model.selected?.title ?? "对话").pocketText(PType.titleSmall).lineLimit(1)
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
    private var composer: some View {
        ConversationComposer(readingHistory: !follow, transcriptScrolling: transcriptScrolling,
                             interactionOpen: menuOpen || controls || importing || references || referenceCatalog != nil || permissions || rename || children || workspace,
                             scrollEvidence: scrollEvidence.description,
                             onModels: { controls = true }, onAttach: { importing = true },
                             onNotes: { references = true }, onReferences: {
            do { referenceCatalog = try model.referenceContext() }
            catch { model.error = PocketModel.friendly(error) }
        }, onPermissions: { permissions = true }, onWillSend: { transcriptMotion.arm(rows.map(\.id)) },
                             onTextFrame: { transcriptMotion.source = $0 })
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
                if !selected.efforts.isEmpty {
                    PSection("思考强度") {
                        if !selected.efforts.contains(model.settings.effort ?? "") {
                            PRow(title: model.settings.effort ?? "沿用会话设置", chevron: false).foregroundStyle(PColor.muted)
                        }
                        ForEach(selected.efforts, id: \.self) { effort in
                            Button {
                                model.pendingSettings = true; model.settings.effort = effort; model.settings.effortKnown = true
                            } label: {
                                PRow(title: effort, icon: model.settings.effort == effort ? "checkmark.circle" : "circle", chevron: false)
                            }.accessibilityAddTraits(model.settings.effort == effort ? [.isSelected] : [])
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
    private func chooseModel(_ id: String?) {
        guard let item = model.models.first(where: { $0.id == id }) else { return }
        model.pendingSettings = true; model.settings.model = item.id
        if !item.efforts.contains(model.settings.effort ?? "") { model.settings.effort = item.defaultEffort }
        if !item.fast { model.settings.fast = false; model.settings.serviceTierKnown = true }
    }
    private func changeMode(_ mode: String, chat: Chat) {
        model.run("access-mode") {
            _ = try await model.mutate(WireAction("thread/access/update", ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread), "mode": .string(mode)]), scope: chat.id)
            try await model.refreshAccess()
        }
    }
}
