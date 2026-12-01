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
        PocketPage {
            PSection("电脑上的目录") {
                TextField("完整本地目录", text: $folder)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($editingPath).submitLabel(.done).onSubmit { editingPath = false }
                    .disabled(working || pending != nil).padding().accessibilityIdentifier("assistant-folder-path")
            }
            Text("之后的新对话把资料存到这里；已有对话继续使用各自的目录。").font(.footnote).foregroundStyle(PColor.muted)
            if let feedback { Text(feedback).font(.footnote).foregroundStyle(PColor.muted).accessibilityIdentifier("assistant-folder-feedback") }
            if pending != nil {
                Button("读取保存结果") { submit(readOnly: true) }
                    .buttonStyle(PocketButtonStyle(primary: true)).accessibilityIdentifier("assistant-folder-readback")
                    .disabled(working || !current || !model.online)
            } else {
                Button("保存默认目录") { submit(readOnly: false) }
                    .buttonStyle(PocketButtonStyle(primary: true)).accessibilityIdentifier("assistant-folder-save")
                    .disabled(working || !current || !model.online || folder.isEmpty || folder == model.assistant.raw["defaultFolder"].string)
            }
        }.navigationTitle("默认资料目录").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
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
