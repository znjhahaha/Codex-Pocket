import SwiftUI
import PocketCore

struct AssistantFolderEditor: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    let context: AssistantContext
    @State private var folder: String
    @State private var pending: String?
    @State private var working = false
    @State private var feedback: String?
    @FocusState private var editingPath: Bool
    init(initialFolder: String, context: AssistantContext) {
        self.context = context; _folder = State(initialValue: initialFolder)
    }
    private var current: Bool { (try? model.checkAssistantFolderScope(context)) != nil }
    var body: some View {
        AssistantPage {
            AssistantLabeledField(title: "电脑上的绝对路径") {
                TextField("完整本地目录", text: $folder)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .pocketTextField(focus: $editingPath).submitLabel(.done).onSubmit { editingPath = false }
                    .disabled(working || pending != nil).accessibilityIdentifier("assistant-folder-path")
            }
            Text("之后的新对话把资料存到这里；已有对话继续使用各自的目录。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
            if let feedback { Text(feedback).pocketText(PType.bodySmall).foregroundStyle(PColor.muted).accessibilityIdentifier("assistant-folder-feedback") }
            if pending != nil {
                Button { submit(readOnly: true) } label: { Text("读取保存结果").frame(maxWidth: .infinity) }
                    .buttonStyle(PocketButtonStyle(primary: true)).accessibilityIdentifier("assistant-folder-readback")
                    .disabled(working || !current || !model.online)
            } else {
                Button { submit(readOnly: false) } label: { Text("保存默认目录").frame(maxWidth: .infinity) }
                    .buttonStyle(PocketButtonStyle(primary: true)).accessibilityIdentifier("assistant-folder-save")
                    .disabled(working || !current || !model.online || folder.isEmpty || folder == model.assistant.raw["defaultFolder"].string)
            }
        }.pocketNavigation(title: "默认资料目录")
            .task {
                if let entry = model.outbox.last(where: { $0.computer == context.computer && $0.method == "assistant/prepare" && $0.params["scopeId"].string == context.identity && $0.params["folder"].optionalString != nil && $0.state.unresolved }) {
                    folder = entry.params["folder"].string; pending = folder
                    feedback = "上次保存结果尚未确认，可以读取电脑上的结果。"
                }
            }
    }
    private func submit(readOnly: Bool) {
        guard !working else { return }
        let requested = pending ?? folder
        do { try AssistantFolder.validate(requested); try model.checkAssistantFolderScope(context) }
        catch { feedback = PocketModel.friendly(error); return }
        working = true; feedback = nil
        editingPath = false
        if !readOnly { pending = requested }
        Task { @MainActor in
            defer { working = false }
            do {
                if readOnly { _ = try await model.verifyAssistantDefaultFolder(requested, context: context) }
                else { _ = try await model.saveAssistantDefaultFolder(requested, context: context) }
                dismiss()
            } catch {
                // prepare writes the directory before starting the host, so even a startup
                // refusal can leave the selected directory saved. Resolve it by reading only.
                feedback = PocketModel.friendly(error)
            }
        }
    }
}

struct AssistantConversationFolderEditor: View {
    @EnvironmentObject private var model: PocketModel
    let folders: [String]
    let create: (String?) -> Void
    @State private var custom = false
    @State private var path = ""
    private var validation: String? {
        guard custom else { return nil }
        do { try AssistantFolder.validate(path); return nil }
        catch { return PocketModel.friendly(error) }
    }
    var body: some View {
        AssistantPage {
            PSection("会话资料父目录") {
                Button { custom = false } label: { choice("沿用电脑默认目录", subtitle: model.assistant.raw["defaultFolder"].optionalString ?? "未配置时使用 Pocket 专用资料目录", icon: "Folder", selected: !custom) }.accessibilityIdentifier("assistant-folder-default")
                Button { custom = true } label: { choice("选择其他目录", icon: "Edit", selected: custom) }.accessibilityIdentifier("assistant-folder-custom")
            }
            if custom {
                AssistantLabeledField(title: "电脑上的绝对路径") {
                    TextField("D:\\Pocket\\Conversations", text: $path).textInputAutocapitalization(.never).autocorrectionDisabled().pocketTextField().accessibilityIdentifier("assistant-folder-path")
                }
                if let validation { Text(validation).pocketText(PType.bodySmall).foregroundStyle(PColor.warning) }
            }
            if !folders.isEmpty {
                PSection("已有资料目录") {
                    ForEach(folders, id: \.self) { folder in Button { path = folder; custom = true } label: {
                        choice(folder, icon: "Folder", selected: custom && path == folder)
                    } }
                }
            }
            Text("电脑会核验目录，并为每个新会话创建独立子目录。这里保存会话资料，任务仍使用所选项目的工作目录。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
            Button { create(custom ? path : nil) } label: { Text("新建对话").frame(maxWidth: .infinity) }
                .buttonStyle(PocketButtonStyle(primary: true)).disabled(!model.online || model.busy.contains("assistant-switch") || validation != nil)
                .accessibilityIdentifier("assistant-folder-confirm")
        }.pocketNavigation(title: "新助理对话")
    }
    private func choice(_ title: String, subtitle: String? = nil, icon: String, selected: Bool) -> some View {
        HStack(spacing: 0) {
            PRow(title: title, subtitle: subtitle, icon: icon, chevron: false)
            if selected { PocketGlyph(icon: "Check", size: 18).foregroundStyle(PColor.accent).padding(.trailing, 12) }
        }.background(selected ? PColor.accentSoft : .clear, in: RoundedRectangle(cornerRadius: PRadii.control))
    }
}
