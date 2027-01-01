import SwiftUI
import PocketCore

/// AgentModePanel.kt: another agent's mode standing where Codex's permissions do in the composer, and the sheet of the
/// modes its agent offers.

/// What the composer's mode pill says about another agent's conversation: the mode in force, whether a change is on its
/// way, the sentence for a mode in which the agent never asks, and the icon of what kind of mode it is.
struct ComposerAgentMode: Equatable {
    let name: String?
    let pending: Bool
    let warning: String?
    let icon: String
}

/// Another agent's mode for `chat`, where its agent offers any; nil for Codex's conversations and where none is known.
@MainActor
func composerAgentMode(_ model: PocketModel, chat: Chat? = nil) -> ComposerAgentMode? {
    guard let chat = chat ?? model.selected, let modes = model.agentModesFor(chat) else { return nil }
    let current = modes.currentMode
    return ComposerAgentMode(name: current?.name, pending: model.agentModePending.contains(chat.key),
                             warning: current?.skipsConfirmation == true ? "此模式下 \(model.agentName(chat.agent)) 不会请你确认" : nil,
                             icon: current.map(agentModeIcon) ?? "ShieldCheck")
}

/// The mode in force, in the composer's own corner: what kind of mode it is by its icon (a spinner while a change is on
/// its way), and the name its agent gives it. A mode that never asks stands in the caution colour.
struct AgentModePill: View {
    let mode: ComposerAgentMode
    let open: Bool
    let action: () -> Void

    var body: some View {
        let caution = mode.warning != nil
        let ink: Color = caution ? PColor.warning : PColor.ink
        let fill: Color = caution ? PColor.warningSoft : open ? PColor.fillStrongest : PColor.fillStrong.opacity(0.75)
        let said = mode.name ?? "模式"
        Button(action: action) {
            HStack(spacing: 5) {
                if mode.pending {
                    ProgressView().controlSize(.mini).tint(ink).frame(width: 16, height: 16)
                } else {
                    PocketGlyph(icon: mode.icon, size: 16).foregroundStyle(ink)
                }
                Text(said).font(PFont.label).foregroundStyle(ink).lineLimit(1)
            }.padding(.leading, 10).padding(.trailing, 12).frame(height: 34)
                .background(fill, in: Capsule())
                .frame(minHeight: 44)
        }.buttonStyle(PocketRowButtonStyle())
            .accessibilityLabel("模式：" + said)
            .accessibilityValue(mode.pending ? "正在切换模式" : caution ? "不会请你确认" : open ? "已展开" : "已收起")
            .accessibilityIdentifier("composer-agent-mode")
    }
}

/// The modes the conversation's agent offers, the one in force marked. A mode that never asks is said to be one, in the
/// caution colour, and is as open to choosing as the others. `note` is why nothing can be chosen just now.
struct AgentModePanel: View {
    let agent: String
    let agentId: String
    let modes: AgentModes
    let enabled: Bool
    let pending: Bool
    let note: String?
    let onSelect: (String) -> Void

