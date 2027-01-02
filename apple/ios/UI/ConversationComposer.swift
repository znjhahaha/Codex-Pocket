import SwiftUI
import UIKit
import PocketCore

/// Three permanent slots, as in Composer.kt. Compact history never replaces
/// the native editor, so its caret, marked text and reference edit fence survive.
struct ConversationComposer: View {
    @EnvironmentObject private var model: PocketModel
    let readingHistory: Bool
    let transcriptScrolling: Bool
    let interactionOpen: Bool
    var scrollEvidence = ""
    var permissionsOpen = false
    let onModels: () -> Void
    let onAttach: () -> Void
    let onNotes: () -> Void
    let onReferences: () -> Void
    let onPermissions: () -> Void
    var onWillSend: () -> Void = {}
    var onTextFrame: ((CGRect) -> Void)? = nil
    @State private var focus = ConversationComposerFocus()
    @State private var adding = false
    @State private var sent = 0
    private var motion = PocketMotionPolicy()
    init(readingHistory: Bool, transcriptScrolling: Bool = false, interactionOpen: Bool = false, scrollEvidence: String = "",
         permissionsOpen: Bool = false,
         onModels: @escaping () -> Void, onAttach: @escaping () -> Void,
         onNotes: @escaping () -> Void, onReferences: @escaping () -> Void, onPermissions: @escaping () -> Void,
         onWillSend: @escaping () -> Void = {}, onTextFrame: ((CGRect) -> Void)? = nil) {
        self.readingHistory = readingHistory; self.onModels = onModels; self.onAttach = onAttach
        self.transcriptScrolling = transcriptScrolling; self.interactionOpen = interactionOpen
        self.scrollEvidence = scrollEvidence; self.permissionsOpen = permissionsOpen
        self.onNotes = onNotes; self.onReferences = onReferences; self.onPermissions = onPermissions
        self.onWillSend = onWillSend; self.onTextFrame = onTextFrame
    }

    private var interactionMenuOpen: Bool { adding || interactionOpen }
    private var compact: Bool { focus.compact(readingHistory: readingHistory, menuOpen: interactionMenuOpen) }
    private var accessibilityState: String {
        let layout = compact ? "紧凑" : "多行"
        #if DEBUG
        if model.testFixture {
            return "\(layout) | \(focus.diagnosticDescription) reading=\(readingHistory) scrolling=\(transcriptScrolling) menu=\(interactionMenuOpen) | \(scrollEvidence)"
        }
        #endif
        return layout
    }
    private var running: Bool { model.timeline.activeTurn != nil }
    /// Another agent's mode, standing where Codex's permissions do; nil for Codex's conversations and where none is known.
    private var agentMode: ComposerAgentMode? { composerAgentMode(model) }
    /// What of the composer this conversation is offered: Codex's has all of it; another agent's only what its runtime answers.
    private var permissionsOffered: Bool { model.offers("thread/permissions/read") }
    private var steerOffered: Bool { model.offers("turn/steer") }
    private var queueOffered: Bool { model.offers("thread/queue/add") }
    private var referencesOffered: Bool { model.offers("references/list") }
    /// The hint of the field: Codex's, or the agent that answers this conversation; with a team in it, how a member is
    /// reached, and who hears the rest.
    private var hint: String {
        let lead = model.agentMark(model.selected) ?? "Codex"
        if model.teamFor() != nil { return "用 @ 叫成员，或直接说给 \(lead)…" }
        return model.agentMark(model.selected).map { "给 \($0) 发消息…" } ?? "给 Codex 发消息"
    }
    /// What another agent's conversation takes after a slash, as its agent listed it.
    private var agentCommands: [AgentCommand] { model.agentCommandsFor() }
    /// The slash command the draft is asking for: the whole draft is one token that begins with a slash, as an agent
    /// names its commands (some carry a colon or a dot). Nothing follows it yet, so nothing but the name is replaced.
    private var slashQuery: String? {
        let text = model.draft
        guard text.hasPrefix("/"), !text.contains(where: { $0.isWhitespace }) else { return nil }
        let query = String(text.dropFirst())
        guard !query.contains("@"), !query.contains("$"),
              query.allSatisfy({ $0.isLetter || $0.isNumber || "-_:.".contains($0) }) else { return nil }
        return query
    }
    /// The followed task this conversation's next message continues, chosen in the task center.
    private var linked: Follow? { model.taskNext.flatMap { $0.thread == model.selected?.key ? $0 : nil } }
    private var sendable: Bool { model.canSend && (!model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.attachmentInputs.isEmpty) && !model.busy.contains("send") }

