import SwiftUI
import PocketCore

/// LiveTurnStatus.kt: one bottom summary, with a thought placeholder only when
/// the active native turn is thinking. Completed historical summaries stay put.
struct ConversationLiveStatus: View {
    let timeline: Timeline
    let online: Bool
    @State private var expanded = false
    private var motion = PocketMotionPolicy()
    init(timeline: Timeline, online: Bool) { self.timeline = timeline; self.online = online }
    private var work: [TimelineItem] {
        timeline.items.filter { $0.turnID == timeline.activeTurn && $0.kind != "userMessage" && ConversationPresentation.visible($0) }
    }
    private var active: Bool {
        guard let id = timeline.activeTurn, !timeline.completedTurns.contains(id) else { return false }
        return timeline.turns[id].map { $0.status == "inProgress" } ?? true
    }
    private var compacting: Bool { work.contains { $0.kind == "contextCompaction" && !$0.complete } }
    private var thinking: Bool { !work.contains { $0.kind != "reasoning" && $0.kind != "contextCompaction" && !$0.complete } }
    private var parts: [String] {
        guard let item = work.last, item.kind == "reasoning" else { return [] }
        return item.raw["summary"].array.compactMap { part in
            let text = part.optionalString ?? part["text"].optionalString
            return text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
    }
    var body: some View {
        if active {
            if compacting && online {
                HStack(spacing: 6) {
                    PocketGlyph(icon: "FoldVertical", size: 16)
                    Text("正在压缩上下文").pocketText(PType.bodySmall)
                }.foregroundStyle(PColor.muted).padding(.vertical, 2)
            } else if let last = parts.last {
                Button { withAnimation(motion.animation(PocketMotion.entrance)) { expanded.toggle() } } label: {
                    Group {
                        if expanded {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 10) {
                                    ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                                        summary(part, active: index == parts.count - 1 && thinking && online)
                                    }
                                }.padding(.bottom, 10)
                            }.frame(maxHeight: 240).fixedSize(horizontal: false, vertical: true)
                        } else { summary(last, active: thinking && online).lineLimit(2) }
                    }.padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("live-reasoning-toggle")
                    .accessibilityValue(expanded ? "已展开摘要" : "已收起摘要")
            } else if thinking && online {
                HStack(spacing: 8) {
                    PocketGlyph(icon: "Sparkle", size: 16, working: true)
                    Text("正在思考").pocketText(PType.body).modifier(ConversationReasoningSweep(active: true))
                }.foregroundStyle(PColor.muted).padding(.vertical, 12)
                    .accessibilityIdentifier("live-thinking-placeholder")
            }
        }
    }
    private func summary(_ text: String, active: Bool) -> some View {
        Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
            .pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
            .frame(maxWidth: .infinity, alignment: .leading).modifier(ConversationReasoningSweep(active: active))
    }
}

private struct ConversationReasoningSweep: ViewModifier {
    let active: Bool
    @Environment(\.scenePhase) private var scene
    @State private var visible = false
    @State private var start = Date()
    private var motion = PocketMotionPolicy()
    init(active: Bool) { self.active = active }
    func body(content: Content) -> some View {
        content.overlay {
            if active && motion.allowed && scene == .active && visible {
                GeometryReader { geometry in
                    TimelineView(.animation) { clock in
                        let phase = CGFloat(clock.date.timeIntervalSince(start).truncatingRemainder(dividingBy: 1.4) / 1.4)
                        let band = max(1, geometry.size.width * 0.18)
                        let center = -band + (geometry.size.width + 2 * band) * phase
                        LinearGradient(colors: [PColor.muted, PColor.ink, PColor.muted], startPoint: .leading, endPoint: .trailing)
                            .frame(width: band * 2).offset(x: center - band)
                    }.mask(content)
                }.allowsHitTesting(false)
            }
        }.onAppear { visible = true; start = Date() }.onDisappear { visible = false }
    }
}
