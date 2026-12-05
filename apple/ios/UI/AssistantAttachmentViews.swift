import SwiftUI
import PocketCore
import PhotosUI
import UniformTypeIdentifiers

@MainActor final class AssistantAttachmentDraft: ObservableObject {
    @Published private(set) var items: [DraftAttachment] = []
    private(set) var scope = ""
    func load(_ scope: String, model: PocketModel) async throws {
        self.scope = scope
        guard let store = model.store else { return }
        let draft = try await store.readAttachmentDraft(scope: scope)
        let journal = try await store.outbox(computer: model.computer?.id ?? "")
        guard self.scope == scope else { return }
        let retained = journal.filter { $0.scope == scope && ($0.state == .waiting || $0.state.unresolved || $0.state == .accepted) }
            .reduce(into: Set<String>()) { $0.formUnion($1.attachmentIDs ?? []) }
        items = draft.items.filter { !retained.contains($0.id) }
    }
    func add(_ urls: [URL], model: PocketModel) async throws {
        let capturedScope = scope
        guard items.count + urls.count <= 4 else { throw PocketError.unavailable("每条消息最多 4 个附件") }
        for url in urls { _ = try await model.addAssistantAttachment(url: url, scope: capturedScope) }
        if scope == capturedScope { try await load(scope, model: model) }
    }
    func remove(_ id: String, model: PocketModel) async throws {
        guard let store = model.store else { return }
        var draft = try await store.readAttachmentDraft(scope: scope)
        draft.items.removeAll { $0.id == id }; draft.revision &+= 1
        try await store.saveAttachmentDraft(draft, scope: scope)
        try await load(scope, model: model)
    }
}

struct AssistantAttachmentStrip: View {
    @EnvironmentObject private var model: PocketModel
    @ObservedObject var draft: AssistantAttachmentDraft
    var body: some View {
        if !draft.items.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(draft.items) { item in
                        Button { model.run { try await draft.remove(item.id, model: model) } } label: {
                            HStack(spacing: 5) {
                                PocketGlyph(icon: item.input["mime"].string.hasPrefix("image/") ? "Image" : "Description", size: 14)
                                Text(item.name).pocketText(PType.labelSmall).lineLimit(1).frame(maxWidth: 168)
                                PocketGlyph(icon: "Close", size: 12)
                            }.padding(.horizontal, 10).padding(.vertical, 6).background(PColor.fillStrong, in: Capsule()).frame(minHeight: 48)
                        }.buttonStyle(PocketRowButtonStyle()).accessibilityLabel("移除附件 " + item.name)
                    }
                }
            }.scrollIndicators(.hidden)
        }
    }
}

struct AssistantAttachmentPicker: View {
    @EnvironmentObject private var model: PocketModel
    @ObservedObject var draft: AssistantAttachmentDraft
    @State private var importing = false
    @State private var photos: [PhotosPickerItem] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AssistantAttachmentStrip(draft: draft)
            HStack(spacing: 8) {
                PhotosPicker(selection: $photos, maxSelectionCount: max(1, 4 - draft.items.count), matching: .images) { PocketLabel("图片", icon: "Image") }.buttonStyle(PocketButtonStyle())
                Button { importing = true } label: { PocketLabel("文本文件", icon: "Description") }.buttonStyle(PocketButtonStyle())
            }.disabled(draft.items.count >= 4)
            Text("最多 4 个附件；图片 8 MiB，UTF-8 文本 256 KiB。").pocketText(PType.caption).foregroundStyle(PColor.muted)
        }.fileImporter(isPresented: $importing, allowedContentTypes: [.image, .plainText, .data], allowsMultipleSelection: true) { result in
            model.run("assistant-attachments") { try await draft.add(result.get(), model: model) }
        }.onChange(of: photos) { _, chosen in
            model.run("assistant-attachments") {
                for photo in chosen {
                    guard let data = try await photo.loadTransferable(type: Data.self) else { throw PocketError.unavailable("无法读取所选图片") }
                    let converted: Data
                    if (try? AssistantAttachments.captured(data, name: "图片")) != nil { converted = data }
                    else if let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.9) { converted = jpeg }
                    else { throw PocketError.unavailable("无法读取所选图片") }
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
                    try converted.write(to: url, options: .atomic)
                    defer { try? FileManager.default.removeItem(at: url) }
                    try await draft.add([url], model: model)
                }
                photos = []
            }
        }
    }
}

struct AssistantToolsSheet: View {
    @EnvironmentObject private var model: PocketModel
    private var dismiss = PocketDismiss()
    @ObservedObject var attachments: AssistantAttachmentDraft
    @Binding var project: String
    init(attachments: AssistantAttachmentDraft, project: Binding<String>) {
        self.attachments = attachments; _project = project
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text("这条消息关于").pocketText(PType.labelSmall).foregroundStyle(PColor.muted).padding(10)
                Button { project = ""; dismiss() } label: { PRow(title: "助理工作区", icon: "AssistantMark", chevron: false) }
                ForEach(model.assistantWorkspaces) { chat in
                    Button { project = chat.id; dismiss() } label: { PRow(title: chat.title, subtitle: chat.cwd, icon: "Folder", chevron: false) }
                }
                Divider().padding(.vertical, 8).padding(.horizontal, 10)
                Text("引用灵感（输入 # 也可以）").pocketText(PType.labelSmall).foregroundStyle(PColor.muted).padding(.horizontal, 10)
                ForEach(model.notes.filter { !$0.done && !$0.body.isEmpty }.prefix(4)) { note in
                    Button { model.updateAssistantDraft(model.assistantDraft.trimmingCharacters(in: .whitespacesAndNewlines) + " " + note.marker + " "); dismiss() } label: {
                        PRow(title: note.title, subtitle: "#\(note.id)", icon: "Lightbulb", chevron: false)
                    }
                }
                Divider().padding(.vertical, 8).padding(.horizontal, 10)
                Text("附件").pocketText(PType.labelSmall).foregroundStyle(PColor.muted).padding(.horizontal, 10)
                AssistantAttachmentPicker(draft: attachments).padding(.horizontal, 6)
            }.padding(.horizontal, 10).pocketSheetContent()
        }.pocketScreen().pocketNavigation(title: "项目与附件")
    }
}
