import SwiftUI
import PocketCore
import UniformTypeIdentifiers
import AVFoundation
import QuickLook

struct StashHomeView: View {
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
    @AppStorage("stash-reminders-deferred", store: UserDefaults(suiteName: AppStorageLocation.group)) private var deferredReminders = 0
    @AppStorage("stash-reminders-scheduled", store: UserDefaults(suiteName: AppStorageLocation.group)) private var scheduledReminders = 0
    private var shown: [StashNote] { model.notes.filter { note in !removed.contains(where: { $0.id == note.id }) && (search.isEmpty || note.body.localizedCaseInsensitiveContains(search)) && (tag.isEmpty || note.tags.contains(tag)) && (!todoOnly || note.tasks.contains(where: { !$0.done })) } }
    private var groups: [(String, [StashNote])] {
        let open = shown.filter { !$0.done }, calendar = Calendar.current, now = Date()
        let groups: [(String, (StashNote) -> Bool)] = [
            ("置顶", { $0.pinned }), ("今天", { !$0.pinned && calendar.isDateInToday($0.updated) }),
            ("昨天", { !$0.pinned && calendar.isDateInYesterday($0.updated) }),
            ("近 7 天", { !$0.pinned && !calendar.isDateInToday($0.updated) && !calendar.isDateInYesterday($0.updated) && now.timeIntervalSince($0.updated) < 7 * 86400 }),
            ("更早", { !$0.pinned && now.timeIntervalSince($0.updated) >= 7 * 86400 })]
        return groups.map { ($0.0, open.filter($0.1)) }.filter { !$0.1.isEmpty }
    }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if searching {
                    HStack(spacing: 8) {
                        Image(pocket: "magnifyingglass").resizable().scaledToFit().frame(width: 18, height: 18)
                        TextField("搜索灵感", text: $search).textFieldStyle(PocketTextFieldStyle(bare: true)).accessibilityIdentifier("stash-search")
                        if !search.isEmpty { PocketIconButton(icon: "xmark", label: "清除搜索") { search = "" } }
                    }.padding(.leading, 14).frame(minHeight: 48).pocketPanel().padding(.horizontal, 6).padding(.vertical, 4)
                }
                if model.notes.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("想到就记").font(PFont.titleSmall)
                        Text("在下面写一句，发出去就存好了，不用起标题，也不用想放哪里。之后可以让电脑上的 Codex 帮你说清楚，再交给某个项目去做。").font(PFont.bodySmall).foregroundStyle(PColor.muted)
                        Text("不打开 Pocket 也能记：把小组件放到桌面，或者用控制中心按钮、别的 App 的“分享”。").font(PFont.bodySmall).foregroundStyle(PColor.muted)
                    }.padding(16).frame(maxWidth: .infinity, alignment: .leading).pocketPanel().padding(6)
                }
                if deferredReminders > 0 {
                    Text("已安排 \(scheduledReminders) 个提醒，还有 \(deferredReminders) 个待安排。回到 Pocket 时会继续补上。").font(PFont.bodySmall).foregroundStyle(PColor.muted)
                }
                let tags = Array(Set(model.notes.flatMap(\.tags))).sorted()
                if searching && !tags.isEmpty {
                    ScrollView(.horizontal) { HStack { Button("全部") { tag = "" }; ForEach(tags, id: \.self) { value in Button("#\(value)") { tag = tag == value ? "" : value }.foregroundStyle(tag == value ? PColor.accent : PColor.muted) } }.font(PFont.bodySmall).buttonStyle(PocketButtonStyle()) }.scrollIndicators(.hidden)
                }
                ForEach(groups, id: \.0) { name, notes in
                    Text(name).font(PFont.labelSmall).foregroundStyle(PColor.muted).padding(.leading, 20).padding(.top, 12).padding(.bottom, 2).accessibilityAddTraits(.isHeader)
                    ForEach(notes) { note in card(note) }
                }
                if shown.contains(where: \.done) {
                    Button { withAnimation(motion.animation(PocketMotion.unfold)) { showFinished.toggle() } } label: {
                        HStack {
                            PRow(title: showFinished ? "收起已完成" : "已完成 · \(shown.filter(\.done).count)", icon: "checkmark.circle", chevron: false)
                            Image(pocket: showFinished ? "chevron.up" : "chevron.down").resizable().scaledToFit().frame(width: 16, height: 16).padding(.trailing, 14)
                        }
                    }.buttonStyle(.plain).padding(6).accessibilityIdentifier("stash-finished")
                    if showFinished { ForEach(shown.filter(\.done)) { note in card(note) } }
                }
            }.padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 12).frame(maxWidth: 760).frame(maxWidth: .infinity)
        }.background(PColor.background).pocketNavigation(title: selectedIDs.isEmpty ? "灵感" : "已选 \(selectedIDs.count) 条", back: false) {
                if !selectedIDs.isEmpty {
                    PocketIconButton(icon: "xmark", label: "取消选择") { selectedIDs = [] }
                } else {
                    PocketIconButton(icon: "checklist", label: "只看未完成待办") { todoOnly.toggle() }
                        .foregroundStyle(todoOnly ? PColor.accent : PColor.ink).accessibilityIdentifier("stash-todo-toggle")
                    PocketIconButton(icon: searching ? "xmark" : "magnifyingglass", label: searching ? "收起搜索" : "搜索灵感") { searching.toggle() }
                        .accessibilityIdentifier("stash-search-toggle")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 6) {
                    if !removed.isEmpty { HStack { Text("已移除 \(removed.count) 条").font(PFont.bodySmall); Spacer(); Button("撤销") { deletion?.cancel(); removed = [] } }.padding().background(PColor.accentSoft) }
                    if !selectedIDs.isEmpty { Button("删除 \(selectedIDs.count) 条", role: .destructive) { scheduleDelete(model.notes.filter { selectedIDs.contains($0.id) }); selectedIDs = [] }.buttonStyle(PocketButtonStyle()).padding() }
                    else {
                        if let fragment = quick.split(separator: " ").last, fragment.hasPrefix("#") {
                            let prefix = String(fragment.dropFirst())
                            ScrollView(.horizontal) { HStack { ForEach(Array(Set(model.notes.flatMap(\.tags))).filter { $0.hasPrefix(prefix) }, id: \.self) { value in Button("#\(value)") { quick = String(quick.dropLast(fragment.count)) + "#" + value + " " }.font(PFont.bodySmall).padding(8) } } }.padding(.horizontal)
                        }
                        HStack(alignment: .bottom, spacing: 4) {
                            Button { todo.toggle() } label: {
                                Image(pocket: "checklist").resizable().scaledToFit().frame(width: 20, height: 20)
                                    .frame(width: 36, height: 36).background(todo || todoOnly ? PColor.accentSoft : .clear, in: Circle())
                                    .frame(width: 48, height: 48).foregroundStyle(todo || todoOnly ? PColor.accent : PColor.muted)
                            }.buttonStyle(.plain).accessibilityLabel("记为待办").accessibilityIdentifier("stash-quick-todo")
                            TextField(todo || todoOnly ? "要做的事，一行一件" : "想到什么，记一笔", text: $quick, axis: .vertical).textFieldStyle(PocketTextFieldStyle(bare: true)).lineLimit(1...5).padding(.horizontal, 4).padding(.vertical, 11).accessibilityIdentifier("stash-quick-input")
                            PocketIconButton(icon: "arrow.up", label: "保存灵感", solid: true) { capture() }
                                .disabled(quick.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityIdentifier("stash-save")
                        }.padding(4).background(PColor.surface, in: RoundedRectangle(cornerRadius: PRadii.panel))
                            .overlay { RoundedRectangle(cornerRadius: PRadii.panel).strokeBorder(PColor.line.opacity(0.7), lineWidth: 1) }
                    }
                }.padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8).background(PColor.background)
            }
            .navigationDestination(isPresented: Binding(get: { editing != nil || model.openNote != nil }, set: { if !$0 { editing = nil; model.openNote = nil } })) { if let id = editing ?? model.openNote { StashEditorView(noteID: id) } }
            .onChange(of: model.openCapture) { _, value in if value { model.openCapture = false; quick = "" } }
            .onDisappear { if !removed.isEmpty { let ids = removed.map(\.id); removed = []; deletion?.cancel(); model.run { for id in ids { try await model.deleteNote(id) } } } }
    }
    private func capture() { let text = quick; model.run("stash-capture") { _ = try await model.createNote(text, todo: todo || todoOnly); if quick == text { quick = "" } } }
    private func card(_ note: StashNote) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                if !StashText.onlyTasks(note.body), !note.title.isEmpty {
                    Text(note.title).font(PFont.body).foregroundStyle(PColor.ink).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                }
                if note.tasks.isEmpty {
                    let excerpt = StashText.cardExcerpt(note.body)
                    if !excerpt.isEmpty { Text(excerpt).font(PFont.bodySmall).foregroundStyle(PColor.muted).lineLimit(3) }
                }
                else {
                    ForEach(note.tasks.prefix(6)) { task in
                        HStack(spacing: 1) {
                            Button { if !selectedIDs.isEmpty { toggleSelection(note.id) } else { var next = note; next.toggle(line: task.line); model.run { try await model.saveNote(next) } } } label: { StashCheckmark(checked: task.done).frame(width: 38, height: 34) }.buttonStyle(.plain).accessibilityLabel(task.done ? "取消完成：\(task.words)" : "完成：\(task.words)").accessibilityIdentifier("stash-task-\(note.id)-\(task.line)").onLongPressGesture { toggleSelection(note.id) }
                            Text(task.words).strikethrough(task.done).font(PFont.body).foregroundStyle(task.done ? PColor.muted : PColor.ink).lineLimit(2)
                            Spacer(minLength: 0)
                            if let due = task.due, !task.done { StashDueLabel(date: due) }
                        }.padding(.leading, -10)
                    }
                }
                if note.tasks.count > 6 { Text("还有 \(note.tasks.count - 6) 项").font(PFont.caption).foregroundStyle(PColor.muted).padding(.leading, 29) }
                if !note.attachments.isEmpty { StashKeptPreview(attachments: note.attachments) }
                HStack(spacing: 6) {
                    if note.pinned { Image(pocket: "pin").resizable().scaledToFit().frame(width: 12, height: 12) }
                    Text(note.updated, style: .date)
                    if note.tasks.count > 1 { Text("· 待办 \(note.tasks.filter(\.done).count)/\(note.tasks.count)") }
                    if let due = note.remind, !note.done { StashDueLabel(date: due) }
                }.font(PFont.caption).foregroundStyle(PColor.muted).lineLimit(1)
                if !note.tags.isEmpty { Text(note.tags.map { "#" + $0 }.joined(separator: "  ")).font(PFont.caption).foregroundStyle(PColor.accent) }
            }.opacity(note.done ? 0.55 : 1).frame(maxWidth: .infinity, alignment: .leading)
            if !selectedIDs.isEmpty || !StashText.onlyTasks(note.body) {
                Button { if !selectedIDs.isEmpty { toggleSelection(note.id) } else { var next = note; next.done.toggle(); model.run { try await model.saveNote(next) } } } label: {
                    StashCheckmark(checked: selectedIDs.isEmpty ? note.done : selectedIDs.contains(note.id)).frame(width: 48, height: 48)
                }.buttonStyle(.plain).accessibilityLabel(note.done ? "标为未完成" : "标为已完成").onLongPressGesture { toggleSelection(note.id) }
            } else { Spacer().frame(width: 10) }
        }.padding(.leading, 14).padding(.trailing, 4).padding(.vertical, 12)
            .background(selectedIDs.contains(note.id) ? PColor.accentSoft.opacity(0.5) : PColor.surface, in: RoundedRectangle(cornerRadius: PRadii.card))
            .padding(.horizontal, 6).padding(.vertical, 4).contentShape(Rectangle()).accessibilityIdentifier("stash-row-\(note.id)")
            .onTapGesture { if selectedIDs.isEmpty { editing = note.id } else { toggleSelection(note.id) } }
            .onLongPressGesture { toggleSelection(note.id) }
            .contextMenu {
                Button { var next = note; next.pinned.toggle(); model.run { try await model.saveNote(next) } } label: { PocketLabel(note.pinned ? "取消置顶" : "置顶", icon: "pin") }
                Button { model.tab = 2; model.updateAssistantDraft(note.marker) } label: { PocketLabel("交给助理", icon: "bubble.left") }
                Button(role: .destructive) { scheduleDelete([note]) } label: { PocketLabel("删除", icon: "trash") }
            }
    }
    private func toggleSelection(_ id: Int) { if !selectedIDs.insert(id).inserted { selectedIDs.remove(id) } }
    private func scheduleDelete(_ notes: [StashNote]) {
        deletion?.cancel(); removed += notes.filter { candidate in !removed.contains(where: { $0.id == candidate.id }) }
        deletion = Task {
            do { try await Task.sleep(for: .seconds(5)); let ids = removed.map(\.id); for id in ids { try await model.deleteNote(id) }; removed = [] }
            catch is CancellationError {} catch { model.error = PocketModel.friendly(error) }
        }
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
                TextField("找一条灵感", text: $search).textFieldStyle(PocketTextFieldStyle(bare: true))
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
    let choose: (StashNote) -> Void
    var body: some View { ScrollView(.horizontal) { HStack { ForEach(model.notes.filter { !$0.done }.prefix(8)) { note in Button { choose(note) } label: { PocketLabel(note.title, icon: "lightbulb").font(PFont.labelSmall).lineLimit(1).padding(9).background(PColor.accentSoft, in: Capsule()) } } }.padding(.horizontal, 14) }.scrollIndicators(.hidden) }
}

