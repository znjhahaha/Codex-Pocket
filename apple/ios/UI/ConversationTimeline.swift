import SwiftUI
import UIKit
import PocketCore

struct ConversationProcessHeader: View {
    let row: ConversationRow
    let expanded: Bool
    let toggle: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 5) {
                    Text("上 \(row.items.count) 条消息").pocketText(PType.bodySmall)
                    PocketGlyph(icon: "ChevronRight", size: 14).rotationEffect(.degrees(expanded ? 90 : 0))
                    Spacer(minLength: 0)
                }.frame(minHeight: 40).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(expanded ? "已展开" : "已折叠")
                .accessibilityIdentifier(row.id)
            if let detail = row.processDetail { Text(detail).pocketText(PType.caption) }
            if !expanded {
                ForEach(row.items.filter { $0.kind == "contextCompaction" }) { item in
                    HStack(spacing: 6) { PocketGlyph(icon: "FoldVertical", size: 16); Text(item.complete ? "上下文已压缩" : "上下文压缩状态未知").pocketText(PType.bodySmall) }
                        .padding(.vertical, 2)
                }
            }
            Rectangle().fill(PColor.line.opacity(0.4)).frame(height: 1)
        }.foregroundStyle(PColor.muted)
    }
}

struct TimelineRow: View {
    @EnvironmentObject private var model: PocketModel
    let item: TimelineItem
    var chat: Chat? = nil
    var editable = true
    var sendAnimations: ConversationMotionAnimations? = nil
    @State private var sharing = false
    private var owner: Chat? { chat ?? model.selected }

