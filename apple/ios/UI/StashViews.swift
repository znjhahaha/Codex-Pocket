import SwiftUI
import PocketCore
import UniformTypeIdentifiers
import AVFoundation
import QuickLook

struct StashHomeView: View {
    @State private var choosingProject = false
    @State private var confirmMerge = false
    @State private var homeScreenHelp = false
    @State private var controlCenterHelp = false
    @EnvironmentObject private var model: PocketModel
    private var motion = PocketMotionPolicy()
    @State private var quick = ""
    @State private var todo = false
    @State private var search = ""
    @State private var searching = false
    @State private var tag = ""
    @State private var todoOnly = false
    @State private var showFinished = false
    @State private var selectedIDs: Set<Int> = []
    @State private var removed: [StashNote] = []
    @State private var deletion: Task<Void, Never>?
    @State private var editing: Int?
    @State private var quickTaps = 0
    @State private var quickExpandTaps = 0
    @State private var quickSaveTaps = 0
    @State private var now = Date()
    @AppStorage("stash-welcomed", store: UserDefaults(suiteName: AppStorageLocation.group)) private var welcomed = false
    @AppStorage("stash-reminders-deferred", store: UserDefaults(suiteName: AppStorageLocation.group)) private var deferredReminders = 0
    @AppStorage("stash-reminders-scheduled", store: UserDefaults(suiteName: AppStorageLocation.group)) private var scheduledReminders = 0
    private var shown: [StashNote] { model.notes.filter { note in !removed.contains(where: { $0.id == note.id }) && (!searching || search.isEmpty || note.body.localizedCaseInsensitiveContains(search)) && (tag.isEmpty || note.tags.contains(tag)) && (!todoOnly || (!note.done && note.tasks.contains(where: { !$0.done }))) } }
    private var openTasks: Int { model.notes.filter { !$0.done }.flatMap(\.tasks).filter { !$0.done }.count }
    private var summary: String {
        if model.notes.isEmpty { return "想到就记，离线也能用" }
        if todoOnly { return openTasks > 0 ? "只看待办 · \(openTasks) 项" : "待办都做完了" }
        return "\(model.notes.filter { !$0.done }.count) 条未完成" + (openTasks > 0 ? " · \(openTasks) 项待办" : "")
    }
    private var groups: [(String, [StashNote])] {
        StashPresentation.groups(shown, now: now)
    }
    init() {}
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !selectedIDs.isEmpty {
                    HStack(spacing: 0) {
                        PocketIconButton(icon: "Close", label: "取消选择") { selectedIDs = [] }
                        Text("已选 \(selectedIDs.count) 条").pocketText(PType.titleSmall).frame(maxWidth: .infinity, alignment: .leading)
                        PocketIconButton(icon: "PushPin", label: "置顶或取消置顶") {
                            let notes = model.notes.filter { selectedIDs.contains($0.id) }, pin = !model.notes.filter { selectedIDs.contains($0.id) }.allSatisfy(\.pinned)
                            model.run { for var note in notes { note.pinned = pin; try await model.saveNote(note) } }
                        }
                        PocketIconButton(icon: "Folder", label: "关联项目") { choosingProject = true }
                        PocketIconButton(icon: "CallSplit", label: "合并") { confirmMerge = true }.disabled(selectedIDs.count < 2)
                        PocketIconButton(icon: "DeleteOutline", label: "删除") { scheduleDelete(model.notes.filter { selectedIDs.contains($0.id) }); selectedIDs = [] }
                            .foregroundStyle(PColor.danger).accessibilityIdentifier("stash-delete")
                    }.padding(.horizontal, 2).padding(.vertical, 4)
                } else if searching {
                    HStack(spacing: 8) {
                        Image(pocket: "magnifyingglass").resizable().scaledToFit().frame(width: 18, height: 18)
                        TextField("搜索灵感", text: $search).pocketTextField(bare: true).accessibilityIdentifier("stash-search")
                        if !search.isEmpty { PocketIconButton(icon: "xmark", label: "清除搜索") { search = "" } }
                    }.padding(.leading, 14).frame(minHeight: 48).pocketPanel().padding(.horizontal, 6).padding(.vertical, 4)
                }
                if !welcomed {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("想到就记").pocketText(PType.titleSmall)
                        Text("在下面写一句，发出去就存好了，不用起标题，也不用想放哪里。之后可以让电脑上的 Codex 帮你说清楚，再交给某个项目去做。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                        Text("不打开 Pocket 也能记：把小组件放到桌面，或者用控制中心按钮、别的 App 的“分享”。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                        AssistantStarterLayout(spacing: 8) {
                            Button("添加到桌面") { homeScreenHelp = true }
                                .accessibilityIdentifier("stash-add-widget")
                            Button("添加控制中心") { controlCenterHelp = true }
                                .accessibilityIdentifier("stash-add-control")
                            Button("知道了") { welcomed = true }
                                .accessibilityIdentifier("stash-welcome-dismiss")
                        }.buttonStyle(PocketButtonStyle(kind: .secondary))
                    // StashWelcome's Column(16) is inside PCard's default padding(16).
                    }.padding(32).frame(maxWidth: .infinity, alignment: .leading)
                        .background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.card)).padding(6)
                }
                if shown.isEmpty {
                    VStack(spacing: 8) {
                        PocketGlyph(icon: "Lightbulb", size: 28)
                        Text(model.notes.isEmpty ? "还没有灵感，在下面写一句试试" : todoOnly && search.isEmpty && tag.isEmpty ? "待办都做完了" : "没有符合条件的灵感").pocketText(PType.body)
                    }.foregroundStyle(PColor.muted).frame(maxWidth: .infinity).padding(.vertical, 48).accessibilityIdentifier("stash-empty")
                }
                if deferredReminders > 0 {
                    Text("已安排 \(scheduledReminders) 个提醒，还有 \(deferredReminders) 个待安排。回到 Pocket 时会继续补上。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                }
                let tags = Array(Set(model.notes.flatMap(\.tags))).sorted()
                if searching && !tags.isEmpty {
                    ScrollView(.horizontal) { HStack { Button("全部") { tag = "" }; ForEach(tags, id: \.self) { value in Button("#\(value)") { tag = tag == value ? "" : value }.foregroundStyle(tag == value ? PColor.accent : PColor.muted) } }.pocketText(PType.bodySmall).buttonStyle(PocketButtonStyle()) }.scrollIndicators(.hidden)
                }
                ForEach(groups, id: \.0) { name, notes in
                    Text(name).pocketText(PType.labelSmall).foregroundStyle(PColor.muted).padding(.leading, 20).padding(.top, 12).padding(.bottom, 2).accessibilityAddTraits(.isHeader)
                    ForEach(notes) { note in card(note) }
                }
                if shown.contains(where: \.done) {
                    Button { withAnimation(motion.animation(PocketMotion.unfold)) { showFinished.toggle() } } label: {
                        HStack {
                            PRow(title: showFinished ? "收起已完成" : "已完成 · \(shown.filter(\.done).count)", icon: "checkmark.circle", chevron: false)
                            Image(pocket: showFinished ? "chevron.up" : "chevron.down").resizable().scaledToFit().frame(width: 16, height: 16).padding(.trailing, 14)
                        }
                    }.buttonStyle(.plain).padding(6).accessibilityIdentifier("stash-finished")
                    if showFinished {
                        Text("已完成的灵感").pocketText(PType.labelSmall).foregroundStyle(PColor.muted).padding(.leading, 20).padding(.top, 12).padding(.bottom, 2)
                        ForEach(shown.filter(\.done)) { note in card(note).transition(.opacity) }
                    }
                }
            }.padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 12).frame(maxWidth: 760).frame(maxWidth: .infinity)
                .animation(motion.animation(PocketMotion.state), value: shown.map { "\($0.id):\($0.done):\($0.pinned)" })
        }.scrollDismissesKeyboard(.interactively).pocketScreen().pocketHeader(back: false) {
            HStack(spacing: 10) {
                Text("灵感").pocketText(PType.titleLarge).accessibilityAddTraits(.isHeader)
                Text(summary).pocketText(PType.bodySmall).foregroundStyle(PColor.muted).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.horizontal, 16).frame(minHeight: 48).pocketGlass(in: Capsule()).accessibilityIdentifier("stash-header")
        } trailing: {
                    if openTasks > 0 || todoOnly { PocketIconButton(icon: "checklist", label: todoOnly ? "显示全部灵感" : "只看未完成待办") { todoOnly.toggle() }
                        .foregroundStyle(todoOnly ? PColor.accent : PColor.ink).accessibilityIdentifier("stash-todo-toggle")
                    }
                    PocketIconButton(icon: searching ? "xmark" : "magnifyingglass", label: searching ? "收起搜索" : "搜索灵感") { searching.toggle() }
                        .accessibilityIdentifier("stash-search-toggle")
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 6) {
                    if !removed.isEmpty { HStack { Text("已删除 \(removed.count) 条灵感").pocketText(PType.bodySmall).foregroundStyle(PColor.muted); Spacer(); Button("撤销") { deletion?.cancel(); removed = [] }.frame(minHeight: 48) }.padding(.leading, 16).padding(.trailing, 6).background(PColor.fillStrong, in: RoundedRectangle(cornerRadius: 14)).accessibilityIdentifier("stash-undo") }
                    if selectedIDs.isEmpty {
                        if let query = StashPresentation.tagQuery(quick) {
                            ScrollView(.horizontal) { HStack(spacing: 6) { ForEach(StashPresentation.tagOptions(model.notes, query: query), id: \.self) { value in Button("#\(value)") { quick = String(quick.dropLast(query.count)) + value + " " }.pocketText(PType.labelSmall).padding(.horizontal, 12).padding(.vertical, 6).background(PColor.fill, in: Capsule()) } } }.scrollIndicators(.hidden).accessibilityIdentifier("stash-quick-tags")
                        }
                        HStack(alignment: .bottom, spacing: 0) {
                            Button { quickTaps += 1; todo.toggle() } label: {
                                PocketGlyph(icon: "Checklist", size: 20, trigger: quickTaps)
                                    .frame(width: 36, height: 36).background(todo ? PColor.accentSoft : .clear, in: Circle())
                                    .frame(width: 48, height: 48).foregroundStyle(todo ? PColor.accent : PColor.muted)
                            }.buttonStyle(StashQuickButtonStyle(pressedScale: 0.9)).accessibilityLabel("记为待办").accessibilityIdentifier("stash-quick-todo")
                                .animation(motion.animation(PocketMotion.color), value: todo)
                            TextField(todo ? "要做的事，一行一件" : "想到什么，记一笔", text: $quick, axis: .vertical).lineLimit(1...5).padding(.horizontal, 4).padding(.vertical, 11).pocketTextField(bare: true).accessibilityIdentifier("stash-quick-input")
                            if quick.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Button { quickExpandTaps += 1; capture(open: true) } label: {
                                    PocketGlyph(icon: "OpenInFull", size: 20, trigger: quickExpandTaps).foregroundStyle(PColor.ink).frame(width: 48, height: 48)
                                }.buttonStyle(StashQuickButtonStyle(pressedScale: 0.92)).accessibilityLabel("写一整页").accessibilityIdentifier("stash-quick-expand")
                            } else {
                                Button { quickSaveTaps += 1; capture() } label: {
                                    PocketGlyph(icon: "ArrowUpward", size: 18, trigger: quickSaveTaps).foregroundStyle(PColor.onSolid)
                                        .frame(width: 38, height: 38).background(PColor.solid, in: Circle()).frame(width: 48, height: 48)
                                }.buttonStyle(StashQuickButtonStyle(pressedScale: 0.9, highlight: false)).accessibilityLabel("保存灵感").accessibilityIdentifier("stash-save")
                            }
                        }.padding(4).background(PColor.surface, in: RoundedRectangle(cornerRadius: PRadii.panel))
                            .overlay { RoundedRectangle(cornerRadius: PRadii.panel).strokeBorder(PColor.line.opacity(0.7), lineWidth: 1) }
                    }
                }.padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8).background(PColor.background)
            }
            .navigationDestination(isPresented: Binding(get: { editing != nil || model.openNote != nil }, set: { if !$0 { editing = nil; model.openNote = nil } })) { if let id = editing ?? model.openNote { StashEditorView(noteID: id) } }
            .onChange(of: model.openCapture) { _, value in if value { model.openCapture = false; quick = "" } }
            .onChange(of: searching) { _, active in if !active { search = ""; tag = "" } }
            .onChange(of: todoOnly) { _, value in todo = value }
            .onChange(of: model.notes.map(\.id)) { _, ids in selectedIDs.formIntersection(ids) }
            .task { now = Date(); StashAIController.shared.bind(model) }
            .stashPlacementHelp(.homeScreen, isPresented: $homeScreenHelp)
            .stashPlacementHelp(.controlCenter, isPresented: $controlCenterHelp)
            .task(id: model.outbox.map { "\($0.id):\($0.state)" }) { do { try await model.synchronizeStashLinks() } catch { model.storageError = PocketModel.friendly(error) } }
            .pocketSheet(isPresented: $choosingProject) { NavigationStack { StashProjectPicker(selected: nil) { project in
                let ids = selectedIDs; choosingProject = false
                model.run { for var note in model.notes where ids.contains(note.id) { note.project = project; try await model.saveNote(note) } }
            } } }
            .pocketDialog("合并 \(selectedIDs.count) 条灵感", isPresented: $confirmMerge, confirm: "合并", message: "内容按编号顺序并入 #\(selectedIDs.min() ?? 0)，图片和关联的会话一起带过去，其余几条随后删除。", onConfirm: {
                let ids = selectedIDs; model.run { editing = try await model.mergeStashNotes(ids); selectedIDs = [] }
            })
            .onDisappear { if !removed.isEmpty { let ids = removed.map(\.id); removed = []; deletion?.cancel(); model.run { for id in ids { try await model.deleteNote(id) } } } }
    }
    private func capture(open: Bool = false) { let text = quick; model.run("stash-capture") { let note = try await model.createNote(text, todo: todo); if quick == text { quick = "" }; now = Date(); if open { editing = note.id } } }
    private func card(_ note: StashNote) -> some View {
        let prose = StashPresentation.prose(note)
        let listed = StashPresentation.listedTasks(note, openOnly: todoOnly)
        let limit = todoOnly ? 8 : 6
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                let explicit = note.explicitTitle ?? ""
                if !prose.isEmpty || !explicit.isEmpty {
                    Text(explicit.isEmpty ? prose : explicit).pocketText(PType.body).foregroundStyle(PColor.ink).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                }
                let excerpt = explicit.isEmpty ? "" : prose
                if !excerpt.isEmpty { Text(excerpt).pocketText(PType.bodySmall).foregroundStyle(PColor.muted).lineLimit(2) }
                if !listed.isEmpty {
                    VStack(spacing: 0) {
                    ForEach(listed.prefix(limit)) { task in
                        HStack(spacing: 1) {
                            StashTaskBox(checked: task.done, label: task.done ? "取消完成：\(task.words)" : "完成：\(task.words)",
                                tap: { if !selectedIDs.isEmpty { toggleSelection(note.id) } else { var next = note; next.toggle(line: task.line); model.run { try await model.saveNote(next) } } },
                                hold: { toggleSelection(note.id) }, open: { activate(note.id) })
                                .accessibilityIdentifier("stash-task-\(note.id)-\(task.line)")
                            Text(task.words).strikethrough(task.done).pocketText(PType.body).foregroundStyle(task.done ? PColor.faint : PColor.ink).lineLimit(2)
                            Spacer(minLength: 0)
                            if let due = task.due, !task.done { StashDueLabel(date: due).padding(.leading, 8) }
                        }.padding(.leading, -10).frame(minHeight: 34)
                    }
                    }
                }
                if listed.count > limit { Text("还有 \(listed.count - limit) 项").pocketText(PType.caption).foregroundStyle(PColor.faint).padding(.leading, 29) }
                if !note.attachments.isEmpty { StashKeptPreview(attachments: note.attachments) }
                HStack(spacing: 6) {
                    if note.pinned { Image(pocket: "pin").resizable().scaledToFit().frame(width: 12, height: 12) }
                    Text(StashPresentation.whenWritten(note.created, now: now))
                    if let project = note.project { Text("· " + SessionsPresentation.pathName(project)) }
                    if ["ready", "doing"].contains(note.status) { Text(note.status == "ready" ? "已成需求" : "实施中").foregroundStyle(PColor.accent) }
                    if note.tasks.count > 1 { Text("· 待办 \(note.tasks.filter(\.done).count)/\(note.tasks.count)") }
                    if let due = note.remind, !note.done { StashDueLabel(date: due) }
                }.pocketText(PType.caption).foregroundStyle(PColor.faint).lineLimit(1)
            }.opacity(note.done ? 0.55 : 1).frame(maxWidth: .infinity, alignment: .leading)
            if !selectedIDs.isEmpty || !StashText.onlyTasks(note.body) || (!note.done && note.tasks.allSatisfy(\.done)) {
                Button { if !selectedIDs.isEmpty { toggleSelection(note.id) } else { var next = note; next.done.toggle(); model.run { try await model.saveNote(next) } } } label: {
                    StashCheckmark(checked: selectedIDs.isEmpty ? note.done : selectedIDs.contains(note.id), size: 22)
                        .frame(width: 48, height: 48).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(note.done ? "标为未完成" : "标为已完成")
                    .accessibilityIdentifier("stash-done-\(note.id)").onLongPressGesture { toggleSelection(note.id) }
            } else { Spacer().frame(width: 10) }
        }.padding(.leading, 14).padding(.trailing, 4).padding(.vertical, 12)
            .background(selectedIDs.contains(note.id) ? PColor.accentSoft.opacity(0.5) : PColor.surface, in: RoundedRectangle(cornerRadius: PRadii.card))
            .contentShape(RoundedRectangle(cornerRadius: PRadii.card))
            // Like Android combinedClickable, a short tap and a hold are one
            // recognizer. Stacked tap/long-press modifiers lost the card tap.
            .gesture(LongPressGesture().exclusively(before: TapGesture()).onEnded { result in
                switch result {
                case .first: toggleSelection(note.id)
                case .second: activate(note.id)
                }
            })
            .pocketMorphSource("stash:\(note.id)", radius: PRadii.card)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("stash-row-\(note.id)")
            .accessibilityAction { activate(note.id) }
            .accessibilityAction(named: "选择") { toggleSelection(note.id) }
            .transition(.opacity)
    }
    private func activate(_ id: Int) { if selectedIDs.isEmpty { editing = id } else { toggleSelection(id) } }
    private func toggleSelection(_ id: Int) { if !selectedIDs.insert(id).inserted { selectedIDs.remove(id) } }
    private func scheduleDelete(_ notes: [StashNote]) {
        deletion?.cancel(); removed += notes.filter { candidate in !removed.contains(where: { $0.id == candidate.id }) }
        deletion = Task {
            do { try await Task.sleep(for: .seconds(6)); let ids = removed.map(\.id); for id in ids { try await model.deleteNote(id) }; removed = [] }
            catch is CancellationError {} catch { model.error = PocketModel.friendly(error) }
        }
    }
}

