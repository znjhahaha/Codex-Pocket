import UIKit
import SwiftUI
import UniformTypeIdentifiers
import PocketCore

final class ShareViewController: UIViewController {
    private let state = ShareState()
    override func viewDidLoad() {
        super.viewDidLoad()
        let content = ShareCaptureView(state: state, save: { [weak self] in self?.save() }, cancel: { [weak self] in self?.extensionContext?.cancelRequest(withError: NSError(domain: "PocketShare", code: NSUserCancelledError)) })
        let host = UIHostingController(rootView: content); addChild(host); host.view.frame = view.bounds; host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]; view.addSubview(host.view); host.didMove(toParent: self)
        Task { await load() }
    }
    @MainActor private func load() async {
        state.loading = true; defer { state.loading = false }
        do {
            for item in extensionContext?.inputItems as? [NSExtensionItem] ?? [] {
                if let text = item.attributedContentText?.string, !text.isEmpty { append(text) }
                for provider in item.attachments ?? [] {
                    if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                        let result = try await provider.loadData(type: UTType.image.identifier)
                        let type = provider.registeredTypeIdentifiers.compactMap(UTType.init).first { $0.conforms(to: .image) }
                        state.assets.append(ShareAsset(name: provider.suggestedName.map { $0 + "." + (type?.preferredFilenameExtension ?? "png") } ?? "图片.\(type?.preferredFilenameExtension ?? "png")", data: result, image: true))
                    } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                        let item = try await provider.loadItem(type: UTType.fileURL.identifier)
                        guard let url = item as? URL else { continue }
                        let scope = url.startAccessingSecurityScopedResource(); defer { if scope { url.stopAccessingSecurityScopedResource() } }
                        state.assets.append(ShareAsset(name: url.lastPathComponent, data: try Data(contentsOf: url), image: false))
                    } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                        if let url = try await provider.loadItem(type: UTType.url.identifier) as? URL { append(url.absoluteString) }
                    } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                        let value = try await provider.loadItem(type: UTType.plainText.identifier)
                        if let text = value as? String { append(text) } else if let data = value as? Data, let text = String(data: data, encoding: .utf8) { append(text) }
                    }
                }
            }
        } catch { state.error = "无法读取分享的内容，请重试。" }
    }
    @MainActor private func append(_ text: String) { if !state.text.contains(text) { state.text += (state.text.isEmpty ? "" : "\n\n") + text } }
    @MainActor private func save() {
        guard !state.saving else { return }; state.saving = true
        Task {
            do {
                let store = try AppStorageLocation.store()
                var note = try await store.createNote(body: StashText.quick(state.text, todo: state.todo))
                for asset in state.assets {
                    let marker = try await store.addAttachment(noteID: note.id, name: asset.name, data: asset.data, isImage: asset.image)
                    note.body += "\n\n" + marker
                    try await store.saveNote(note)
                }
                extensionContext?.completeRequest(returningItems: nil)
            } catch { state.saving = false; state.error = "未能保存全部内容，已保存的文字仍在灵感中。" }
        }
    }
}
private struct ShareAsset: Identifiable { let id = UUID(); let name: String; let data: Data; let image: Bool }
@MainActor private final class ShareState: ObservableObject {
    @Published var text = ""
    @Published var todo = false
    @Published var assets: [ShareAsset] = []
    @Published var loading = true
    @Published var saving = false
    @Published var error: String?
}
private struct ShareCaptureView: View {
    @ObservedObject var state: ShareState
    let save: () -> Void
    let cancel: () -> Void
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if state.loading { ProgressView("正在读取…") }
                TextEditor(text: $state.text).font(.body).frame(minHeight: 140)
                ForEach(state.assets) { asset in Label(asset.name, systemImage: asset.image ? "photo" : "doc").font(.subheadline) }
                Toggle("记为待办", isOn: $state.todo)
                if let error = state.error { Text(error).font(.footnote).foregroundStyle(.red) }
            }.padding(20).navigationTitle("存到灵感").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: cancel) }; ToolbarItem(placement: .confirmationAction) { Button(state.saving ? "保存中…" : "保存", action: save).disabled(state.loading || state.saving || (state.text.isEmpty && state.assets.isEmpty)) } }
        }.tint(Color(red: 0.44, green: 0.34, blue: 0.55))
    }
}
private extension NSItemProvider {
    func loadData(type: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in loadDataRepresentation(forTypeIdentifier: type) { data, error in
            if let error { continuation.resume(throwing: error) } else if let data { continuation.resume(returning: data) } else { continuation.resume(throwing: PocketError.protocolFailure("share_data")) }
        } }
    }
    func loadItem(type: String) async throws -> NSSecureCoding {
        try await withCheckedThrowingContinuation { continuation in loadItem(forTypeIdentifier: type, options: nil) { item, error in
            if let error { continuation.resume(throwing: error) } else if let item { continuation.resume(returning: item) } else { continuation.resume(throwing: PocketError.protocolFailure("share_item")) }
        } }
    }
}