    var body: some View {
        ComposerWidthLayout(compact: compact) {
            VStack(spacing: 0) {
                if let task = linked {
                    HStack(spacing: 8) {
                        PocketGlyph(icon: "Checklist", size: 15).foregroundStyle(PColor.accent)
                        Text(task.title).pocketText(PType.caption).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Button("取消关联") { model.taskNext = nil }.font(PFont.labelSmall).foregroundStyle(PColor.muted)
                            .buttonStyle(.plain).frame(minHeight: 40)
                    }.padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 4)
                        .background(PColor.sunken, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .padding(.bottom, 6).accessibilityIdentifier("composer-task")
                }
                if !compact && model.draft.hasSuffix("#") {
                    NoteSuggestions { note in model.updateDraft(String(model.draft.dropLast()) + note.marker) }.padding(.bottom, 6)
                }
                if !compact, let query = slashQuery, !agentCommands.isEmpty {
                    AgentCommandSuggestions(query: query, commands: agentCommands, agent: model.selected?.agent ?? CodingAgents.codex,
                                            agentName: model.agentMark(model.selected) ?? "") { command in
                        model.updateDraft("/" + command.name + " ")
                    }.padding(.bottom, 6)
                }
                if !compact { modelChip.frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 4).padding(.bottom, 6) }
                ComposerSlotsLayout(compact: compact) {
                    addButton
                    editor
                    actions
                }.pocketGlass(in: RoundedRectangle(cornerRadius: 28), dense: true)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("composer-surface")
                    .accessibilityValue(accessibilityState)
                // Under another agent's composer the line is said only where there is something to be warned of.
                if !compact {
                    let footnote = agentMode != nil ? agentMode?.warning : (permissionsOffered ? "权限由电脑上的 Codex 管理" : nil)
                    if let footnote {
                        let caution = agentMode?.warning != nil
                        HStack(spacing: 5) {
                            PocketGlyph(icon: caution ? "ErrorOutline" : "Lock", size: 12)
                            Text(footnote).pocketText(PType.caption)
                        }.foregroundStyle(caution ? PColor.warning : PColor.muted).padding(.top, 8)
                            .accessibilityIdentifier("composer-footnote")
                    }
                }
            }
        }.padding(.horizontal, 16).padding(.vertical, 8)
            .animation(motion.animation(PocketMotion.entrance), value: compact)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in focus.keyboardVisible = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in focus.keyboardVisible = false }
            .onChange(of: focus) { _, _ in reconcileFocus() }
            .onChange(of: readingHistory) { _, _ in reconcileFocus() }
            .onChange(of: transcriptScrolling) { _, _ in reconcileFocus() }
            .onChange(of: interactionMenuOpen) { _, _ in reconcileFocus() }
    }
    private func reconcileFocus() {
        var next = focus
        next.reconcile(readingHistory: readingHistory, transcriptScrolling: transcriptScrolling, menuOpen: interactionMenuOpen)
        if next != focus { focus = next }
    }
    private var modelChip: some View {
        Button(action: onModels) {
            HStack(spacing: 5) {
                PocketGlyph(icon: "Sparkle", size: 13).foregroundStyle(PColor.muted)
                Text(model.models.first(where: { $0.id == model.settings.model })?.name ?? model.settings.model ?? "模型")
                    .font(PFont.label).lineLimit(1)
                if let effort = model.settings.effort, !effort.isEmpty { Text(effort).font(PFont.label).foregroundStyle(PColor.muted).lineLimit(1) }
                PocketGlyph(icon: "KeyboardArrowDown", size: 14).foregroundStyle(PColor.muted)
            }.padding(.leading, 13).padding(.trailing, 10).frame(height: 34)
                .background(PColor.fillStrong, in: Capsule()).frame(minHeight: 40)
        }.buttonStyle(PocketRowButtonStyle()).frame(maxWidth: 240, alignment: .trailing)
            .accessibilityLabel("模型与思考").accessibilityIdentifier("composer-model")
    }
    private var addButton: some View {
        var entries = [
            PocketMenuAction("附加图片或文本", icon: "Image", perform: onAttach),
            PocketMenuAction("引用灵感", icon: "Lightbulb", perform: onNotes)
        ]
        if referencesOffered { entries.append(PocketMenuAction("引用文件、技能或插件", icon: "AlternateEmail", perform: onReferences)) }
        if model.supports("turn/start") { entries.append(PocketMenuAction("交互式回答", icon: "Sparkle") { model.adoptWidgetHint() }) }
        entries.append(PocketMenuAction("模型与思考", icon: "Tune", perform: onModels))
        return PocketAnchoredMenu(title: "添加与设置", identifier: "composer-add", actions: entries, onPresented: { presented in
            withAnimation(motion.animation(PocketMotion.state)) { adding = presented }
        }) {
            PocketToggleGlyph(name: "PlusClose", progress: adding ? 1 : 0, size: 24).frame(width: 48, height: 48)
                .overlay(alignment: .topTrailing) {
                    if !model.attachmentDraft.items.isEmpty {
                        Text("\(model.attachmentDraft.items.count)").font(PFont.caption).padding(.horizontal, 4).background(PColor.fillStrongest, in: Capsule())
                    }
                }
        }.buttonStyle(PocketRowButtonStyle()).accessibilityLabel("添加与设置")
    }
    private var editor: some View {
        ZStack(alignment: .leading) {
            VStack(spacing: 0) {
                if !compact && !model.attachmentDraft.items.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(model.attachmentDraft.items) { attachment in
                                Button { model.removeAttachment(attachment.id) } label: {
                                    HStack(spacing: 5) {
                                        PocketGlyph(icon: "Description", size: 16)
                                        Text(attachment.name).font(PFont.caption).lineLimit(1)
                                        PocketGlyph(icon: "Close", size: 12)
                                    }.padding(.horizontal, 10).padding(.vertical, 8).background(PColor.fill, in: Capsule())
                                }.buttonStyle(PocketRowButtonStyle()).accessibilityLabel("移除附件：" + attachment.name)
                            }
                        }
                    }.padding(.horizontal, 18).padding(.top, 6)
                }
                ReferenceEditor(text: Binding(get: { model.draft }, set: model.updateDraft), placeholder: hint,
                                minHeight: 48, references: model.draftReferences,
                                onReferenceEdit: { [selection = model.selection] text, edit in
                                    guard model.selection == selection else { return }
                                    model.updateReferenceText(text, edit: edit)
                                }, maxHeight: 168, contentInsets: UIEdgeInsets(top: 5, left: 0, bottom: 5, right: 0),
                                onFocusChange: { focus.didFocus($0) }, focusRequest: focus.focusRequest, editable: !compact, onTextFrame: onTextFrame,
                                exposedToAccessibility: !compact, accessibilityID: "conversation-composer", resignFocusRequest: focus.resignRequest)
                    .id(model.selection).padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 2)
            }.opacity(compact ? 0 : 1).allowsHitTesting(!compact).accessibilityHidden(compact)
            if compact {
                Button { focus.restore() } label: {
                    Text(model.draft.isEmpty ? hint : model.draft.replacingOccurrences(of: "\n", with: " "))
                        .pocketText(PType.body).foregroundStyle(model.draft.isEmpty ? PColor.muted : PColor.ink)
                        .lineLimit(1).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal, 2)
                }.buttonStyle(.plain).accessibilityIdentifier("composer-history-preview")
            }
        }
    }
    private var actions: some View {
        HStack(spacing: 2) {
            if !compact {
                // The room left of the actions is the mode's: it gives way, with an ellipsis, to what a running turn adds.
                if let mode = agentMode {
                    AgentModePill(mode: mode, open: permissionsOpen, action: onPermissions)
                    Spacer(minLength: 0)
                } else if permissionsOffered {
                    ChatGlyphAction(icon: "ShieldCheck", label: "会话权限", action: onPermissions)
                    Spacer(minLength: 0)
                } else {
                    Spacer(minLength: 0)
                }
                if running && (steerOffered || queueOffered) {
                    if steerOffered {
                        Button { model.taskNext = nil; model.run("send") { try await model.send(steer: true) } } label: {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 5) { PocketGlyph(icon: "SubdirectoryArrowRight", size: 16); Text("引导").font(PFont.label) }.padding(.horizontal, 12)
                                PocketGlyph(icon: "SubdirectoryArrowRight", size: 16).padding(.horizontal, 9)
                            }.frame(height: 34).background(PColor.fillStrong.opacity(0.75), in: Capsule()).frame(minHeight: 44)
                        }.buttonStyle(PocketRowButtonStyle()).disabled(!sendable || !model.supports("turn/steer")).accessibilityLabel("立即引导这一轮")
                    }
                    if queueOffered { stop }
                }
            }
            // Where nothing can be queued behind a running turn, the one thing to do with it is to stop it.
            if running && (compact || !queueOffered) { stop.frame(width: 48, height: 48) }
            else {
                Button {
                    sent += 1
                    if !running { onWillSend() }
                    model.run("send") { try await model.sendTask() }
                } label: {
                    Group {
                        if running { PocketGlyph(icon: "PlaylistAdd", size: 21, trigger: sent) }
                        else { PocketToggleGlyph(name: "SendStop", progress: 0, size: 21) }
                    }.foregroundStyle(sendable ? PColor.onSolid : PColor.muted)
                        .frame(width: 42, height: 42).background(sendable ? PColor.solid : PColor.fillStrong, in: Circle())
                        .frame(width: 48, height: 48)
                }.buttonStyle(PocketRowButtonStyle()).disabled(!sendable)
                    .accessibilityIdentifier("composer-send").accessibilityLabel(running ? "加入队列" : "发送")
            }
        }.frame(minHeight: compact ? 48 : 56).foregroundStyle(PColor.ink)
    }
    private var stop: some View {
        Button { model.run("stop") { try await model.stopTurn() } } label: {
            PocketToggleGlyph(name: "SendStop", progress: 1, size: 26.4)
                .foregroundStyle(PColor.surface).frame(width: 34, height: 34).background(PColor.ink, in: Circle()).frame(width: 44, height: 44)
        }.buttonStyle(PocketRowButtonStyle()).disabled(!model.online || model.busy.contains("stop")).accessibilityLabel("停止")
    }
}

