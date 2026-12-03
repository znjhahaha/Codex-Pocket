import SwiftUI
import UniformTypeIdentifiers
import PocketCore

struct ConversationView: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var follow = true
    @State private var position = ScrollPosition(idType: String.self)
    @State private var readingScope: String?
    @State private var userScrolling = false
    @State private var controls = false
    @State private var importing = false
    @State private var references = false
    @State private var referenceCatalog: ReferenceContext?
    @State private var rename = false
    @State private var name = ""
    @State private var children = false
    @State private var workspace = false
    @State private var permissions = false
    private var history: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                if !model.nextTurns.isNull { Button("更早的消息") { model.run("history") { try await model.loadHistory(older: true) } }.buttonStyle(PocketButtonStyle()) }
                if model.timeline.items.isEmpty, !model.historyLoading {
                    if let failure = model.historyError { Text(failure).foregroundStyle(PColor.muted); Button("重新读取") { model.run("history") { try await model.loadHistory() } } }
                    else { PocketEmpty(icon: "text.bubble", title: "从这里接着做", detail: "写下想法、问题，或发来一份材料。") }
                }
                ForEach(model.timeline.items) { item in TimelineRow(item: item).id(item.id) }
                if let edit = model.edit, !model.timeline.items.contains(where: { $0.id == edit.item.id }) { InlineEditView().id("message-edit") }
                ForEach(model.outbox.filter { $0.scope == model.selected?.id && $0.state.unresolved }) { entry in
                    VStack(alignment: .leading, spacing: 6) { if !entry.draft.isEmpty { Text(entry.draft) }; PocketLabel("正在确认发送结果", icon: "clock").font(PFont.bodySmall).foregroundStyle(PColor.muted) }.padding(14).background(PColor.sunken, in: RoundedRectangle(cornerRadius: 16))
                }
                ForEach(model.approvals.filter { $0.threadID == model.selected?.key.thread }) { ApprovalView(approval: $0) }
                if !model.queue.isEmpty { QueueView() }
                if model.timeline.activeTurn != nil { HStack(spacing: 8) { QuietWorking(); Text("正在处理").font(PFont.bodySmall).foregroundStyle(PColor.muted) } }
            }.scrollTargetLayout().padding(20).frame(maxWidth: 760)
        }.background(PColor.background)
            .accessibilityIdentifier("conversation-history")
            .scrollPosition($position, anchor: .top)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                max(0, geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height)
            } action: { _, bottomOffset in
                // A streamed paragraph can grow the same lazy row by more than a screen.
                // Follow its measured layout, including changes in the composer's height.
                guard follow, !userScrolling, let scope = readingScope, scope == model.selected?.id else { return }
                position.scrollTo(y: bottomOffset)
            }
            .onScrollPhaseChange { _, phase, context in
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
            .onChange(of: model.timeline.items.first?.id, initial: true) { _, first in
                if first != nil { restoreReading() }
            }
            .onChange(of: model.historyLoading) { _, loading in
                if !loading { restoreReading() }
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
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            .pocketHeader {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.selected?.title ?? "对话").font(PFont.title).lineLimit(1)
                    Text(model.computer?.name ?? "").font(PFont.bodySmall).foregroundStyle(PColor.muted).lineLimit(1)
                }.padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).pocketGlass(in: Capsule(), clear: true)
            } trailing: {
                PocketActionMenu(title: "对话菜单", identifier: "conversation-menu", actions: menuActions)
                    .frame(width: 48, height: 48).pocketGlass(in: Circle())
            }
            .sheet(isPresented: $controls) { NavigationStack { ConversationControls() } }
            .sheet(isPresented: $permissions) { NavigationStack { ConversationPermissionsView() } }
            .sheet(isPresented: $references) { NavigationStack { NoteReferencePicker { note in model.updateDraft(model.draft + (model.draft.isEmpty ? "" : " ") + note.marker); references = false } } }
            .sheet(item: $referenceCatalog) { context in NavigationStack { ReferenceCatalogPicker(context: context) } }
            .alert("重命名", isPresented: $rename) { TextField("名称", text: $name); Button("保存") { if let chat = model.selected { model.run("rename") { try await model.rename(chat, name: name) } } }; Button("取消", role: .cancel) {} }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .plainText, .sourceCode, .json, .commaSeparatedText], allowsMultipleSelection: true) { result in model.run("attachment") { for url in try result.get() { try await model.addInputAttachment(url: url) } } }
            .onDisappear { persistReading(); Task { await model.saveDrafts() } }
            .onChange(of: scenePhase) { _, phase in if phase == .background { persistReading() } }
            .navigationDestination(isPresented: $children) { SubagentsView() }
            .navigationDestination(isPresented: $workspace) { WorkspaceView() }
    }
    private func restoreReading() {
        guard !userScrolling, let chat = model.selected, !model.timeline.items.isEmpty else { return }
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
        else if let row = saved.rowID { position.scrollTo(id: row, anchor: .top) }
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
              let row, model.timeline.items.contains(where: { $0.id == row }) else { return }
        follow = false
        model.readingPositions[scope] = ReadingPosition(rowID: row, followsLatest: false)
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
    private var composer: some View {
        VStack(spacing: 8) {
            if !model.attachmentDraft.items.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(model.attachmentDraft.items) { attachment in
                            Button {
                                model.removeAttachment(attachment.id)
                            } label: {
                                PocketLabel(attachment.name, icon: "xmark")
                                    .font(PFont.caption).padding(8).background(PColor.fill, in: Capsule())
                            }
                        }
                    }
                }.padding(.horizontal)
            }
            if model.draft.hasSuffix("#") { NoteSuggestions { note in model.updateDraft(String(model.draft.dropLast()) + note.marker) } }
            HStack {
                Spacer()
                Button { controls = true } label: {
                    HStack(spacing: 5) {
                        Text(model.models.first(where: { $0.id == model.settings.model })?.name ?? model.settings.model ?? "模型")
                        Image(pocket: "chevron.down").resizable().scaledToFit().frame(width: 12, height: 12)
                    }.font(PFont.labelSmall).foregroundStyle(PColor.muted).padding(.horizontal, 12).padding(.vertical, 7).pocketGlass(in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel("模型与思考")
            }.padding(.trailing, 4)
            VStack(spacing: 0) {
              ReferenceEditor(text: Binding(get: { model.draft }, set: model.updateDraft), placeholder: "给 Codex 发消息",
                              references: model.draftReferences, onReferenceEdit: { [selection = model.selection] text, edit in
                                  guard model.selection == selection else { return }
                                  model.updateReferenceText(text, edit: edit)
                              })
                  .id(model.selection).padding(.horizontal, 12).padding(.top, 6)
                  .accessibilityIdentifier("conversation-composer")
              HStack(spacing: 2) {
                Menu {
                    Button("附加图片或文本", systemImage: "paperclip") { importing = true }
                    Button("引用灵感", systemImage: "lightbulb") { references = true }
                    Button("引用文件、技能或插件", systemImage: "at") {
                        do { referenceCatalog = try model.referenceContext() }
                        catch { model.error = PocketModel.friendly(error) }
                    }
                    Button("模型与思考", systemImage: "slider.horizontal.3") { controls = true }
                } label: { Image(pocket: "plus").resizable().scaledToFit().frame(width: 22, height: 22).frame(width: 48, height: 48) }.accessibilityLabel("添加与设置")
                Button { permissions = true } label: {
                    Image(pocket: "checkmark.shield").resizable().scaledToFit().frame(width: 21, height: 21).frame(width: 48, height: 48)
                }.accessibilityLabel("会话权限")
                Spacer(minLength: 0)
                if model.timeline.activeTurn != nil {
                    Button { model.run("stop") { try await model.stopTurn() } } label: {
                        Image(pocket: "stop.circle").resizable().scaledToFit().frame(width: 22, height: 22).frame(width: 48, height: 48)
                    }.accessibilityLabel("停止")
                }
                Button { model.run("send") { try await model.send() } } label: {
                    Image(pocket: model.timeline.activeTurn == nil ? "arrow.up" : "plus").resizable().scaledToFit().frame(width: 22, height: 22)
                        .foregroundStyle(PColor.onSolid).frame(width: 38, height: 38).background(PColor.solid, in: Circle()).frame(width: 48, height: 48)
                }.disabled(!model.canSend || (model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.attachmentInputs.isEmpty) || model.busy.contains("send"))
                    .accessibilityLabel(model.timeline.activeTurn == nil ? "发送" : "加入队列")
              }.buttonStyle(.plain).foregroundStyle(PColor.ink).padding(.horizontal, 4).frame(minHeight: 56)
            }.pocketGlass(in: RoundedRectangle(cornerRadius: 28), dense: true)
            if model.timeline.activeTurn != nil, !model.draft.isEmpty { Button("立即引导这一轮") { model.run("send") { try await model.send(steer: true) } }.font(PFont.bodySmall).disabled(!model.canSend || !model.supports("turn/steer")) }
        }.padding(.horizontal, 16).padding(.vertical, 8)
    }
}