/// StashQuickBar's controls keep the 48-point hit region without an extra surface.
private struct StashQuickButtonStyle: ButtonStyle {
    let pressedScale: CGFloat
    let highlight: Bool
    private var motion = PocketMotionPolicy()
    init(pressedScale: CGFloat, highlight: Bool = true) { self.pressedScale = pressedScale; self.highlight = highlight }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Circle().fill(PColor.ink.opacity(highlight && configuration.isPressed ? 0.08 : 0)))
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed && motion.allowed ? pressedScale : 1)
            .animation(motion.animation(configuration.isPressed ? PocketMotion.press : PocketMotion.release), value: configuration.isPressed)
    }
}

/// StashEditor.kt uses bare PIconButtons inside its own top and bottom rows.
private struct StashEditorIconButton: View {
    let icon: String
    let label: String
    let action: () -> Void
    @State private var taps = 0
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button { taps += 1; action() } label: {
            PocketGlyph(icon: icon, size: 20, trigger: taps)
                .foregroundStyle(enabled ? PColor.ink : PColor.muted.opacity(0.6))
                .frame(width: 48, height: 48).accessibilityHidden(true)
        }.buttonStyle(StashQuickButtonStyle(pressedScale: 0.92)).accessibilityLabel(label)
    }
}

struct NoteReferencePicker: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    let choose: (StashNote) -> Void
    @State private var search = ""
    private var notes: [StashNote] { model.notes.filter { !$0.done && (search.isEmpty || $0.body.localizedCaseInsensitiveContains(search)) } }
    var body: some View {
        PocketPage {
            HStack(spacing: 10) {
                Image(pocket: "magnifyingglass").resizable().scaledToFit().frame(width: 18, height: 18)
                TextField("找一条灵感", text: $search).pocketTextField(bare: true)
            }.padding(14).pocketPanel()
            if notes.isEmpty { PocketEmpty(icon: "lightbulb", title: search.isEmpty ? "还没有未完成的灵感" : "没有找到灵感", detail: "") }
            PSection {
                ForEach(notes) { note in
                    Button { choose(note) } label: { PRow(title: note.title, subtitle: "#\(note.id)", icon: "lightbulb", chevron: false) }
                }
            }
        }.pocketNavigation(title: "引用灵感")
    }
}
struct NoteSuggestions: View {
    @EnvironmentObject private var model: PocketModel
    var query: String = ""
    let choose: (StashNote) -> Void
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(model.notes.filter { !$0.done && !$0.body.isEmpty && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || String($0.id).hasPrefix(query)) }.prefix(6)) { note in
                    Button { choose(note) } label: {
                        HStack(spacing: 5) {
                            PocketGlyph(icon: "Lightbulb", size: 14)
                            Text("#\(note.id) \(String(note.title.prefix(18)))").pocketText(PType.labelSmall).lineLimit(1)
                        }.padding(.horizontal, 12).padding(.vertical, 6).background(PColor.fill, in: Capsule()).frame(minHeight: 48)
                    }.buttonStyle(PocketRowButtonStyle())
                }
            }
        }.scrollIndicators(.hidden)
    }
}

