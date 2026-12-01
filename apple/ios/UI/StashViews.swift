import SwiftUI
import PocketCore
import UniformTypeIdentifiers
import AVFoundation
import QuickLook

struct StashHomeView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var quick = ""
    @State private var todo = false
    @State private var search = ""
    @State private var tag = ""
    @State private var todoOnly = false
    @State private var showFinished = false
    @State private var selectedIDs: Set<Int> = []
    @State private var removed: [StashNote] = []
    @State private var deletion: Task<Void, Never>?
    @State private var editing: Int?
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
            LazyVStack(alignment: .leading, spacing: 16) {
                if model.notes.isEmpty {
                    PocketEmpty(icon: "lightbulb", title: "先记下来，慢慢成形", detail: "一句想法、一张图片，或几件待办。写在下面就存好了，之后也能交给助理。")
                }
                let tags = Array(Set(model.notes.flatMap(\.tags))).sorted()
                if !tags.isEmpty {
                    ScrollView(.horizontal) { HStack { Button("全部") { tag = "" }; ForEach(tags, id: \.self) { value in Button("#\(value)") { tag = tag == value ? "" : value }.foregroundStyle(tag == value ? PColor.accent : PColor.muted) } }.font(.subheadline).buttonStyle(PocketButtonStyle()) }.scrollIndicators(.hidden)
                }
                ForEach(groups, id: \.0) { name, notes in
                    Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(PColor.muted).padding(.top, 8)
                    ForEach(notes) { note in card(note) }
                }
                if shown.contains(where: \.done) {
                    DisclosureGroup("已完成 \(shown.filter(\.done).count) 项", isExpanded: $showFinished) { ForEach(shown.filter(\.done)) { note in card(note) } }.font(.subheadline).tint(PColor.muted).padding(.vertical, 10)
                }
            }.padding(20).frame(maxWidth: 760)
        }.background(PColor.background).navigationTitle("灵感").searchable(text: $search, prompt: "搜索灵感")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button { todoOnly.toggle() } label: { Image(systemName: todoOnly ? "checklist.checked" : "checklist") }.accessibilityLabel("只看未完成待办") }
                if !selectedIDs.isEmpty { ToolbarItem(placement: .topBarLeading) { Button("取消选择") { selectedIDs = [] } } }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 6) {
                    if !removed.isEmpty { HStack { Text("已移除 \(removed.count) 条").font(.subheadline); Spacer(); Button("撤销") { deletion?.cancel(); removed = [] } }.padding().background(PColor.accentSoft) }
                    if !selectedIDs.isEmpty { Button("删除 \(selectedIDs.count) 条", role: .destructive) { scheduleDelete(model.notes.filter { selectedIDs.contains($0.id) }); selectedIDs = [] }.buttonStyle(PocketButtonStyle()).padding() }
                    else {
                        if let fragment = quick.split(separator: " ").last, fragment.hasPrefix("#") {
                            let prefix = String(fragment.dropFirst())
                            ScrollView(.horizontal) { HStack { ForEach(Array(Set(model.notes.flatMap(\.tags))).filter { $0.hasPrefix(prefix) }, id: \.self) { value in Button("#\(value)") { quick = String(quick.dropLast(fragment.count)) + "#" + value + " " }.font(.footnote).padding(8) } } }.padding(.horizontal)
                        }
                        HStack(alignment: .bottom, spacing: 6) {
                            Button { todo.toggle() } label: { Image(systemName: todo || todoOnly ? "checklist" : "lightbulb").frame(width: 44, height: 44).foregroundStyle(todo || todoOnly ? PColor.accent : PColor.muted) }.accessibilityLabel("记为待办")
                            TextField(todo || todoOnly ? "记一件要做的事…" : "记下这一刻的想法…", text: $quick, axis: .vertical).lineLimit(1...5).padding(12).background(PColor.sunken, in: RoundedRectangle(cornerRadius: 18)).accessibilityIdentifier("stash-quick-input")
                            Button { capture() } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 32)).frame(width: 44, height: 44) }.disabled(quick.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityLabel("保存灵感").accessibilityIdentifier("stash-save")
                        }.padding(10)
                    }
                }.background(.regularMaterial)
            }
            .navigationDestination(isPresented: Binding(get: { editing != nil || model.openNote != nil }, set: { if !$0 { editing = nil; model.openNote = nil } })) { if let id = editing ?? model.openNote { StashEditorView(noteID: id) } }
            .onChange(of: model.openCapture) { _, value in if value { model.openCapture = false; quick = "" } }
            .onDisappear { if !removed.isEmpty { let ids = removed.map(\.id); removed = []; deletion?.cancel(); model.run { for id in ids { try await model.deleteNote(id) } } } }
    }
    private func capture() { let text = quick; model.run("stash-capture") { _ = try await model.createNote(text, todo: todo || todoOnly); if quick == text { quick = "" } } }
    private func card(_ note: StashNote) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                if !selectedIDs.isEmpty { Image(systemName: selectedIDs.contains(note.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(PColor.accent) }
                Text(note.title).font(.headline).foregroundStyle(PColor.ink).frame(maxWidth: .infinity, alignment: .leading)
                if note.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(PColor.muted) }
                if !StashText.onlyTasks(note.body) { Button { if !selectedIDs.isEmpty { toggleSelection(note.id) } else { var next = note; next.done.toggle(); model.run { try await model.saveNote(next) } } } label: { Image(systemName: note.done ? "checkmark.circle.fill" : "circle").frame(width: 44, height: 44) }.buttonStyle(.plain).foregroundStyle(PColor.muted).onLongPressGesture { toggleSelection(note.id) } }
            }
            if note.tasks.isEmpty { Text(note.body).font(.subheadline).foregroundStyle(PColor.muted).lineLimit(3) }
            else {
                ForEach(note.tasks.prefix(5)) { task in
                    HStack(spacing: 5) {
                        Button { if !selectedIDs.isEmpty { toggleSelection(note.id) } else { var next = note; next.toggle(line: task.line); model.run { try await model.saveNote(next) } } } label: { Image(systemName: task.done ? "checkmark.square.fill" : "square").foregroundStyle(task.done ? PColor.accent : PColor.muted).frame(width: 44, height: 44) }.buttonStyle(.plain).accessibilityLabel(task.done ? "取消完成：\(task.words)" : "完成：\(task.words)").onLongPressGesture { toggleSelection(note.id) }
                        Text(task.words).strikethrough(task.done).font(.subheadline).foregroundStyle(task.done ? PColor.muted : PColor.ink).lineLimit(2)
                        Spacer(minLength: 0)
                        if task.due != nil { Image(systemName: "bell").font(.caption).foregroundStyle(PColor.muted) }
                    }.padding(.leading, -10)
                }
            }
            if !note.attachments.isEmpty { HStack { ForEach(note.attachments.prefix(3)) { attachment in Label(attachment.name, systemImage: attachment.image ? "photo" : attachment.audio ? "waveform" : "doc").font(.caption).lineLimit(1) } }.foregroundStyle(PColor.muted) }
            if !note.tags.isEmpty { Text(note.tags.map { "#" + $0 }.joined(separator: "  ")).font(.caption).foregroundStyle(PColor.accent) }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(PColor.surface, in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).stroke(selectedIDs.contains(note.id) ? PColor.accent : PColor.line, lineWidth: 0.8))
            .contentShape(RoundedRectangle(cornerRadius: 18)).onTapGesture { if selectedIDs.isEmpty { editing = note.id } else { toggleSelection(note.id) } }
            .onLongPressGesture { toggleSelection(note.id) }
            .contextMenu {
                Button(note.pinned ? "取消置顶" : "置顶", systemImage: "pin") { var next = note; next.pinned.toggle(); model.run { try await model.saveNote(next) } }
                Button("交给助理", systemImage: "bubble.left") { model.tab = 2; model.updateAssistantDraft(note.marker) }
                Button("删除", systemImage: "trash", role: .destructive) { scheduleDelete([note]) }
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
    let choose: (StashNote) -> Void
    @State private var search = ""
    var body: some View {
        PocketPage { ForEach(model.notes.filter { !$0.done && (search.isEmpty || $0.body.localizedCaseInsensitiveContains(search)) }) { note in Button { choose(note) } label: { PSection { PRow(title: note.title, subtitle: "#\(note.id)", icon: "lightbulb", chevron: false) } } } }.navigationTitle("引用灵感").searchable(text: $search, prompt: "找一条灵感")
    }
}
struct NoteSuggestions: View {
    @EnvironmentObject private var model: PocketModel
    let choose: (StashNote) -> Void
    var body: some View { ScrollView(.horizontal) { HStack { ForEach(model.notes.filter { !$0.done }.prefix(8)) { note in Button { choose(note) } label: { Label(note.title, systemImage: "lightbulb").font(.footnote).lineLimit(1).padding(9).background(PColor.accentSoft, in: Capsule()) } } }.padding(.horizontal, 14) } }
}

