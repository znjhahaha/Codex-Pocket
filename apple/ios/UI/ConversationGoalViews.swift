import SwiftUI
import PocketCore

/// The goal the conversation works towards, as set on the computer or from this phone: shown under the header while
/// there is one, and a tap opens it. Port of Android `ConversationGoalStrip`.
struct ConversationGoalStrip: View {
    let goal: JSON?
    let onOpen: (() -> Void)?

    var body: some View {
        if let shown = ConversationGoal.shown(goal) {
            let paused = ConversationGoal.paused(shown)
            Button { onOpen?() } label: {
                HStack(spacing: 8) {
                    PocketGlyph(icon: "Checklist", size: 15).foregroundStyle(paused ? PColor.inkMuted : PColor.accent)
                    Text(ConversationGoal.objective(shown)).pocketText(PType.caption).foregroundStyle(paused ? PColor.inkMuted : PColor.ink)
                        .lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    if paused { Text("已暂停").pocketText(PType.caption).foregroundStyle(PColor.inkMuted) }
                }.padding(.horizontal, 12).padding(.vertical, 8)
                    .background(PColor.sunken, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .padding(.horizontal, 16).padding(.vertical, 2)
            }.buttonStyle(PocketRowButtonStyle()).disabled(onOpen == nil).accessibilityIdentifier("conversation-goal")
        }
    }
}

/// Edits the goal: a new objective, paused or resumed, or cleared. Port of Android `GoalSheet`.
struct ConversationGoalSheet: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    @State private var objective = ""
    @State private var submitting = false

    init(objective: String = "") { _objective = State(initialValue: objective) }

    private var goal: JSON? { ConversationGoal.shown(model.goal) }
    private var canSet: Bool { model.supports("thread/goal/set") }
    private var canClear: Bool { model.supports("thread/goal/clear") }
    private var blank: Bool { objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                TextField("这轮对话要达成什么", text: $objective, axis: .vertical).lineLimit(3...8).pocketTextField()
                    .accessibilityIdentifier("goal-objective")
                Button(submitting ? "正在提交" : "保存") { submit { try await model.setGoal(objective: objective) } }
                    .buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity)
                    .disabled(submitting || !canSet || blank).accessibilityIdentifier("goal-save")
                if let goal {
                    let paused = ConversationGoal.paused(goal)
                    Button { submit { try await model.setGoal(objective: objective, paused: !paused) } } label: {
                        PRow(title: paused ? "恢复目标" : "暂停目标", icon: paused ? "PlayCircle" : "StopCircle")
                    }.disabled(submitting || !canSet)
                    Button { submit { try await model.setGoal(objective: nil) } } label: {
                        PRow(title: "清除目标", icon: "DeleteOutline", chevron: false)
                    }.disabled(submitting || !canClear)
                }
            }.padding(16)
        }
    }

    private func submit(_ work: @escaping @MainActor () async throws -> Void) {
        submitting = true
        model.run("goal") {
            defer { submitting = false }
            try await work()
            dismiss()
        }
    }
}