    var body: some View {
        Group {
        if editable && model.edit?.item.id == item.id { InlineEditView().padding(.leading, 48) }
        else if item.kind == "userMessage" {
            // What Pocket put ahead of the message for the agent is not the reader's words: it is where the conversation comes from.
            // What a team's lead is told ahead of a message is Pocket's doing all along, and is not announced each time.
            let parsed = PocketContext.split(item.text)
            // Codex's attachment wrapper is model context, not the reader's words: show the request and the files apart.
            let message = UserMessageParsing.parse(parsed?.1 ?? item.text)
            let attachments = userAttachments(item, message.files)
            let request = message.request.trimmingCharacters(in: .whitespacesAndNewlines)
            let implementation = owner?.key == model.selected?.key ? PlanPresentation.implementedProposal(item, model.timeline) : nil
            VStack(alignment: .trailing, spacing: 6) {
                ConversationImages(item: item, chat: owner)
                if !attachments.isEmpty { AttachmentChips(key: item.id, files: attachments, alignEnd: true) }
                if let context = parsed?.0, !context.team { PocketContextCard(context: context) }
                if let implementation {
                    // The message that implemented a proposal is Pocket's prompt: the reader wrote the plan, not this line.
                    ImplementedPlanBubble(plan: implementation)
                } else if !request.isEmpty {
                    userBubble(request)
                }
                HStack(spacing: 2) {
                    if let time = messageTimestamp(item, model.timeline) { ConversationMessageTime(time: time, itemID: item.id) }
                    ConversationCopyAction(text: request.isEmpty ? StashText.displayed(item.text) : request)
                    if editable && model.supports("thread/edit/prepare") {
                        ChatGlyphAction(icon: "Edit", label: "编辑此消息", size: 17, target: 40) { model.run("prepare-edit") { try await model.prepareEdit(item) } }
                            .disabled(model.timeline.activeTurn != nil)
                    }
                }.foregroundStyle(PColor.muted).modifier(ConversationSendTrail())
            }.frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 48)
                .contextMenu {
                    if canFollow { Button { follow() } label: { Label { Text("跟进这件事") } icon: { Image(pocket: "Checklist") } } }
                    Button { sharing = true } label: { Label { Text("分享为图片") } icon: { Image(pocket: "Share") } }
                }
        } else if item.kind == "agentMessage" {
            let cited = AnswerDirectives.parse(item.text).files
            VStack(alignment: .leading, spacing: 0) {
                // What arrives while this reply is on screen is let out evenly, however unevenly it reached the phone.
                StreamedAnswer(text: item.text, streaming: !item.complete,
                               widget: owner.map { model.widgetOwner(thread: $0.key, message: item.id) })
                if !cited.isEmpty { AttachmentChips(key: item.id + "/cited", files: cited, alignEnd: false).padding(.top, 6) }
                ConversationImages(item: item, chat: owner)
                if item.complete && item.raw["phase"].string != "commentary" && item.raw["channel"].string != "commentary" {
                    ConversationCopyAction(text: ConversationPresentation.answer(item.text)).padding(.top, 2).offset(x: -8)
                }
            }
            .contextMenu { Button { sharing = true } label: { Label { Text("分享为图片") } icon: { Image(pocket: "Share") } } }
        } else if item.kind == "plan" {
            let plan = ProposedPlan(turnID: item.turnID, itemID: item.itemID, content: item.text)
            let live = owner?.key == model.selected?.key
            PlanProposalCard(plan: plan, messageKey: item.id, onReopenPlan: live ? reopenPlanFor(plan) : nil,
                             writing: PlanPresentation.isWriting(item, live ? model.timeline : nil, online: model.online))
        } else if item.isViewedGallery {
            ViewedImageRecord(item: item, chat: owner)
        } else if ["error", "turn/error", "thread/error", "turn/failed"].contains(item.kind) {
            HStack(alignment: .top, spacing: 10) {
                PocketGlyph(icon: "ErrorOutline", size: 18)
                Text(item.text.isEmpty ? "没能完成" : item.text).pocketText(PType.bodySmall).textSelection(.enabled)
            }.foregroundStyle(PColor.danger).padding(14)
                .frame(maxWidth: .infinity, alignment: .leading).background(PColor.dangerSoft, in: RoundedRectangle(cornerRadius: 20))
        } else if item.kind == "contextCompaction" {
            HStack(spacing: 6) {
                PocketGlyph(icon: "FoldVertical", size: 16)
                Text(item.complete ? "上下文已整理" : "正在整理上下文").pocketText(PType.bodySmall)
            }.foregroundStyle(PColor.muted).padding(.vertical, 2)
        } else if !item.text.isEmpty || !item.diff.isEmpty || !item.media.isEmpty || item.kind == "mcpToolCall" {
            ConversationToolRow(item: item, chat: owner)
        }
        }
        .pocketSheet(isPresented: $sharing, fraction: 0.94) {
            if let owner { NavigationStack { ShareMessagesView(chat: owner, item: item, items: model.timeline.items) } }
        }
    }
    /// The card offers to bring the dock back when this very proposal is the one the conversation waits on.
    private func reopenPlanFor(_ plan: ProposedPlan) -> (() -> Void)? {
        guard let latest = PlanPresentation.latest(model.timeline), latest.revision == plan.revision, model.planUnavailable(latest) == nil else { return nil }
        return { model.run("plan-reopen") { _ = await model.reopenPlan(plan) } }
    }
    /// Only a message already on the computer, in the conversation in front, can be followed as a task.
    private var canFollow: Bool {
        item.kind == "userMessage" && !item.turnID.isEmpty && !item.raw["_pocketOptimistic"].bool &&
            owner?.key == model.selected?.key && !item.id.isEmpty
    }
    private func follow() {
        guard let chat = owner, chat.key == model.selected?.key else { return }
        let timeline = model.timeline
        model.run("follow") { try await model.followMessage(item, chat: chat, timeline: timeline) }
        model.taskCenterOpen = true
    }
    /// One list for everything the user attached: parsed "Files mentioned" entries plus desktop-only `localImage`
    /// parts. The two sources spell the same path differently, so match by file name.
    private func userAttachments(_ item: TimelineItem, _ files: [MentionedFile]) -> [MentionedFile] {
        if !item.media.isEmpty { return files.filter { !$0.image && !looksLikeImage($0) } }
        let locals = item.raw["content"].array.filter { $0["type"].string == "localImage" }.map { $0["path"].string }.filter { !$0.isEmpty }
        var seen = Set(files.map { ($0.name.isEmpty ? attachmentBaseName($0.path) : $0.name).lowercased() })
        var extra: [MentionedFile] = []
        for path in locals {
            let name = attachmentBaseName(path)
            if seen.insert(name.lowercased()).inserted { extra.append(MentionedFile(name: name, path: path, image: true)) }
        }
        return files + extra
    }
    @ViewBuilder private func userBubble(_ text: String) -> some View {
        let bubble = ReferenceMessage(text: StashText.displayed(text)).padding(.horizontal, 16).padding(.vertical, 11)
            .background(PColor.fillStrong, in: RoundedRectangle(cornerRadius: 22))
            .fixedSize(horizontal: false, vertical: true)
        if let sendAnimations {
            bubble.modifier(ConversationSendLanding(animations: sendAnimations)).frame(maxWidth: 560, alignment: .trailing)
        } else { bubble.frame(maxWidth: 560, alignment: .trailing) }
    }
}

