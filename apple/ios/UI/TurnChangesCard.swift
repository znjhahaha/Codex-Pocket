import SwiftUI
import PocketCore

// Android `ui/TurnChangesCard.kt`: the card a finished turn's changes are summed up on, drawn after the turn's final
// visible row.
//
// How the conversation view puts it to use (Android `rememberTurnChangeCards` + `Transcript`):
//   1. Keep the summaries the rows were worked out for, computed off the main actor if the list is long:
//          let rows = ConversationPresentation.rows(timeline, expanded: expandedProcesses)
//          let cards = changeSummaryRows(timeline: timeline,
//              rows: rows.map { RecapRow(id: $0.id, keys: $0.items.map(\.id), folded: $0.processID != nil) })
//      Pass the full `model.timeline`: a turn is only summed up once it is terminal, and `completedTurns` is part of
//      that evidence.
//   2. Before drawing, drop a summary whose turn the fresh snapshot now reports running (the old value may outlive
//      the snapshot it was computed for):
//          summary.turnId != timeline.activeTurn && timeline.turns[summary.turnId]?.status != "inProgress"
//   3. After each row (the `.row(let row)` branch of `ConversationView.transcriptEntry(_:)`, after the row content and
//      before its `.padding(.top, row.top)`; likewise the `ForEach` in `SubagentReader`), draw the cards keyed by the
//      row's id, stacked under the row:
//          ForEach(cards[row.id] ?? []) { summary in
//              TurnChangesCard(summary: summary) { item in openDiff(item) }
//          }
//      The card carries its own 12pt top gap, as Android's does; `onDetail` receives the item to show: its `diff` is
//      the review of every file (`summary.review()`) or of one file (`summary.review(file:)`), and its `id` is the
//      morph source key `"detail:<id>"`.
//   4. The card expands its own file list (3 shown, 30 more at a time); nothing outside needs to hold that state.

/// Android `pocketDiffColors()`: added lines in green, removed in red, each tuned for light and dark.
private enum TurnChangeInk {
    static let add = PColor.adaptive(0x1A7F37, 0x3FB950)
    static let remove = PColor.adaptive(0xCF222E, 0xF85149)
}

/// One turn's changes: how many files, the lines they added and removed when those can be counted, and the files
/// themselves with a way into each diff. Android `TurnChangesCard`.
struct TurnChangesCard: View {
    let summary: TurnChangeSummary
    let onDetail: (TimelineItem) -> Void
    @State private var shown = 3
    private var motion = PocketMotionPolicy()

    init(summary: TurnChangeSummary, onDetail: @escaping (TimelineItem) -> Void) {
        self.summary = summary; self.onDetail = onDetail
    }

    private var collapsed: Bool { shown >= summary.files.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(PColor.line.opacity(0.5)).frame(height: 1)
            ForEach(summary.files.prefix(shown)) { file in fileRow(file) }
            if summary.files.count > 3 { moreRow }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PColor.surface, in: RoundedRectangle(cornerRadius: PRadii.control, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: PRadii.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: PRadii.control, style: .continuous)
            .strokeBorder(PColor.line.opacity(0.6), lineWidth: 1).allowsHitTesting(false))
        .padding(.top, 12)
        .pocketMorphSource("detail:\(summary.review().id)", radius: PRadii.control)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("turn-changes:\(summary.turnId)")
        .onChange(of: summary.turnId) { _, _ in shown = 3 }
    }

    private var header: some View {
        HStack(spacing: 10) {
            PocketGlyph(icon: "Description", size: 22).foregroundStyle(PColor.inkMuted)
            VStack(alignment: .leading, spacing: 0) {
                Text("已编辑 \(summary.files.count) 个文件")
                    .pocketText(PType.titleSmall)
                    .foregroundStyle(PColor.ink)
                HStack(spacing: 7) {
                    if !summary.counted.isEmpty {
                        Text("+\(summary.additions)").pocketText(PType.labelSmall).foregroundStyle(TurnChangeInk.add)
                        Text("−\(summary.deletions)").pocketText(PType.labelSmall).foregroundStyle(TurnChangeInk.remove)
                    }
                    if summary.hasUnknownCounts {
                        Text("部分行数未提供").pocketText(PType.caption).foregroundStyle(PColor.inkMuted)
                    }
                }
                if !summary.cumulative {
                    Text("按已记录编辑统计").pocketText(PType.caption).foregroundStyle(PColor.inkMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { onDetail(summary.review()) } label: {
                Text("查看变更").pocketText(PType.label).lineLimit(1)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(minHeight: PSpace.touch)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PocketRowButtonStyle())
            .accessibilityIdentifier("turn-changes-review:\(summary.turnId)")
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 10)
    }

    private func fileRow(_ file: ChangedFile) -> some View {
        Button { onDetail(summary.review(file: file)) } label: {
            HStack(spacing: 8) {
                Text(file.path.replacingOccurrences(of: "\\", with: "/"))
                    .pocketText(PType.bodySmall)
                    .foregroundStyle(PColor.ink)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if changeLineCountsKnown(file) {
                    Text("+\(file.additions)").pocketText(PType.caption).foregroundStyle(TurnChangeInk.add)
                    Text("−\(file.deletions)").pocketText(PType.caption).foregroundStyle(TurnChangeInk.remove)
                } else {
                    Text(file.kind == "rename" ? "重命名" : "查看").pocketText(PType.caption).foregroundStyle(PColor.inkMuted)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PocketRowButtonStyle())
        .accessibilityIdentifier("turn-changes-file:\(summary.turnId):\(file.id)")
    }

    private var moreRow: some View {
        let collapse = collapsed
        let remaining = min(30, summary.files.count - shown)
        return HStack(spacing: 0) {
            Button {
                withAnimation(motion.animation(PocketMotion.unfold)) {
                    shown = collapse ? 3 : min(shown + 30, summary.files.count)
                }
            } label: {
                HStack(spacing: 0) {
                    Text(collapse ? "收起文件" : "再显示 \(remaining) 个文件").pocketText(PType.label).lineLimit(1)
                    PocketGlyph(icon: collapse ? "ExpandLess" : "ExpandMore", size: 18)
                }
                .foregroundStyle(PColor.ink)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(minHeight: PSpace.touch)
                .contentShape(Rectangle())
            }
            .buttonStyle(PocketRowButtonStyle())
            .accessibilityIdentifier("turn-changes-more:\(summary.turnId)")
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