private struct StashTaskBox: View {
    let checked: Bool
    let label: String
    let tap: () -> Void
    let hold: () -> Void
    let open: () -> Void
    private static let touchSize = CGSize(width: 38, height: 34)
    var body: some View {
        StashCheckmark(checked: checked).frame(width: Self.touchSize.width, height: Self.touchSize.height).contentShape(Rectangle())
            .gesture(LongPressGesture().exclusively(before: SpatialTapGesture()).onEnded { result in
                switch result {
                case .first: hold()
                case .second(let event):
                    // SwiftUI can accept a touch beyond the drawn hit region.
                    // The 38-point region already includes Android's finger room;
                    // a touch past it belongs to the words/card, even for "first".
                    if CGRect(origin: .zero, size: Self.touchSize).contains(event.location) { tap() }
                    else { open() }
                }
            })
            .accessibilityElement().accessibilityLabel(label).accessibilityAddTraits(.isButton)
            .accessibilityValue(checked ? "已完成" : "未完成").accessibilityAction { tap() }
            .accessibilityAction(named: "选择") { hold() }
    }
}

private struct StashCheckmark: View {
    let checked: Bool
    let size: CGFloat
    private var motion = PocketMotionPolicy()
    init(checked: Bool, size: CGFloat = 18) { self.checked = checked; self.size = size }
    var body: some View {
        RoundedRectangle(cornerRadius: size * 7 / 22)
            .fill(checked ? PColor.solid : PColor.sunken)
            .overlay { RoundedRectangle(cornerRadius: size * 7 / 22).stroke(checked ? PColor.solid : PColor.faint, lineWidth: 1) }
            .overlay {
                StashCheckStroke().trim(to: checked ? 1 : 0)
                    .stroke(PColor.onSolid, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .animation(motion.animation(PocketMotion.state), value: checked)
            }.frame(width: size, height: size).accessibilityHidden(true)
            .animation(motion.animation(PocketMotion.color), value: checked)
    }
}

/// The PCheck path in PInputs.kt, scaled from its original 24-point coordinates.
private struct StashCheckStroke: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = rect.width / 24
        return Path { path in
            path.move(to: CGPoint(x: rect.minX + 6 * unit, y: rect.minY + 12.5 * unit))
            path.addLine(to: CGPoint(x: rect.minX + 10.2 * unit, y: rect.minY + 16.5 * unit))
            path.addLine(to: CGPoint(x: rect.minX + 18 * unit, y: rect.minY + 8 * unit))
        }
    }
}

