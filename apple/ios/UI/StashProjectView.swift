import SwiftUI
import PocketCore

struct StashProjectPicker: View {
    @EnvironmentObject private var model: PocketModel
    let selected: String?
    let choose: (String?) -> Void
    @State private var query = ""
    private var paths: [String] { Array(Set(model.notes.compactMap(\.project) + model.chats.map(\.cwd))).filter { !$0.isEmpty && (query.isEmpty || $0.localizedCaseInsensitiveContains(query)) }.sorted() }
    var body: some View {
        VStack(spacing: 10) {
            TextField("搜索或输入项目路径", text: $query).pocketTextField().padding(.horizontal, 14)
            ScrollView {
                VStack(spacing: 0) {
                    Button { choose(nil) } label: { PRow(title: "不关联项目", icon: selected == nil ? "Check" : "Folder", chevron: false) }
                    ForEach(paths, id: \.self) { path in
                        Button { choose(path) } label: { PRow(title: SessionsPresentation.pathName(path), subtitle: path, icon: selected == path ? "Check" : "Folder", chevron: false) }
                    }
                }.padding(.horizontal, 14)
            }
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !paths.contains(query) {
                Button("使用这个路径") { choose(query.trimmingCharacters(in: .whitespacesAndNewlines)) }.buttonStyle(PocketButtonStyle(primary: true)).padding(.horizontal, 14)
            }
        }.pocketScreen().pocketNavigation(title: "关联项目")
    }
}

struct StashImplementationSheet: View {
    let note: StashNote
    let choose: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("新开一个会话，这条灵感和图片会填好，选好项目后由你点发送").pocketText(PType.bodySmall).foregroundStyle(PColor.muted).padding(.horizontal, 20).padding(.bottom, 8)
            Button { choose(false) } label: { PRow(title: "直接在项目里开发", subtitle: note.project.map { "默认项目：" + SessionsPresentation.pathName($0) }, icon: "Edit", chevron: false) }
            Button { choose(true) } label: { PRow(title: "新建 git worktree 开发", subtitle: "让 Codex 在单独的分支和目录里做", icon: "CallSplit", chevron: false) }
            Spacer(minLength: 0)
        }.padding(.horizontal, 10).pocketScreen().pocketNavigation(title: "实施 #\(note.id)")
    }
}