struct TimelineRow: View {
    @EnvironmentObject private var model: PocketModel
    let item: TimelineItem
    @State private var expanded = false
    var body: some View {
        if model.edit?.item.id == item.id { InlineEditView() }
        else if item.kind == "userMessage" {
            HStack { Spacer(minLength: 30); VStack(alignment: .leading, spacing: 10) { ReferenceMessage(text: StashText.displayed(item.text)); ConversationImages(item: item, chat: model.selected) }.padding(15).background(PColor.fill, in: RoundedRectangle(cornerRadius: 21)) }
                .contextMenu { Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = StashText.displayed(item.text) }; if model.supports("thread/edit/prepare") { Button("编辑", systemImage: "pencil") { model.run("prepare-edit") { try await model.prepareEdit(item) } }.disabled(model.timeline.activeTurn != nil) } }
        } else if item.kind == "agentMessage" || item.kind == "plan" {
            MarkdownView(text: item.text.replacingOccurrences(of: #"(?m)^::browser-complete\{[^\n]*\}\s*$"#, with: "", options: .regularExpression))
                .contextMenu { Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = item.text } }
        } else if item.isViewedGallery {
            ViewedImageRecord(item: item, chat: model.selected)
        } else if !item.text.isEmpty || !item.diff.isEmpty || !item.media.isEmpty || item.kind == "mcpToolCall" {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 10) {
                    if !item.diff.isEmpty { CodeBlock(text: item.diff, language: "diff") }
                    else if !item.text.isEmpty { if item.kind == "commandExecution" { CodeBlock(text: item.text, language: "shell") } else { MarkdownView(text: item.text) } }
                    ConversationImages(item: item, chat: model.selected)
                }.padding(.top, 10)
            } label: {
                HStack(spacing: 9) { if !item.complete { QuietWorking() } else { Image(pocket: item.kind == "fileChange" ? "doc.text" : item.kind == "reasoning" ? "sparkle" : "terminal").font(PFont.bodySmall) }; Text((item.raw["status"].string == "failed" ? "没成功 · " : "") + item.activityTitle).font(PFont.bodySmall) }.foregroundStyle(PColor.muted)
            }.tint(PColor.muted)
        }
    }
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
        VStack(alignment: .leading, spacing: 7) {
            Text(text).textSelection(.enabled)
            ForEach(StashText.markers(text), id: \.self) { id in
                if let found = model.notes.first(where: { $0.id == id }) { Button { note = found } label: { PocketLabel(found.title, icon: "lightbulb").font(PFont.bodySmall).padding(8).background(PColor.accentSoft, in: Capsule()) } }
            }
        }.sheet(item: $note) { found in NavigationStack { StashEditorView(noteID: found.id) } }
    }
}