private struct StashDueLabel: View {
    let date: Date
    var body: some View {
        HStack(spacing: 3) {
            Image(pocket: "bell").resizable().scaledToFit().frame(width: 12, height: 12)
            Text(StashReminderPresentation.label(date, now: Date()))
        }.pocketText(PType.caption).foregroundStyle(date < Date() ? PColor.danger : PColor.muted).lineLimit(1)
    }
}

private struct StashKeptPreview: View {
    let attachments: [StashAttachment]
    var body: some View {
        HStack(spacing: 6) {
            ForEach(attachments.filter(\.image).prefix(3)) { attachment in StashPictureThumbnail(attachment: attachment) }
            if attachments.filter(\.image).count > 3 { Text("+\(attachments.filter(\.image).count - 3)").pocketText(PType.caption) }
            ForEach(attachments.filter { !$0.image }.prefix(2)) { attachment in
                PocketLabel(attachment.name, icon: attachment.audio ? "mic" : "link")
                    .pocketText(PType.caption).lineLimit(1).padding(.horizontal, 8).padding(.vertical, 5)
                    .background(PColor.sunken, in: RoundedRectangle(cornerRadius: 8))
            }
            if attachments.filter({ !$0.image }).count > 2 { Text("+\(attachments.filter { !$0.image }.count - 2)").pocketText(PType.caption) }
        }.foregroundStyle(PColor.muted).padding(.top, 2)
    }
}

private struct StashPictureThumbnail: View {
    @EnvironmentObject private var model: PocketModel
    let attachment: StashAttachment
    @State private var picture: UIImage?
    var body: some View {
        Group {
            if let picture { Image(uiImage: picture).resizable().scaledToFill() }
            else { Image(pocket: "photo").resizable().scaledToFit().padding(15) }
        }.frame(width: 52, height: 52).background(PColor.sunken).clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityLabel(attachment.name)
            .task(id: attachment.path) {
                if let url = try? await model.store?.assetURL(attachment.path) { picture = UIImage(contentsOfFile: url.path) }
            }
    }
}