    var body: some View {
        let current = modes.currentMode
        let caution = current?.skipsConfirmation == true
        PocketForm {
            PSection {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        AgentWell(agent: agentId, selected: true, size: 34, working: pending)
                            .accessibilityIdentifier("agent-mode-mark")
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(agent) 的模式").pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted)
                            Text(current?.name ?? "尚未选择模式").pocketText(PType.bodySmall).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    if caution {
                        Text("此模式下 \(agent) 不会请你确认").pocketText(PType.caption).foregroundStyle(PColor.warning)
                            .accessibilityIdentifier("agent-mode-caution")
                    }
                    if let note {
                        Text(note).pocketText(PType.caption).foregroundStyle(PColor.inkMuted).accessibilityIdentifier("agent-mode-note")
                    }
                }.padding(12)
            }
            PSection("模式") {
                VStack(spacing: 0) {
                    ForEach(modes.available) { mode in
                        modeRow(mode, selected: mode.id == modes.current)
                    }
                }
            }
            PSection {
                Text("仅影响当前会话").pocketText(PType.caption).foregroundStyle(PColor.inkMuted).padding(12)
            }
        }.accessibilityIdentifier("agent-mode-panel")
    }

    /// One mode: what its agent calls it and says of it, in the agent's words.
    private func modeRow(_ mode: AgentMode, selected: Bool) -> some View {
        let caution = mode.skipsConfirmation
        let ink: Color = caution && (enabled || selected) ? PColor.warning : enabled || selected ? PColor.ink : PColor.inkMuted
        let mark: Color = caution && (enabled || selected) ? PColor.warning : selected ? PColor.accent : enabled ? PColor.ink : PColor.inkMuted
        let well: Color = !selected ? PColor.sunken : caution ? PColor.warning.opacity(0.16) : PColor.accentSoft
        let fill: Color = !selected ? Color.clear : caution ? PColor.warningSoft : PColor.accentSoft.opacity(0.42)
        return Button { onSelect(mode.id) } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(well).frame(width: 32, height: 32)
                    PocketGlyph(icon: agentModeIcon(mode), size: 17).foregroundStyle(mark)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.name).pocketText(PType.body).foregroundStyle(ink).lineLimit(1)
                    if !mode.description.isEmpty {
                        Text(mode.description).pocketText(PType.caption)
                            .foregroundStyle(caution && (enabled || selected) ? PColor.warning : PColor.inkMuted).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if selected {
                    PocketGlyph(icon: "Check", size: 16).foregroundStyle(caution ? PColor.warning : PColor.accent)
                        .accessibilityLabel("当前模式")
                }
            }.padding(.horizontal, 8).padding(.vertical, 6).frame(minHeight: 56)
                .background(fill, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(PocketRowButtonStyle()).disabled(!enabled || selected)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityValue(selected ? "已选择" : !enabled ? "不可选择" : "可选择")
            .accessibilityIdentifier("agent-mode:" + mode.id)
    }
}

/// The slash commands an agent's conversation takes, as the agent listed them: those whose name begins with what was
/// typed come first, then those whose name holds it, then those only found by what they do, each in the agent's order.
struct AgentCommandSuggestions: View {
    let query: String
    let commands: [AgentCommand]
    let agent: String
    let agentName: String
    let choose: (AgentCommand) -> Void

    private var ranked: [AgentCommand] {
        func rank(_ command: AgentCommand) -> Int? {
            if command.name.lowercased().hasPrefix(query.lowercased()) { return 0 }
            if command.name.lowercased().contains(query.lowercased()) { return 1 }
            if command.description.lowercased().contains(query.lowercased()) { return 2 }
            return nil
        }
        return commands.compactMap { command in rank(command).map { ($0, command) } }
            .sorted { $0.0 < $1.0 }.map(\.1)
    }

    var body: some View {
        let rows = ranked
        if !rows.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if !agentName.isEmpty {
                        HStack(spacing: 4) {
                            AgentMark(agent: agent, size: 13)
                            Text(agentName).pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(1)
                        }.padding(.leading, 4).accessibilityIdentifier("agent-command-agent")
                    }
                    ForEach(rows) { command in
                        Button { choose(command) } label: {
                            HStack(spacing: 6) {
                                Text("/" + command.name).pocketText(PType.labelSmall).lineLimit(1)
                                let detail = [command.description, command.hint ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                                if !detail.isEmpty {
                                    Text(detail).pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(1).frame(maxWidth: 200, alignment: .leading)
                                }
                            }.padding(.horizontal, 12).padding(.vertical, 6).background(PColor.fill, in: Capsule()).frame(minHeight: 48)
                        }.buttonStyle(PocketRowButtonStyle())
                            .accessibilityLabel("/" + command.name + (command.description.isEmpty ? "" : "，" + command.description))
                            .accessibilityIdentifier("agent-command:" + command.name)
                    }
                }.padding(.horizontal, 16)
            }.scrollIndicators(.hidden).accessibilityIdentifier("agent-command-suggestions")
        }
    }
}
