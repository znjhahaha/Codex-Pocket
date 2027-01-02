import SwiftUI
import PocketCore

/// What a turn's change card opens: the review of every changed file (`TurnChangeSummary.review()`), or of one
/// (`review(file:)`). Each entry is a diff of the file as it now stands.
struct ConversationChangeDetail: View {
    let item: TimelineItem

    init(item: TimelineItem) { self.item = item }

    private var changes: [JSON] { item.raw["changes"].array }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(changes.enumerated()), id: \.offset) { _, change in
                    let path = change["path"].string
                    let diff = change["diff"].string
                    VStack(alignment: .leading, spacing: 6) {
                        if !path.isEmpty {
                            Text(path.replacingOccurrences(of: "\\", with: "/"))
                                .pocketText(PType.label).foregroundStyle(PColor.ink)
                                .textSelection(.enabled)
                        }
                        if !diff.isEmpty { CodeBlock(text: diff, language: "diff") }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(16).frame(maxWidth: 720).frame(maxWidth: .infinity, alignment: .top)
        }
        .background(PColor.background)
        .pocketNavigation(title: changes.count > 1 ? "变更 · \(changes.count) 个文件" : "变更")
        .accessibilityIdentifier("change-detail")
    }
}
