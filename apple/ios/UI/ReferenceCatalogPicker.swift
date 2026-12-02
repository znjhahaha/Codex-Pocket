import SwiftUI
import PocketCore

struct ReferenceCatalogPicker: View {
    let context: ReferenceContext
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var reading: ReferenceCatalogReading?
    @State private var failure: String?
    @State private var loading = false
    @State private var reload = 0
    @State private var path: String?
    @State private var parents: [String?] = []
    @State private var directories: [ReferenceDirectory] = []
    private let groups = [("file", "文件", "doc"), ("skill", "技能", "sparkles"), ("mention", "插件", "puzzlepiece.extension")]
    init(context: ReferenceContext) { self.context = context }

    var body: some View {
        List {
            if !parents.isEmpty {
                Button("上一级", systemImage: "arrow.turn.up.left") { path = parents.removeLast(); query = "" }
            }
            if loading { ProgressView("正在读取目录").accessibilityIdentifier("reference-loading") }
            if let failure {
                Section {
                    Text(failure).foregroundStyle(.secondary).accessibilityIdentifier("reference-error")
                    Button("重新读取") { reload += 1 }
                }
            }
            if let reading, reading.path == path, reading.query == ReferenceCatalog.query(query) {
                if query.isEmpty, !directories.isEmpty {
                    Section("文件夹") {
                        ForEach(directories) { directory in
                            Button { parents.append(path); path = directory.path } label: {
                                Label(directory.name, systemImage: "folder")
                            }.accessibilityIdentifier("reference-folder-" + directory.name)
                        }
                    }
                }
                ForEach(groups, id: \.0) { group in
                    let entries = reading.catalog.entries.filter { $0.type == group.0 }
                    if !entries.isEmpty {
                        Section(group.1) {
                            ForEach(entries, id: \.wireID) { entry in
                                Button {
                                    do { try model.insertReference(entry, from: reading); dismiss() }
                                    catch { self.failure = PocketModel.friendly(error) }
                                } label: {
                                    Label {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(entry.displayName).foregroundStyle(.primary)
                                            Text(entry.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                        }
                                    } icon: { Image(systemName: group.2) }
                                }.accessibilityIdentifier("reference-entry-\(entry.type)-\(entry.name)")
                            }
                        }
                    }
                }
                if reading.catalog.entries.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "目录中没有可引用的项目" : "没有找到匹配的项目", systemImage: "magnifyingglass")
                }
                if reading.catalog.truncated {
                    Text("目录较大，仅显示部分结果。请缩小搜索范围。").font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("reference-truncated")
                }
                if reading.catalog.unsupported.contains("skills/list") { Text("这台电脑暂未提供技能目录。").font(.footnote).foregroundStyle(.secondary) }
                if reading.catalog.unsupported.contains("plugin/list") { Text("这台电脑暂未提供可引用的插件。").font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("reference-plugin-unsupported") }
            }
        }
        .navigationTitle("引用文件、技能或插件").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索名称或路径")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        .task(id: Request(path: path, query: query, reload: reload)) {
            reading = nil; directories = []; failure = nil; loading = true
            do {
                try await Task.sleep(for: .milliseconds(180))
                let loaded = try await model.loadReferenceCatalog(context: context, path: path, query: query)
                reading = loaded; loading = false
                guard query.isEmpty else { return }
                let folders = try await model.loadReferenceDirectories(context: context, path: path)
                try Task.checkCancellation()
                directories = folders
            } catch is CancellationError { }
            catch { if !Task.isCancelled { failure = PocketModel.friendly(error); loading = false } }
        }
        .onChange(of: (try? model.checkReferenceContext(context)) != nil, initial: true) { _, current in
            if !current { dismiss() }
        }
    }
    private struct Request: Equatable { let path: String?; let query: String; let reload: Int }
}