private struct StashCheckmark: View {
    let checked: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(checked ? PColor.accent : .clear)
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(checked ? PColor.accent : PColor.muted, lineWidth: 1.5) }
            .overlay {
                if checked { Image(pocket: "checkmark").resizable().scaledToFit().foregroundStyle(PColor.onSolid).padding(3) }
            }.frame(width: 18, height: 18).accessibilityHidden(true)
    }
}

private struct StashDueLabel: View {
    let date: Date
    var body: some View {
        HStack(spacing: 3) {
            Image(pocket: "bell").resizable().scaledToFit().frame(width: 12, height: 12)
            if date < Date() { Text("已逾期") }
            else { Text(date, format: .dateTime.month().day().hour().minute()) }
        }.font(PFont.caption).foregroundStyle(date < Date() ? PColor.danger : PColor.muted).lineLimit(1)
    }
}

private struct StashKeptPreview: View {
    let attachments: [StashAttachment]
    var body: some View {
        HStack(spacing: 6) {
            ForEach(attachments.filter(\.image).prefix(3)) { attachment in StashPictureThumbnail(attachment: attachment) }
            ForEach(attachments.filter { !$0.image }.prefix(2)) { attachment in
                PocketLabel(attachment.name, icon: attachment.audio ? "mic" : "link")
                    .font(PFont.caption).lineLimit(1).padding(.horizontal, 8).padding(.vertical, 5)
                    .background(PColor.sunken, in: RoundedRectangle(cornerRadius: 8))
            }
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
    let noteID: Int
    @State private var bodyText = ""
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
    @State private var insertion: StashInsertionAnchor?
    @State private var linkSelection: NSRange?
    @State private var inputFocus: StashInputFocus?
    @State private var savingRecordings = false
    @State private var saveTask: Task<Void, Never>?
    private var note: StashNote? { model.notes.first { $0.id == noteID } }
    private var lines: [String] { bodyText.components(separatedBy: "\n") }
    private var tasks: [StashTask] { StashText.tasks(bodyText) }
    private var fields: [StashEditorField] { StashEditorText.fields(bodyText) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if editingMarkdown {
                    StashTextInput(text: bodyText, placeholder: "编辑 Markdown", fieldID: "markdown", monospaced: true, focus: inputFocus,
                        edit: { text, selection in bodyText = text; rememberSelection(selection); inputFocus = nil },
                        selection: { rememberSelection($0); inputFocus = nil }).frame(minHeight: 380)
                }
                else {
                    ForEach(fields) { field in
                        if field.kind == .attachment, let attachment = StashText.attachments(field.text).first {
                            StashAttachmentView(attachment: attachment) { url in preview = url }
                        } else if field.kind == .task, let task = tasks.first(where: { $0.line == field.firstLine }) {
                            HStack(alignment: .top, spacing: 6) {
                                Button { bodyText = StashText.toggle(bodyText, line: field.firstLine) } label: { StashCheckmark(checked: task.done).frame(width: 38, height: 48) }
                                    .buttonStyle(.plain).accessibilityLabel(task.done ? "取消完成：\(task.words)" : "完成：\(task.words)")
                                fieldInput(field, placeholder: "待办").padding(.vertical, 11)
                                Menu { Button("提醒我") { remindLine = field.firstLine; remindDate = task.due ?? Date().addingTimeInterval(3600); reminding = true }; if task.due != nil { Button("取消提醒") { bodyText = StashText.remind(bodyText, line: field.firstLine, at: nil) } } } label: { Image(pocket: task.due == nil ? "ellipsis" : "bell").resizable().scaledToFit().frame(width: 18, height: 18).frame(width: 44, height: 44) }
                            }
                        } else {
                            fieldInput(field, placeholder: field.firstLine == 0 ? "写下你的想法…" : "继续写…")
                                .overlay(alignment: .topLeading) { if field.text.isEmpty { Text(field.firstLine == 0 ? "写下你的想法…" : "继续写…").foregroundStyle(PColor.muted).allowsHitTesting(false) } }
                                .padding(.vertical, 5)
                        }
                    }
                    if lines.last?.isEmpty != true, fields.last?.prefix != "\n" {
                        Button("继续写…") { bodyText += "\n"; focusSelection(NSRange(location: bodyText.utf16.count, length: 0)) }
                            .font(PFont.body).foregroundStyle(PColor.muted).frame(minHeight: 44)
                    }
                }
                noteLinks
                if audio.recording { HStack { Image(pocket: "record.circle").resizable().scaledToFit().frame(width: 18, height: 18).foregroundStyle(PColor.danger); Text("正在录音"); Spacer(); Button("完成录音") { finishRecording() } }.padding().background(PColor.sunken, in: RoundedRectangle(cornerRadius: 14)) }
                if !audio.pending.isEmpty {
                    HStack { Text("已保留 \(audio.pending.count) 段录音"); Spacer(); Button(savingRecordings ? "正在保存…" : "存入灵感") { saveRecordings() }.disabled(savingRecordings) }
                        .font(PFont.bodySmall).padding().background(PColor.sunken, in: RoundedRectangle(cornerRadius: 14))
                }
                if let message = audio.message { Text(message).font(PFont.bodySmall).foregroundStyle(PColor.muted) }
                if dictation.listening || dictation.starting {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { PocketLabel(dictation.starting ? "正在准备语音识别…" : "正在听…", icon: "mic"); Spacer(); Button("停止") { dictation.stop() } }
                        if !dictation.partial.isEmpty { Text(dictation.partial).foregroundStyle(PColor.muted) }
                    }.font(PFont.bodySmall).padding().background(PColor.sunken, in: RoundedRectangle(cornerRadius: 14))
                }
                if let message = dictation.message { Text(message).font(PFont.bodySmall).foregroundStyle(PColor.muted) }
            }.padding(20).frame(maxWidth: 760)
        }.background(PColor.background).pocketHeader {
                HStack(spacing: 6) {
                    Text("#\(noteID)")
                    if let note { Text("·"); Text(note.updated, style: .date) }
                }.font(PFont.bodySmall).foregroundStyle(PColor.muted).lineLimit(1)
                    .accessibilityElement(children: .ignore).accessibilityLabel(note?.title ?? "灵感")
                    .accessibilityIdentifier("pocket-navigation-title")
            } trailing: {
                PocketActionMenu(title: "灵感工具", identifier: "stash-editor-menu", actions: menuActions).frame(width: 48, height: 48)
            }
            .task {
                bodyText = note?.body ?? ""
                do {
                    guard let store = model.store else { throw PocketError.storage("unavailable") }
                    let root = await store.root
                    try audio.recover(noteID: noteID, storeRoot: root)
                    saveRecordings()
                } catch { model.storageError = PocketModel.friendly(error) }
            }
            .onChange(of: bodyText) { _, _ in
                saveTask?.cancel()
                guard !savingRecordings else { return }
                saveTask = Task { do { try await Task.sleep(for: .milliseconds(350)); try await persist() } catch is CancellationError {} catch { model.storageError = PocketModel.friendly(error) } }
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
                else if !savingRecordings { Task { do { try await persist() } catch { model.storageError = PocketModel.friendly(error) } } }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .audio, .data], allowsMultipleSelection: true) { result in model.run("stash-attach") { try await persist(); for url in try result.get() { try await model.attachToNote(noteID, url: url) }; bodyText = note?.body ?? bodyText } }
            .sheet(isPresented: $reminding) { NavigationStack { PocketPage { PSection("提醒时间") { DatePicker("日期与时间", selection: $remindDate, in: Date()...).datePickerStyle(.compact).font(PFont.body).padding(16) }; Button("保存提醒") { model.run("reminder") {
                try await ReminderService.authorize()
                if let line = remindLine { bodyText = StashText.remind(bodyText, line: line, at: remindDate); try await persist() }
                else if var next = note { next.remind = remindDate; try await model.saveNote(next) }
                reminding = false
            } }.buttonStyle(PocketButtonStyle(primary: true)).frame(maxWidth: .infinity) }.pocketNavigation(title: "提醒我") } }
            .quickLookPreview($preview)
            .sheet(isPresented: $sharing) { PocketTextShare(text: shareText) }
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
            PocketMenuAction("附加图片或文件", icon: "paperclip") { importing = true },
            PocketMenuAction(audio.recording ? "完成录音" : "录音", icon: "mic", enabled: !audio.starting && !savingRecordings) {
                if audio.recording { finishRecording() }
                else { dictation.stop(); model.run("record") { try await audio.start() } }
            },
            PocketMenuAction(dictation.listening ? "停止语音转文字" : "语音转文字", icon: "waveform", enabled: !audio.recording && !audio.starting) {
                if dictation.listening || dictation.starting { dictation.stop() }
                else { Task { await dictation.start { words in insertDictation(words) } } }
            },
            PocketMenuAction("添加待办", icon: "checklist") { bodyText += (bodyText.isEmpty ? "" : "\n") + "- [ ] "; focusSelection(NSRange(location: bodyText.utf16.count, length: 0)) },
            PocketMenuAction("提醒我", icon: "bell") { remindLine = nil; reminding = true },
            PocketMenuAction("交给助理", icon: "bubble.left") { saveTask?.cancel(); model.run { try await persist(); model.updateAssistantDraft("[Stash #\(noteID)]"); model.tab = 2 } },
            PocketMenuAction(editingMarkdown ? "阅读编辑" : "编辑 Markdown", icon: "WrapText") {
                let offset = insertion?.inserting("", into: bodyText).utf16Offset ?? bodyText.utf16.count
                editingMarkdown.toggle(); focusSelection(NSRange(location: offset, length: 0))
            },
            PocketMenuAction("分享文字", icon: "square.and.arrow.up") { shareText = bodyText; sharing = true }
        ]
    }
    private func fieldInput(_ field: StashEditorField, placeholder: String) -> some View {
        StashTextInput(text: field.text, placeholder: placeholder, fieldID: field.id, focus: inputFocus,
            edit: { text, selection in
                // Resolve the current range because preceding fields may have changed.
                guard let current = fields.first(where: { $0.id == field.id }) else { return }
                let result = StashEditorText.edit(bodyText, field: current, text: text, selection: selection)
                bodyText = result.body; rememberSelection(result.selection)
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
    private func persist() async throws {
        guard var next = note else { return }; next.body = bodyText; next.updated = Date(); if StashText.onlyTasks(bodyText) { next.done = StashText.tasks(bodyText).allSatisfy(\.done) }; try await model.saveNote(next)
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
    @State private var url: URL?
    @State private var image: UIImage?
    @StateObject private var audio = NoteAudio()
    var body: some View {
        Group {
            if let image { Button { if let url { open(url) } } label: { Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 14)) }.buttonStyle(.plain) }
            else if attachment.audio {
                Button { if let url { do { try audio.play(url) } catch { model.error = PocketModel.friendly(error) } } } label: { PRow(title: attachment.name, icon: audio.playing ? "pause.circle" : "play.circle", chevron: false) }.background(PColor.sunken, in: RoundedRectangle(cornerRadius: 14))
            } else { Button { if let url { open(url) } } label: { PRow(title: attachment.name, icon: "doc.text") }.background(PColor.sunken, in: RoundedRectangle(cornerRadius: 14)) }
        }.task { do { url = try await model.store?.assetURL(attachment.path); if attachment.image, let url { image = UIImage(contentsOfFile: url.path) } } catch { model.error = PocketModel.friendly(error) } }
            .onDisappear { audio.stopAll() }
    }
}