struct ConversationActivityGroup: View {
    let items: [TimelineItem]
    let chat: Chat?
    @State private var expanded: Bool? = nil
    private var motion = PocketMotionPolicy()
    private var folded: Bool { items.allSatisfy(\.complete) }
    private var showing: Bool { expanded ?? !folded }
    init(items: [TimelineItem], chat: Chat?) { self.items = items; self.chat = chat }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if folded {
                Button { withAnimation(motion.animation(PocketMotion.unfold)) { expanded = !showing } } label: {
                    HStack(spacing: 6) {
                        if let first = items.first { PocketGlyph(icon: ConversationPresentation.icon(first), size: 16) }
                        Text(ConversationPresentation.title(items)).font(.custom(PocketFontFace.regular.rawValue, size: 14, relativeTo: .body)).lineLimit(1)
                        PocketGlyph(icon: "ChevronRight", size: 14).rotationEffect(.degrees(showing ? 90 : 0))
                        Spacer(minLength: 0)
                    }.foregroundStyle(PColor.muted).padding(.horizontal, 4).padding(.vertical, 3).frame(minHeight: 32)
                }.buttonStyle(.plain).accessibilityValue(showing ? "已展开" : "已折叠")
                    .accessibilityIdentifier("activity-group-toggle:" + (items.first?.id ?? ""))
            }
            if showing {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(items) { item in ConversationToolRow(item: item, chat: chat).id(item.id) }
                    }.padding(.leading, folded ? 4 : 0)
                }.defaultScrollAnchor(.top).frame(maxHeight: 360)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }.accessibilityIdentifier("activity-group")
    }
}