struct QueueView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var editing: JSON?
    @State private var text = ""
    var body: some View {
        PSection("接下来") {
            ForEach(model.queue, id: \.["id"]) { entry in
                VStack(alignment: .leading, spacing: 8) {
                    Text(entry["input"].array.filter { $0["type"].string == "text" }.map { $0["text"].string }.joined(separator: "\n")).lineLimit(4)
                    HStack {
                        Button("编辑") { editing = entry; text = entry["input"].array.filter { $0["type"].string == "text" }.map { $0["text"].string }.joined(separator: "\n") }
                        Menu {
                            if model.timeline.activeTurn != nil, model.supports("turn/steer") { Button("立即引导") { model.run("queue") { try await model.steerQueued(entry["id"].string) } } }
                            if model.supports("thread/queue/reorder") { Button("上移") { model.run("queue") { try await model.moveQueued(entry["id"].string, delta: -1) } }; Button("下移") { model.run("queue") { try await model.moveQueued(entry["id"].string, delta: 1) } } }
                        } label: { Image(pocket: "arrow.up.arrow.down").frame(width: 44, height: 44) }
                        Spacer(); Button("移除", role: .destructive) { model.run("queue") { try await model.queueAction("thread/queue/delete", id: entry["id"].string) } }
                    }.font(PFont.bodySmall)
                }.padding(16)
            }
        }.sheet(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            NavigationStack { VStack { TextEditor(text: $text).padding(); Button("保存") { guard let editing else { return }; model.run("queue") { try await model.queueAction("thread/queue/update", id: editing["id"].string, text: text); self.editing = nil } }.buttonStyle(PocketButtonStyle(primary: true)).padding() }.pocketNavigation(title: "编辑排队消息") }
        }
    }
}

struct ConversationControls: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    @State private var modelPicker = false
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
