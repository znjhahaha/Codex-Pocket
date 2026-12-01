import UIKit
import SwiftUI
import UniformTypeIdentifiers
import WidgetKit
import PocketCore

final class ShareViewController: UIViewController {
    private let state = ShareState()
    override func viewDidLoad() {
        super.viewDidLoad()
        let content = ShareCaptureView(state: state, save: { [weak self] in self?.save() },
            retry: { [weak self] in Task { await self?.load() } },
            finish: { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) },
            cancel: { [weak self] in self?.extensionContext?.cancelRequest(withError: NSError(domain: "PocketShare", code: NSUserCancelledError)) })
        let host = UIHostingController(rootView: content)
        addChild(host); host.view.frame = view.bounds; host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view); host.didMove(toParent: self)
        Task { await load() }
    }
    @MainActor private func load() async {
        guard !state.saving else { return }
        state.loading = true; defer { state.loading = false }
        for (itemIndex, item) in (extensionContext?.inputItems as? [NSExtensionItem] ?? []).enumerated() {
            let textID = "\(itemIndex):text"
            if !state.loaded.contains(textID), let text = item.attributedContentText?.string, !text.isEmpty {
                append(text); state.loaded.insert(textID)
            }
            for (index, provider) in (item.attachments ?? []).enumerated() {
                let id = "\(itemIndex):\(index)"
                guard !state.loaded.contains(id) else { continue }
                do {
                    try await read(provider, id: id)
                    state.saved = false
                    state.loaded.insert(id); state.loadErrors.removeValue(forKey: id)
                } catch {
                    state.loadErrors[id] = provider.suggestedName ?? "第 \(index + 1) 项"
                }
            }
        }
    }
    @MainActor private func read(_ provider: NSItemProvider, id: String) async throws {
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            let type = provider.registeredTypeIdentifiers.compactMap { UTType($0) }.first { $0.conforms(to: .image) } ?? .image
            let data = try await provider.loadData(type: type.identifier)
            let ext = type.preferredFilenameExtension ?? "png"
            let suggested = provider.suggestedName ?? "图片"
            let name = URL(fileURLWithPath: suggested).pathExtension.isEmpty ? suggested + "." + ext : suggested
            state.assets.append(ShareAsset(id: id, name: name, data: data, image: true))
        } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let item = try await provider.loadItem(type: UTType.fileURL.identifier)
            let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
            guard let url, url.isFileURL else { throw PocketError.protocolFailure("share_file") }
            let scope = url.startAccessingSecurityScopedResource(); defer { if scope { url.stopAccessingSecurityScopedResource() } }
            state.assets.append(ShareAsset(id: id, name: url.lastPathComponent, data: try Data(contentsOf: url), image: false))
        } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            guard let url = try await provider.loadItem(type: UTType.url.identifier) as? URL else { throw PocketError.protocolFailure("share_url") }
            append(url.absoluteString)
        } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            let value = try await provider.loadItem(type: UTType.plainText.identifier)
            if let text = value as? String { append(text) }
            else if let data = value as? Data, let text = String(data: data, encoding: .utf8) { append(text) }
            else { throw PocketError.protocolFailure("share_text") }
        } else { throw PocketError.unavailable("无法读取这项内容。") }
    }
    @MainActor private func append(_ text: String) {
        guard !text.isEmpty, state.readText.insert(text).inserted else { return }
        state.saved = false
        state.text += (state.text.isEmpty ? "" : "\n\n") + text
        if state.recovery.noteID != nil { state.additionalText.append(StashText.quick(text, todo: state.todo)) }
    }
    @MainActor private func save() {
        guard !state.loading, !state.saving else { return }
        state.saving = true; state.error = nil
        Task {
            defer { state.saving = false }
            do {
                let store = try AppStorageLocation.store()
                if state.recovery.noteID == nil {
                    let note = try await store.createNote(body: StashText.quick(state.text, todo: state.todo))
                    state.recovery.accept(note)
                    WidgetCenter.shared.reloadAllTimelines()
                }
                guard let id = state.recovery.noteID else { throw PocketError.storage("share_note") }
                for text in state.additionalText {
                    guard let current = try await store.notes().first(where: { $0.id == id }) else { throw PocketError.storage("share_note_removed") }
                    try await store.saveNote(state.recovery.merging(into: current, additionalText: text))
                    state.recovery.acceptText(text); WidgetCenter.shared.reloadAllTimelines()
                }
                for asset in state.assets {
                    if state.recovery.marker(for: asset.id) == nil {
                        let marker = try await store.addAttachment(noteID: id, name: asset.name, data: asset.data, isImage: asset.image)
                        state.recovery.acceptAsset(id: asset.id, marker: marker)
                    }
                    guard let current = try await store.notes().first(where: { $0.id == id }) else { throw PocketError.storage("share_note_removed") }
                    try await store.saveNote(state.recovery.merging(into: current))
                    state.savedAssets.insert(asset.id); WidgetCenter.shared.reloadAllTimelines()
                }
                state.saved = true
                if state.loadErrors.isEmpty { extensionContext?.completeRequest(returningItems: nil) }
            } catch {
                state.error = state.recovery.noteID == nil ? "未能保存，请重试。" : "还有内容没存好。重试会继续保存到同一条灵感。"
            }
        }
    }
}

private struct ShareAsset: Identifiable { let id: String; let name: String; let data: Data; let image: Bool }
@MainActor private final class ShareState: ObservableObject {
    @Published var text = ""
    @Published var todo = false
    @Published var assets: [ShareAsset] = []
    @Published var loading = true
    @Published var saving = false
    @Published var saved = false
    @Published var error: String?
    @Published var loadErrors: [String: String] = [:]
    @Published var recovery = StashCaptureRecovery()
    @Published var savedAssets: Set<String> = []
    var loaded: Set<String> = []
    var readText: Set<String> = []
    var additionalText: [String] = []
}

private struct ShareCaptureView: View {
    @ObservedObject var state: ShareState
    let save: () -> Void
    let retry: () -> Void
    let finish: () -> Void
    let cancel: () -> Void
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if state.loading { ProgressView("正在读取…") }
                    TextEditor(text: $state.text).font(.body).frame(minHeight: 140)
                        .disabled(state.loading || state.saving || state.recovery.noteID != nil)
                    ForEach(state.assets) { asset in
                        HStack {
                            Label(asset.name, systemImage: asset.image ? "photo" : "doc").font(.subheadline)
                            Spacer()
                            if state.savedAssets.contains(asset.id) { Image(systemName: "checkmark").accessibilityLabel("已保存") }
                        }
                    }
                    Toggle("记为待办", isOn: $state.todo).disabled(state.saving || state.recovery.noteID != nil)
                    if !state.loadErrors.isEmpty {
                        Text("有 \(state.loadErrors.count) 项尚未读取：\(state.loadErrors.values.sorted().joined(separator: "、"))").font(.footnote)
                        Button("重试读取", action: retry).disabled(state.loading || state.saving)
                    }
                    if state.saved { Text("已读取的内容已存到灵感。").font(.footnote).foregroundStyle(.secondary) }
                    if let error = state.error { Text(error).font(.footnote).foregroundStyle(.red) }
                }.padding(20)
            }.navigationTitle("存到灵感").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(state.saved ? "完成" : "取消", action: state.saved ? finish : cancel).disabled(state.saving)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(state.saving ? "保存中…" : state.loadErrors.isEmpty ? "保存" : "保存已读取内容", action: save)
                            .disabled(state.loading || state.saving || (state.text.isEmpty && state.assets.isEmpty))
                    }
                }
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