struct StashEditorView: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.pocketBackAction) private var backAction
    private var dismiss = PocketDismiss()
    let noteID: Int
    @State private var bodyText = ""
    @State private var titleText = ""
    @State private var titled = false
    @State private var choosingProject = false
    @State private var implementing = false
    @State private var creatingConversation = false
    @State private var implementWorktree = false
    @State private var importing = false
    @State private var reminding = false
    @State private var remindLine: Int?
    @State private var remindDate = Date().addingTimeInterval(3600)
    @State private var preview: URL?
    @State private var editingMarkdown = false
    @State private var sharing = false
    @State private var shareText = ""
    @StateObject private var audio = NoteAudio()
    @StateObject private var dictation = StashDictation()
    @ObservedObject private var ai = StashAIController.shared
    @State private var consumedAI: UUID?
    @State private var loadedEditor = false
    @State private var insertion: StashInsertionAnchor?
    @State private var linkSelection: NSRange?
    @State private var inputFocus: StashInputFocus?
    @State private var savingRecordings = false
    @State private var saveTask: Task<Void, Never>?
    @State private var imagePicking = false
    @State private var camera = false
    @State private var pendingImages: [UIImage] = []
    @State private var savingImages = false
    private var motion = PocketMotionPolicy()
    private var note: StashNote? { model.notes.first { $0.id == noteID } }
    private var tasks: [StashTask] { StashText.tasks(bodyText) }
    private var fields: [StashEditorField] { StashEditorText.fields(bodyText) }
    init(noteID: Int) { self.noteID = noteID }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if titled || !titleText.isEmpty {
                    TextField("标题", text: Binding(get: { titleText }, set: {
                        titleText = $0.replacingOccurrences(of: "\n", with: " ")
                        ai.edited(noteID, body: bodyText, title: titleText)
                    })).pocketText(PType.titleLarge).padding(.vertical, 6).accessibilityIdentifier("stash-title")
                }
                if let project = note?.project { Text("@" + SessionsPresentation.pathName(project)).pocketText(PType.bodySmall).foregroundStyle(PColor.muted).padding(.bottom, 8) }
                if editingMarkdown {
                    StashTextInput(readText: { bodyText }, placeholder: "编辑 Markdown", fieldID: "markdown", monospaced: true, focus: inputFocus,
                        edit: { text, selection in bodyText = text; ai.edited(noteID, body: bodyText, title: titleText); rememberSelection(selection); inputFocus = nil },
                        selection: { rememberSelection($0); inputFocus = nil }).frame(minHeight: 380)
                }
                else {
                    ForEach(fields) { field in
                        if field.kind == .attachment, let attachment = StashText.attachments(field.text).first {
                            StashAttachmentView(attachment: attachment, open: { url in preview = url }, remove: {
                                bodyText = StashPresentation.removingAttachment(attachment.path, from: bodyText)
                            })
                        } else if field.kind == .task, let task = tasks.first(where: { $0.line == field.firstLine }) {
                            HStack(alignment: .top, spacing: 1) {
                                Button { bodyText = StashText.toggle(bodyText, line: field.firstLine) } label: { StashCheckmark(checked: task.done).frame(width: 28, height: 26) }
                                    .buttonStyle(.plain).accessibilityLabel(task.done ? "取消完成：\(task.words)" : "完成：\(task.words)")
                                fieldInput(field, placeholder: "待办", completed: task.done)
                                if let due = task.due {
                                    Button { remindLine = field.firstLine; remindDate = due; reminding = true } label: { StashDueLabel(date: due) }.buttonStyle(.plain)
                                }
                            }.padding(.leading, -5)
                        } else {
                            fieldInput(field, placeholder: bodyText.isEmpty ? "想到什么，记一笔" : "")
                                .overlay(alignment: .topLeading) { if bodyText.isEmpty { Text("想到什么，记一笔").pocketText(PType.body).foregroundStyle(PColor.muted).allowsHitTesting(false) } }
                                .frame(minHeight: field.id == fields.last?.id ? 180 : nil, alignment: .topLeading)
                        }
                    }
                }
                noteLinks
                ForEach(note?.links ?? []) { link in
                    Button { if let chat = model.chats.first(where: { $0.id == link.chat }) { model.run { try await model.open(chat) } } } label: {
                        PRow(title: model.chats.first { $0.id == link.chat }?.title ?? link.title, subtitle: [SessionsPresentation.pathName(link.project), link.last].filter { !$0.isEmpty }.joined(separator: " · "), icon: "ChatBubbleOutline")
                    }.disabled(!model.chats.contains { $0.id == link.chat })
                }
                if !audio.pending.isEmpty {
                    HStack { Text("已保留 \(audio.pending.count) 段录音"); Spacer(); Button(savingRecordings ? "正在保存…" : "存入灵感") { saveRecordings() }.disabled(savingRecordings) }
                        .pocketText(PType.bodySmall).padding().background(PColor.sunken, in: RoundedRectangle(cornerRadius: 14))
                }
                if let message = audio.message { Text(message).pocketText(PType.bodySmall).foregroundStyle(PColor.muted) }
                if let message = dictation.message { Text(message).pocketText(PType.bodySmall).foregroundStyle(PColor.muted) }
            }.padding(.horizontal, 20).padding(.bottom, 24).frame(maxWidth: 760).frame(maxWidth: .infinity)
        }.scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let message = ai.messages.last(where: { $0.note == noteID }) {
                    HStack(spacing: 8) {
                        Text(message.text).pocketText(PType.bodySmall).frame(maxWidth: .infinity, alignment: .leading)
                        Button("知道了") { ai.dismiss(message.id) }.buttonStyle(PocketButtonStyle())
                    }.padding(.horizontal, 16).padding(.vertical, 8).background(PColor.sunken)
                }
            }
            .pocketScreen().safeAreaInset(edge: .bottom, spacing: 0) { editorTools }
            .pocketHeader(back: false, horizontal: 8, top: 6, bottom: 6) {
                HStack(spacing: 4) {
                    StashEditorIconButton(icon: "ArrowBack", label: "返回灵感") {
                        if let backAction { backAction() } else { dismiss() }
                    }.accessibilityIdentifier("pocket-back")
                    Text(editorAbout).pocketText(PType.bodySmall).foregroundStyle(PColor.muted).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .ignore).accessibilityLabel(note?.title ?? "灵感")
                        .accessibilityIdentifier("pocket-navigation-title")
                    Button(action: toggleDone) {
                        StashCheckmark(checked: note?.done == true, size: 22)
                            .frame(width: 48, height: 48).contentShape(Rectangle())
                    }.buttonStyle(StashQuickButtonStyle(pressedScale: 0.92))
                        .accessibilityLabel(note?.done == true ? "标为未完成" : "标为已完成")
                        .accessibilityValue(note?.done == true ? "已完成" : "未完成")
                        .accessibilityIdentifier("stash-editor-done")
                    PocketActionMenu(title: "灵感工具", identifier: "stash-editor-menu", actions: menuActions, width: 240).frame(width: 48, height: 48)
                }
            } trailing: { EmptyView() }
            .task {
                ai.bind(model)
                bodyText = note?.body ?? ""
                titleText = note?.explicitTitle ?? ""
                loadedEditor = true; consumedAI = ai.changes[noteID]?.id
                ai.edited(noteID, body: bodyText, title: titleText)
                do {
                    guard let store = model.store else { throw PocketError.storage("unavailable") }
                    let root = await store.root
                    try audio.recover(noteID: noteID, storeRoot: root)
                    saveRecordings()
                } catch { model.storageError = PocketModel.friendly(error) }
            }
            .onChange(of: bodyText) { _, _ in
                guard loadedEditor else { return }
                ai.edited(noteID, body: bodyText, title: titleText)
                saveTask?.cancel()
                guard !savingRecordings else { return }
                saveTask = Task { do { try await Task.sleep(for: .milliseconds(350)); try await persist() } catch is CancellationError {} catch { model.storageError = PocketModel.friendly(error) } }
            }
            .onChange(of: titleText) { _, value in
                guard loadedEditor else { return }
                titleText = value.replacingOccurrences(of: "\n", with: " ")
                ai.edited(noteID, body: bodyText, title: titleText)
                saveTask?.cancel(); saveTask = Task { do { try await Task.sleep(for: .milliseconds(350)); try await persist() } catch is CancellationError {} catch { model.storageError = PocketModel.friendly(error) } }
            }
            .onChange(of: ai.changes[noteID]) { _, _ in adoptAI() }
            .pocketSheet(isPresented: $choosingProject) { NavigationStack { StashProjectPicker(selected: note?.project) { path in model.run { try await persist(); if var next = note { next.project = path; try await model.saveNote(next) }; choosingProject = false } } } }
            .pocketSheet(isPresented: $implementing) { NavigationStack { if let note { StashImplementationSheet(note: note) { worktree in model.run { try await persist(); implementWorktree = worktree; implementing = false; creatingConversation = true } } } } }
            .navigationDestination(isPresented: $creatingConversation) {
                CreateConversationView(initialDirectory: note?.project ?? "") { chat in try await model.stageStashImplementation(noteID, worktree: implementWorktree, chat: chat) }
            }
            .onChange(of: audio.recording) { wasRecording, isRecording in if wasRecording && !isRecording { saveRecordings() } }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { saveRecordings() }
                else {
                    if dictation.listening || phase == .background { dictation.stop() }
                    if audio.recording || audio.playing || phase == .background { audio.stopAll() }
                    saveTask?.cancel()
                    if !savingRecordings { Task { do { try await persist() } catch { model.storageError = PocketModel.friendly(error) } } }
                }
            }
            .onDisappear {
                dictation.stop(); audio.stopAll(); saveTask?.cancel()
                if !audio.pending.isEmpty { saveRecordings() }
                else if !savingRecordings { Task { do { try await persist(); ai.closeEditor(noteID) } catch { model.storageError = PocketModel.friendly(error) } } }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .audio, .data], allowsMultipleSelection: true) { result in model.run("stash-attach") { try await persist(); for url in try result.get() { try await model.attachToNote(noteID, url: url) }; bodyText = note?.body ?? bodyText } }
            .pocketSheet(isPresented: $reminding, fraction: 0.86) {
                NavigationStack {
                    StashReminderView(subject: tasks.first { $0.line == remindLine }?.words ?? note?.title ?? "灵感",
                        current: remindLine == nil ? note?.remind : tasks.first { $0.line == remindLine }?.due) { date in
                        model.run("reminder") {
                            if date != nil { try await ReminderService.authorize() }
                            if let line = remindLine { bodyText = StashText.remind(bodyText, line: line, at: date); try await persist() }
                            else if var next = note { next.remind = date; try await model.saveNote(next) }
                            reminding = false
                        }
                    }
                }
            }
            .quickLookPreview($preview)
            .sheet(isPresented: $sharing) { PocketTextShare(text: shareText) }
            .sheet(isPresented: $imagePicking) { StashImagePicker(camera: false) { image in keepImage(image) } }
            .sheet(isPresented: $camera) { StashImagePicker(camera: true) { image in keepImage(image) } }
    }
    @ViewBuilder private var editorTools: some View {
        VStack(spacing: 0) {
        let pending = ai.pending(noteID)
        if !pending.isEmpty {
            HStack(spacing: 6) {
                if model.stashAIAvailable { StashAISpinner(size: 12, stroke: 1.5) }
                Text(pending.map { $0.action.label }.joined(separator: "、") + (model.stashAIAvailable ? "：电脑处理中，期间改动正文会让结果作废" : "：电脑上线后执行"))
                    .pocketText(PType.caption).foregroundStyle(PColor.muted).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                if let cancellable = pending.first(where: { $0.id != ai.running }) {
                    Button("取消") { model.run("stash-ai-cancel") { try await ai.cancel(cancellable.id) } }.buttonStyle(PocketButtonStyle())
                }
            }.padding(.horizontal, 20).padding(.vertical, 2).accessibilityIdentifier("stash-ai-pending")
        }
        if let selection = linkSelection, selection.length > 0 {
            HStack(spacing: 0) {
                ForEach([("加粗", "**"), ("代码", "`"), ("删除线", "~~")], id: \.0) { title, marker in
                    Button(title) { wrapSelection(marker) }.buttonStyle(PocketButtonStyle())
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 8).accessibilityIdentifier("stash-format")
        }
        if audio.recording || dictation.listening || dictation.starting {
            StashVoiceControls(audio: audio, dictation: dictation, done: {
                if audio.recording { finishRecording() } else { dictation.stop() }
            }, cancel: {
                if audio.recording { audio.discardCapture() } else { dictation.stop() }
            }).padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 8).background(PColor.background)
        } else {
            HStack(spacing: 0) {
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        StashAIMenuButton(ai: ai, model: model, note: noteID,
                            written: !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                            selected: (linkSelection?.length ?? 0) > 0, run: requestAI, undo: undoAI)
                        StashEditorIconButton(icon: "Checklist", label: "待办") { addTaskAtCaret() }.accessibilityIdentifier("stash-task")
                        StashEditorIconButton(icon: "NotificationsNone", label: "提醒我") {
                            let caret = linkSelection?.location ?? bodyText.utf16.count
                            remindLine = fields.first { $0.kind == .task && $0.contains(caret) }?.firstLine
                            remindDate = tasks.first { $0.line == remindLine }?.due ?? note?.remind ?? Date().addingTimeInterval(3600)
                            reminding = true
                        }.disabled(bodyText.isEmpty && titleText.isEmpty).accessibilityIdentifier("stash-remind-open")
                        PocketActionMenu(title: "用说的", identifier: "stash-voice", actions: voiceActions, icon: "Mic", width: 260, alignStart: true, below: false).frame(width: 48, height: 48)
                        PocketActionMenu(title: "添加", identifier: "stash-add", actions: addActions, icon: "Add", width: 220, alignStart: true, below: false).frame(width: 48, height: 48)
                    }
                }.scrollIndicators(.hidden)
                Button { implementing = true } label: { PocketLabel("实施", icon: "PlayCircle") }
                    .buttonStyle(PocketButtonStyle(primary: true)).disabled(bodyText.isEmpty && titleText.isEmpty).padding(.leading, 6).accessibilityIdentifier("stash-implement")
            }.padding(.leading, 6).padding(.trailing, 12).padding(.top, 2).padding(.bottom, 8).background(PColor.background)
                .accessibilityElement(children: .contain).accessibilityIdentifier("stash-tools")
        }
        }.background(PColor.background)
    }

    private var editorAbout: String {
        var words = ["#\(noteID)"]
        if let note {
            words.append(StashPresentation.whenWritten(note.created, now: Date()))
            if note.status == "ready" { words.append("已成需求") }
            if note.status == "doing" { words.append("实施中") }
            if note.pinned { words.append("已置顶") }
            if let remind = note.remind { words.append("提醒 " + StashReminderPresentation.label(remind, now: Date())) }
        }
        return words.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private func toggleDone() {
        let finished = note?.done != true
        saveTask?.cancel()
        model.run("stash-done") {
            if var saved = try await persist() { saved.status = finished ? "done" : "collect"; try await model.saveNote(saved) }
        }
    }

    private func requestAI(_ action: StashAIAction) {
        let selection = linkSelection
        saveTask?.cancel()
        model.run("stash-ai-enqueue") {
            if let saved = try await persist() { try await ai.enqueue(note: saved, action: action, selection: selection) }
        }
    }
    private func undoAI() {
        adoptAI()
        ai.edited(noteID, body: bodyText, title: titleText)
        guard ai.undoHistory[noteID] != nil else { return }
        saveTask?.cancel()
        model.run("stash-ai-undo") { try await ai.undo(noteID); adoptAI() }
    }
    private func adoptAI() {
        guard loadedEditor, let change = ai.changes[noteID], consumedAI != change.id else { return }
        consumedAI = change.id
        guard bodyText == change.before.body, titleText == (change.before.explicitTitle ?? "") else { return }
        saveTask?.cancel()
        bodyText = change.after.body; titleText = change.after.explicitTitle ?? ""
        ai.edited(noteID, body: bodyText, title: titleText)
        focusSelection(NSRange(location: min(linkSelection?.location ?? bodyText.utf16.count, bodyText.utf16.count), length: 0))
    }
    private func wrapSelection(_ marker: String) {
        guard let selection = linkSelection, selection.length > 0, Range(selection, in: bodyText) != nil else { return }
        let selected = (bodyText as NSString).substring(with: selection)
        bodyText = (bodyText as NSString).replacingCharacters(in: selection, with: marker + selected + marker)
        focusSelection(NSRange(location: selection.location, length: selection.length + marker.utf16.count * 2))
    }

    private func addTaskAtCaret() {
        let offset = linkSelection?.location ?? bodyText.utf16.count
        let source = bodyText as NSString, line = source.lineRange(for: NSRange(location: min(offset, source.length), length: 0))
        if let field = fields.first(where: { $0.kind == .task && $0.contains(offset) }) {
            focusSelection(NSRange(location: field.contentRange.location, length: 0)); return
        }
        bodyText = source.replacingCharacters(in: NSRange(location: line.location, length: 0), with: "- [ ] ")
        focusSelection(NSRange(location: offset + 6, length: 0))
    }
    private func sendToAssistant() {
        saveTask?.cancel(); model.run { try await persist(); model.updateAssistantDraft("[Stash #\(noteID)]"); model.tab = 2 }
    }
    private var voiceActions: [PocketMenuAction] {
        [PocketMenuAction("录音", icon: "Mic", enabled: !audio.starting && !savingRecordings) { dictation.stop(); model.run("record") { try await audio.start() } },
         PocketMenuAction("语音转文字", icon: "Edit", enabled: !audio.recording && !audio.starting) { Task { await dictation.start { words in insertDictation(words) } } }]
    }
    private var addActions: [PocketMenuAction] {
        [PocketMenuAction("图片", icon: "Image") { imagePicking = true },
         PocketMenuAction("拍照", icon: "PhotoCamera", enabled: UIImagePickerController.isSourceTypeAvailable(.camera)) { camera = true },
         PocketMenuAction("文件", icon: "Link") { importing = true },
         PocketMenuAction("小标题", icon: "Edit") { prefixLine("## ") },
         PocketMenuAction("列表", icon: "ListTree") { prefixLine("- ") },
         PocketMenuAction("引用", icon: "ChatBubbleOutline") { prefixLine("> ") },
         PocketMenuAction("代码块", icon: "Code") { insertDictation("\n```\n\n```\n") }]
    }
    private func prefixLine(_ prefix: String) {
        let source = bodyText as NSString
        let caret = min(source.length, linkSelection?.location ?? source.length)
        let line = source.lineRange(for: NSRange(location: caret, length: 0))
        bodyText = source.replacingCharacters(in: NSRange(location: line.location, length: 0), with: prefix)
        focusSelection(NSRange(location: caret + prefix.utf16.count, length: 0))
    }
    private func keepImage(_ image: UIImage) {
        pendingImages.append(image)
        guard !savingImages else { return }; savingImages = true
        model.run {
            defer { savingImages = false }
            while let image = pendingImages.first {
                try await persist()
                guard let data = image.jpegData(compressionQuality: 0.92), let store = model.store else { throw PocketError.storage("image") }
                let marker = try await store.addAttachment(noteID: noteID, name: "图片.jpg", data: data, isImage: true)
                bodyText += (bodyText.isEmpty || bodyText.hasSuffix("\n") ? "" : "\n") + marker + "\n"
                try await persist(); pendingImages.removeFirst()
            }
        }
    }
    @ViewBuilder private var noteLinks: some View {
        if let selection = linkSelection, let query = StashText.linkQuery(in: bodyText, selection: selection) {
            let options = model.notes.filter {
                $0.id != noteID && (query.text.isEmpty || $0.title.localizedCaseInsensitiveContains(query.text) || String($0.id) == query.text)
            }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(options.prefix(8)) { target in
                        Button("#\(target.id) \(target.title)") {
                            let ambiguous = model.notes.contains { $0.id != target.id && $0.title.caseInsensitiveCompare(target.title) == .orderedSame }
                            guard let edit = query.completing(with: target, in: bodyText, useID: ambiguous) else { return }
                            bodyText = edit.text
                            focusSelection(NSRange(location: edit.caret, length: 0))
                        }.buttonStyle(PocketButtonStyle()).accessibilityIdentifier("stash-complete-link-\(target.id)")
                    }
                }
            }.scrollIndicators(.hidden)
        }
        let linked = StashText.linkedNotes(in: bodyText, notes: model.notes, excluding: noteID)
        if !linked.isEmpty {
            PSection("提到的灵感") {
                VStack(alignment: .leading) {
                    ForEach(linked) { target in
                        NavigationLink {
                            StashEditorView(noteID: target.id)
                        } label: {
                            PRow(title: "#\(target.id) \(target.title)", icon: "lightbulb")
                        }.accessibilityIdentifier("stash-linked-note-\(target.id)")
                    }
                }
            }
        }
    }
    private var menuActions: [PocketMenuAction] {
        [
            PocketMenuAction("加标题", icon: "Edit", enabled: !titled && titleText.isEmpty) { titled = true },
            PocketMenuAction("关联项目", icon: "Folder") { choosingProject = true },
            PocketMenuAction("附加图片或文件", icon: "paperclip") { importing = true },
            PocketMenuAction(audio.recording ? "完成录音" : "录音", icon: "mic", enabled: !audio.starting && !savingRecordings) {
                if audio.recording { finishRecording() }
                else { dictation.stop(); model.run("record") { try await audio.start() } }
            },
            PocketMenuAction(dictation.listening ? "停止语音转文字" : "语音转文字", icon: "waveform", enabled: !audio.recording && !audio.starting) {
                if dictation.listening || dictation.starting { dictation.stop() }
                else { Task { await dictation.start { words in insertDictation(words) } } }
            },
            PocketMenuAction("添加待办", icon: "checklist") { addTaskAtCaret() },
            PocketMenuAction("提醒我", icon: "bell") { remindLine = nil; reminding = true },
            PocketMenuAction("交给助理", icon: "bubble.left") { sendToAssistant() },
            PocketMenuAction(editingMarkdown ? "阅读编辑" : "编辑 Markdown", icon: "WrapText") {
                let offset = insertion?.inserting("", into: bodyText).utf16Offset ?? bodyText.utf16.count
                editingMarkdown.toggle(); focusSelection(NSRange(location: offset, length: 0))
            },
            PocketMenuAction("分享文字", icon: "square.and.arrow.up") { shareText = bodyText; sharing = true }
        ] + [("collect", "收集"), ("ready", "已成需求"), ("doing", "实施中"), ("done", "已完成")].map { value, label in
            PocketMenuAction(label, icon: note?.status == value ? "Check" : "RadioButtonUnchecked") { model.run { try await persist(); if var next = note { next.status = value; try await model.saveNote(next) } } }
        }
    }
    private func fieldInput(_ field: StashEditorField, placeholder: String, completed: Bool = false) -> some View {
        StashTextInput(readText: { fields.first(where: { $0.id == field.id })?.text ?? field.text },
            placeholder: placeholder, fieldID: field.id, completed: completed, focus: inputFocus,
            edit: { text, selection in
                // Resolve the current range because preceding fields may have changed.
                guard let current = fields.first(where: { $0.id == field.id }) else { return }
                let result = StashEditorText.edit(bodyText, field: current, text: text, selection: selection)
                bodyText = result.body; ai.edited(noteID, body: bodyText, title: titleText); rememberSelection(result.selection)
                let target = fields.first { $0.kind != .attachment && $0.contains(result.selection.location) }
                if target?.id != field.id || target?.text != text { focusSelection(result.selection) }
                else { inputFocus = nil }
            }, selection: { selection in
                guard let current = fields.first(where: { $0.id == field.id }) else { return }
                rememberSelection(NSRange(location: current.contentRange.location + selection.location, length: selection.length))
                inputFocus = nil
            })
    }
    private func rememberSelection(_ selection: NSRange) {
        insertion = StashInsertionAnchor(text: bodyText, utf16Offset: selection.location)
        linkSelection = selection
    }
    private func focusSelection(_ selection: NSRange) {
        rememberSelection(selection)
        if editingMarkdown { inputFocus = StashInputFocus(fieldID: "markdown", selection: selection) }
        else if let field = fields.first(where: { $0.kind != .attachment && $0.contains(selection.location) }) {
            inputFocus = StashInputFocus(fieldID: field.id, selection: field.localSelection(selection))
        } else { inputFocus = nil }
    }
    private func insertDictation(_ words: String) {
        let anchor = insertion ?? StashInsertionAnchor(text: bodyText, utf16Offset: bodyText.utf16.count)
        let result = anchor.inserting(words, into: bodyText)
        bodyText = result.text; focusSelection(NSRange(location: result.utf16Offset, length: 0))
    }
    @discardableResult private func persist() async throws -> StashNote? {
        guard loadedEditor else { return nil }
        adoptAI()
        guard var next = note else { return nil }
        let bodyChanged = next.body != bodyText
        next.body = bodyText; next.explicitTitle = titleText; next.updated = Date()
        // Only an edit of the task lines settles their note automatically. A
        // later flush must retain the completion chosen in the header.
        if bodyChanged && StashText.onlyTasks(bodyText) { next.done = StashText.tasks(bodyText).allSatisfy(\.done) }
        try await model.saveNote(next)
        return next
    }
    private func finishRecording() { audio.stopCapture(); saveRecordings() }
    private func saveRecordings() {
        guard !savingRecordings, !audio.pending.isEmpty else { return }
        saveTask?.cancel(); savingRecordings = true
        model.run("record-save") {
            defer { savingRecordings = false }
            try await persist()
            guard let store = model.store else { throw PocketError.storage("unavailable") }
            for recording in audio.pending {
                let marker: String
                if let accepted = recording.marker { marker = accepted }
                else { marker = try await store.addAttachment(noteID: noteID, name: recording.url.lastPathComponent, data: Data(contentsOf: recording.url), isImage: false) }
                try audio.keepMarker(marker, for: recording.id)
                guard var current = try await store.notes().first(where: { $0.id == noteID }) else { throw PocketError.storage("recording_note_removed") }
                // Keep typing during file I/O and retain an accepted marker even
                // when the editor was opened from an older cached note.
                current.body = bodyText
                var recovery = StashCaptureRecovery(); recovery.accept(current)
                recovery.acceptAsset(id: recording.id, marker: marker)
                current = recovery.merging(into: current); bodyText = current.body
                try await model.saveNote(current)
                guard let path = StashText.attachments(marker).first?.path,
                      let kept = try await store.notes().first(where: { $0.id == noteID }),
                      kept.attachments.contains(where: { $0.path == path }) else { throw PocketError.storage("recording_not_saved") }
                try audio.consumed(recording.id)
            }
            try await persist()
        }
    }
}