struct ConversationToolRow: View {
    let item: TimelineItem
    let chat: Chat?
    @State private var expanded = false
    private var motion = PocketMotionPolicy()
    init(item: TimelineItem, chat: Chat?) { self.item = item; self.chat = chat }
    /// Up Next's own status text is a sentence the reader wrote, shown whole rather than cut to one line.
    private var verbatim: Bool { CodexAppActivity.label(item)?.verbatim == true }
    private var failed: Bool {
        item.raw["status"].string == "failed" || item.raw["result"]["isError"].bool ||
        (item.kind == "commandExecution" && !item.raw["exitCode"].isNull && item.raw["exitCode"].int != 0)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(motion.animation(PocketMotion.unfold)) { expanded.toggle() } } label: {
                HStack(alignment: verbatim ? .top : .center, spacing: 6) {
                    PocketGlyph(icon: ConversationPresentation.icon(item), size: 16, working: !item.complete)
                    Text((failed ? "没成功 · " : "") + ConversationPresentation.title(item))
                        .font(.custom(PocketFontFace.regular.rawValue, size: 14, relativeTo: .body))
                        .lineLimit(verbatim ? 4 : 1).multilineTextAlignment(.leading)
                    PocketGlyph(icon: "ChevronRight", size: 14).rotationEffect(.degrees(expanded ? 90 : 0))
                    Spacer(minLength: 0)
                }.foregroundStyle(expanded ? PColor.ink : PColor.muted)
                    .padding(.horizontal, 4).padding(.vertical, 3).frame(minHeight: 32).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(expanded ? "已展开" : "已折叠")
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    if !item.diff.isEmpty { CodeBlock(text: item.diff, language: "diff") }
                    else if !item.text.isEmpty {
                        if item.kind == "commandExecution" { CodeBlock(text: item.text, language: "shell") }
                        else { CodeCommentPlainText(text: item.text) { MarkdownView(text: $0) } }
                    }
                    if let error = item.raw["error"]["message"].optionalString, !item.text.contains(error) { Text(error).pocketText(PType.bodySmall).foregroundStyle(PColor.muted) }
                    ConversationImages(item: item, chat: chat)
                }.padding(.leading, 26).padding(.top, 8).padding(.bottom, 6)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

struct ConversationCopyAction: View {
    let text: String
    @State private var copied = false
    private var motion = PocketMotionPolicy()
    init(text: String) { self.text = text }
    var body: some View {
        Button {
            UIPasteboard.general.string = text
            withAnimation(motion.animation(PocketMotion.state)) { copied = true }
        } label: {
            PocketToggleGlyph(name: "CopyCheck", progress: copied ? 1 : 0, size: 17)
                .foregroundStyle(PColor.muted).frame(width: 40, height: 40)
        }.buttonStyle(PocketRowButtonStyle()).accessibilityLabel("复制")
            .task(id: copied) {
                guard copied else { return }
                do { try await Task.sleep(for: .milliseconds(1400)); withAnimation(motion.animation(PocketMotion.state)) { copied = false } } catch { }
            }
            .onChange(of: text) { _, _ in copied = false }
    }
}

struct ConversationLoadingPicture: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(0..<2, id: \.self) { round in
                SkeletonFraction(fraction: round == 0 ? 0.46 : 0.62, height: 38, trailing: true)
                    .padding(.top, round == 0 ? 0 : 10)
                ForEach(round == 0 ? [0.92, 0.84, 0.58] : [0.88, 0.7], id: \.self) { fraction in
                    SkeletonFraction(fraction: fraction, height: 12)
                }
                SkeletonFraction(fraction: 0.34, height: 10)
            }
        }.padding(.vertical, 16).accessibilityLabel("正在读取对话")
    }
}

private struct SkeletonFraction: View {
    let fraction: CGFloat
    let height: CGFloat
    var trailing = false
    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(PColor.fillStrong).frame(width: geometry.size.width * fraction, height: height)
                .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
        }.frame(height: height)
    }
}

/// When the reader's message was sent: its own native time, or the turn's start for the message that began the turn.
private struct ConversationMessageTime: View {
    let time: MessageTimestamp
    let itemID: String
    private static let clock: DateFormatter = {
        let formatter = DateFormatter(); formatter.dateStyle = .none; formatter.timeStyle = .short; return formatter
    }()
    private static let day: DateFormatter = {
        let formatter = DateFormatter(); formatter.dateStyle = .medium; formatter.timeStyle = .none; return formatter
    }()
    var body: some View {
        let date = Date(timeIntervalSince1970: Double(time.epochMillis) / 1000)
        Text(Self.clock.string(from: date))
            .pocketText(PType.caption).foregroundStyle(PColor.inkMuted)
            .padding(.trailing, 4)
            .accessibilityLabel((time.fromTurnStart ? "回合开始时间：" : "发送时间：") + Self.day.string(from: date) + " " + Self.clock.string(from: date))
            .accessibilityIdentifier("message-time:" + itemID)
    }
}