/// A plain action inside a Pocket surface, with the Android 48-point target.
struct ChatGlyphAction: View {
    let icon: String
    let label: String
    var size: CGFloat = 24
    var target: CGFloat = 48
    let action: () -> Void
    @State private var taps = 0
    var body: some View {
        Button { taps += 1; action() } label: {
            PocketGlyph(icon: icon, size: size, trigger: taps).frame(width: target, height: target)
        }.buttonStyle(PocketRowButtonStyle()).accessibilityLabel(label)
    }
}

private struct ComposerWidthLayout: Layout {
    let compact: Bool
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let available = proposal.width ?? 360
        let width = compact ? min(available * 0.84, 480) : min(available, 720)
        return CGSize(width: available, height: subviews[0].sizeThatFits(.init(width: width, height: nil)).height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = compact ? min(bounds.width * 0.84, 480) : min(bounds.width, 720)
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top, proposal: .init(width: width, height: bounds.height))
    }
}

private struct ComposerSlotsLayout: Layout {
    let compact: Bool
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        let input = subviews[1].sizeThatFits(.init(width: compact ? max(0, width - 108) : width, height: compact ? 44 : nil))
        return CGSize(width: width, height: compact ? 56 : min(176, input.height) + 56)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let inputHeight = compact ? CGFloat(44) : bounds.height - 56
        subviews[0].place(at: CGPoint(x: bounds.minX + 6, y: compact ? bounds.minY + 4 : bounds.maxY - 52), proposal: .init(width: 48, height: 48))
        subviews[1].place(at: CGPoint(x: bounds.minX + (compact ? 54 : 0), y: bounds.minY + (compact ? 6 : 0)),
                          proposal: .init(width: compact ? max(0, bounds.width - 108) : bounds.width, height: inputHeight))
        subviews[2].place(at: CGPoint(x: compact ? bounds.maxX - 54 : bounds.minX + 54, y: compact ? bounds.minY + 4 : bounds.maxY - 56),
                          proposal: .init(width: compact ? 48 : max(0, bounds.width - 60), height: compact ? 48 : 56))
    }
}