struct StashAttachmentView: View {
    @EnvironmentObject private var model: PocketModel
    let attachment: StashAttachment
    let open: (URL) -> Void
    var remove: (() -> Void)? = nil
    @State private var url: URL?
    @State private var image: UIImage?
    @State private var byteCount: Int64?
    @State private var loaded = false
    @StateObject private var audio = NoteAudio()
    var body: some View {
        Group {
            if attachment.image {
                ZStack(alignment: .topTrailing) {
                    if let image {
                        Button { if let url { open(url) } } label: {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(maxWidth: .infinity, maxHeight: 340)
                                .aspectRatio(min(3.2, max(0.45, image.size.width / image.size.height)), contentMode: .fit)
                                .clipped()
                        }.buttonStyle(.plain)
                    } else {
                        VStack(spacing: 4) { PocketGlyph(icon: "Image"); Text(loaded ? "图片不在这台手机上了" : "读取图片").pocketText(PType.caption) }
                            .foregroundStyle(PColor.faint).frame(maxWidth: .infinity).frame(height: 180)
                    }
                    removeButton
                }.background(PColor.sunken).clipShape(RoundedRectangle(cornerRadius: 14))
            }
            else if attachment.audio {
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    HStack(spacing: 10) {
                        Button { if let url { do { try audio.play(url) } catch { model.error = PocketModel.friendly(error) } } } label: {
                            PocketGlyph(icon: audio.playing ? "Pause" : "Play", size: 16).foregroundStyle(PColor.onSolid)
                                .frame(width: 36, height: 36).background(url == nil ? PColor.fillStrong : PColor.solid, in: Circle()).frame(width: 48, height: 48)
                        }.buttonStyle(PocketRowButtonStyle()).disabled(url == nil).accessibilityLabel(audio.playing ? "暂停" : "播放录音").accessibilityIdentifier("stash-audio-play:" + attachment.path)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(attachment.name.isEmpty ? "录音" : attachment.name).pocketText(PType.bodySmall).lineLimit(1)
                            GeometryReader { geometry in
                                let fraction = audio.duration > 0 ? min(1, max(0, audio.position / audio.duration)) : 0
                                ZStack(alignment: .leading) {
                                    Capsule().fill(PColor.fillStrongest).frame(height: 3)
                                    Capsule().fill(PColor.ink).frame(width: geometry.size.width * fraction, height: 3)
                                    if audio.hasPlayback { Circle().fill(PColor.ink).frame(width: 10, height: 10).offset(x: geometry.size.width * fraction - 5) }
                                }.frame(height: 14).contentShape(Rectangle())
                                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in audio.seek(value.location.x / max(1, geometry.size.width)) })
                            }.frame(height: 14).accessibilityLabel("播放进度").accessibilityValue(StashMediaTime.label(audio.position))
                                .accessibilityAdjustableAction { direction in
                                    guard audio.duration > 0 else { return }
                                    audio.seek((audio.position + (direction == .increment ? 5 : -5)) / audio.duration)
                                }
                        }.padding(.vertical, 10)
                        if url == nil && loaded { Text("已不在").pocketText(PType.caption).foregroundStyle(PColor.muted) }
                        else if audio.hasPlayback { Text(StashMediaTime.label(audio.position) + " / " + StashMediaTime.label(audio.duration)).pocketText(PType.caption).foregroundStyle(PColor.muted).lineLimit(1) }
                        removeButton
                    }.padding(.leading, 8).background(PColor.sunken, in: RoundedRectangle(cornerRadius: 16))
                }
            } else {
                HStack(spacing: 10) {
                    Button { if let url { open(url) } } label: {
                        HStack(spacing: 10) {
                            PocketGlyph(icon: "Description", size: 20).foregroundStyle(PColor.muted)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(attachment.name.isEmpty ? "附件" : attachment.name).pocketText(PType.bodySmall).lineLimit(1).truncationMode(.middle)
                                if let byteCount { Text(ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)).pocketText(PType.caption).foregroundStyle(PColor.muted) }
                                else if loaded { Text("已不在这台手机上").pocketText(PType.caption).foregroundStyle(PColor.muted) }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                        }
                    }.buttonStyle(PocketRowButtonStyle()).disabled(url == nil)
                    removeButton
                }.padding(.leading, 14).background(PColor.sunken, in: RoundedRectangle(cornerRadius: 16))
            }
        }.padding(.vertical, 6).task(id: attachment.path) {
            do {
                if let stored = try await model.store?.assetURL(attachment.path), FileManager.default.fileExists(atPath: stored.path) {
                    url = stored
                    byteCount = (try? stored.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                    if attachment.image { image = UIImage(contentsOfFile: stored.path) }
                }
                loaded = true
            } catch { loaded = true; model.error = PocketModel.friendly(error) }
        }
            .onDisappear { audio.stopAll() }
    }
    @ViewBuilder private var removeButton: some View {
        if let remove {
            PocketIconButton(icon: "Close", label: attachment.image ? "移除图片" : attachment.audio ? "移除录音" : "移除附件") { audio.stopAll(); remove() }
                .accessibilityIdentifier("stash-remove:" + attachment.path)
        }
    }
}