struct StashEditorView: View {
    @EnvironmentObject private var model: PocketModel
    let noteID: Int
    @State private var bodyText = ""
    @State private var importing = false
    @State private var reminding = false
    @State private var remindLine: Int?
    @State private var remindDate = Date().addingTimeInterval(3600)
    @State private var preview: URL?
    @State private var editingMarkdown = false
    @StateObject private var audio = NoteAudio()
    @State private var saveTask: Task<Void, Never>?
    private var note: StashNote? { model.notes.first { $0.id == noteID } }
    private var lines: [String] { bodyText.components(separatedBy: "\n") }
    private var tasks: [StashTask] { StashText.tasks(bodyText) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if editingMarkdown { TextEditor(text: $bodyText).font(.system(.body, design: .monospaced)).frame(minHeight: 380) }
                else {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        if let attachment = StashText.attachments(line).first, line.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("](\(attachment.path))") {
                            StashAttachmentView(attachment: attachment) { url in preview = url }
                        } else if let task = tasks.first(where: { $0.line == index }) {
                            HStack(alignment: .top, spacing: 6) {
                                Button { bodyText = StashText.toggle(bodyText, line: index) } label: { Image(systemName: task.done ? "checkmark.square.fill" : "square").frame(width: 44, height: 44) }.foregroundStyle(PColor.accent)
                                TextField("待办", text: Binding(get: { task.words }, set: { words in
                                    let parts = words.components(separatedBy: "\n")
                                    let first = "- [\(task.done ? "x" : " ")] " + (parts.first ?? "") + dueSuffix(task.due)
                                    replaceLine(index, with: ([first] + parts.dropFirst().map { "- [ ] " + $0 }).joined(separator: "\n"))
                                }), axis: .vertical).padding(.vertical, 11).strikethrough(task.done)
                                Menu { Button("提醒我") { remindLine = index; remindDate = task.due ?? Date().addingTimeInterval(3600); reminding = true }; if task.due != nil { Button("取消提醒") { bodyText = StashText.remind(bodyText, line: index, at: nil) } } } label: { Image(systemName: task.due == nil ? "ellipsis" : "bell").frame(width: 44, height: 44) }
                            }
                        } else {
                            TextField(index == 0 ? "写下你的想法…" : "继续写…", text: Binding(get: { lines.indices.contains(index) ? lines[index] : "" }, set: { replaceLine(index, with: $0) }), axis: .vertical).lineLimit(1...30).padding(.vertical, 5)
                        }
                    }
                    if lines.last?.isEmpty != true { TextField("继续写…", text: Binding(get: { "" }, set: { if !$0.isEmpty { bodyText += "\n" + $0 } }), axis: .vertical) }
                }
                if audio.recording { HStack { Image(systemName: "record.circle").foregroundStyle(PColor.danger); Text("正在录音"); Spacer(); Button("完成录音") { finishRecording() } }.padding().background(PColor.sunken, in: RoundedRectangle(cornerRadius: 14)) }
            }.padding(20).frame(maxWidth: 760)
        }.background(PColor.background).navigationTitle(note?.title ?? "灵感").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("附加图片或文件", systemImage: "paperclip") { importing = true }
                        Button(audio.recording ? "完成录音" : "录音", systemImage: "mic") { if audio.recording { finishRecording() } else { model.run("record") { try await audio.start() } } }
                        Button("添加待办", systemImage: "checklist") { bodyText += (bodyText.isEmpty ? "" : "\n") + "- [ ] " }
                        Button("提醒我", systemImage: "bell") { remindLine = nil; reminding = true }
                        Button("交给助理", systemImage: "bubble.left") { saveTask?.cancel(); model.run { try await persist(); model.updateAssistantDraft("[Stash #\(noteID)]"); model.tab = 2 } }
                        Button(editingMarkdown ? "阅读编辑" : "编辑 Markdown", systemImage: "textformat") { editingMarkdown.toggle() }
                        ShareLink(item: bodyText) { Label("分享文字", systemImage: "square.and.arrow.up") }
                    } label: { Image(systemName: "ellipsis") }.accessibilityLabel("灵感工具")
                }
            }
            .task { bodyText = note?.body ?? "" }
            .onChange(of: bodyText) { _, _ in saveTask?.cancel(); saveTask = Task { do { try await Task.sleep(for: .milliseconds(350)); try await persist() } catch is CancellationError {} catch { model.storageError = PocketModel.friendly(error) } } }
            .onDisappear { saveTask?.cancel(); Task { do { try await persist() } catch { model.storageError = PocketModel.friendly(error) } }; if audio.recording { finishRecording() } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .audio, .data], allowsMultipleSelection: true) { result in model.run("stash-attach") { try await persist(); for url in try result.get() { try await model.attachToNote(noteID, url: url) }; bodyText = note?.body ?? bodyText } }
            .sheet(isPresented: $reminding) { NavigationStack { VStack(spacing: 24) { DatePicker("提醒时间", selection: $remindDate, in: Date()...).datePickerStyle(.graphical); Button("保存提醒") { model.run("reminder") {
                try await ReminderService.authorize()
                if let line = remindLine { bodyText = StashText.remind(bodyText, line: line, at: remindDate); try await persist() }
                else if var next = note { next.remind = remindDate; try await model.saveNote(next) }
                reminding = false
            } }.buttonStyle(PocketButtonStyle(primary: true)) }.padding().navigationTitle("提醒我").navigationBarTitleDisplayMode(.inline) } }
            .quickLookPreview($preview)
    }
    private func replaceLine(_ index: Int, with text: String) { var next = lines; guard next.indices.contains(index) else { return }; next[index] = text; bodyText = next.joined(separator: "\n") }
    private func dueSuffix(_ date: Date?) -> String { guard let date else { return "" }; let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return " ⏰ " + f.string(from: date) }
    private func persist() async throws {
        guard var next = note else { return }; next.body = bodyText; next.updated = Date(); if StashText.onlyTasks(bodyText) { next.done = StashText.tasks(bodyText).allSatisfy(\.done) }; try await model.saveNote(next)
    }
    private func finishRecording() { model.run("record-save") { let url = try audio.finish(); try await persist(); try await model.attachToNote(noteID, url: url); bodyText = note?.body ?? bodyText; try? FileManager.default.removeItem(at: url) } }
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
    }
}

@MainActor final class NoteAudio: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var recording = false
    @Published var playing = false
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    func start() async throws {
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard allowed else { throw PocketError.unavailable("请在系统设置中允许麦克风。") }
        try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker]); try AVAudioSession.sharedInstance().setActive(true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("录音-\(UUID().uuidString).m4a")
        recorder = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue])
        guard recorder?.record() == true else { throw PocketError.unavailable("录音未能开始。") }; recording = true
    }
    func finish() throws -> URL {
        guard let recorder else { throw PocketError.unavailable("没有正在录制的声音。") }
        recorder.stop(); recording = false; self.recorder = nil; try AVAudioSession.sharedInstance().setActive(false)
        return recorder.url
    }
    func play(_ url: URL) throws {
        if playing { player?.pause(); playing = false; return }
        try AVAudioSession.sharedInstance().setCategory(.playback); try AVAudioSession.sharedInstance().setActive(true)
        player = try AVAudioPlayer(contentsOf: url); player?.delegate = self; playing = player?.play() == true
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { Task { @MainActor in playing = false } }
}
