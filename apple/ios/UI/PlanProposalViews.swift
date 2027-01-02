import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PocketCore

/// A plan a conversation proposed: the card in the transcript reads it, copies it, saves it as Markdown and opens it
/// whole; the confirmation dock under the transcript offers to implement it, answer it with changes, or skip it.
struct PlanProposalCard: View {
    @EnvironmentObject private var model: PocketModel
    let plan: ProposedPlan
    let messageKey: String
    var onReopenPlan: (() -> Void)? = nil
    var writing = false
    @State private var readerOpen = false
    @State private var copied = false
    @State private var exporting = false
    @State private var document: PlanMarkdownDocument?
    private var motion = PocketMotionPolicy()

    init(plan: ProposedPlan, messageKey: String, onReopenPlan: (() -> Void)? = nil, writing: Bool = false) {
        self.plan = plan; self.messageKey = messageKey; self.onReopenPlan = onReopenPlan; self.writing = writing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                PocketGlyph(icon: "Lightbulb", size: 19).foregroundStyle(PColor.ink)
                Text(writing ? "编写计划" : "计划").pocketText(PType.titleSmall)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 8)
                    .accessibilityIdentifier("plan-title")
                planGlyphButton("ArrowDownToLine", label: "保存计划 Markdown", disabled: exporting) { save() }
                planGlyphButton(copied ? "Check" : "ContentCopy", label: "复制完整计划") { copy() }
                planGlyphButton("OpenInFull", label: "展开完整计划") { readerOpen = true }
            }.padding(.leading, 16).padding(.trailing, 4)
            Button { readerOpen = true } label: {
                PlanPreview(text: plan.content, maxHeight: 240).padding(.horizontal, 16).padding(.bottom, 16)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("阅读完整计划")
                .accessibilityIdentifier("plan-preview")
            if let onReopenPlan {
                Button(action: onReopenPlan) {
                    HStack(spacing: 6) {
                        Text("实施此计划？").pocketText(PType.label)
                        Spacer(minLength: 0)
                        PocketGlyph(icon: "ArrowForward", size: 18)
                    }.padding(.horizontal, 16).frame(minHeight: 48).contentShape(Rectangle())
                }.buttonStyle(PocketRowButtonStyle()).accessibilityIdentifier("plan-reopen")
            }
        }
        .pocketPanel()
        .accessibilityIdentifier("proposed-plan")
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .milliseconds(1500)); withAnimation(motion.animation(PocketMotion.state)) { copied = false } } catch { }
        }
        .fullScreenCover(isPresented: $readerOpen) { PlanReader(plan: plan, writing: writing) }
        .fileExporter(isPresented: $exporting, document: document, contentType: PlanMarkdownDocument.contentType, defaultFilename: plan.markdownFilename) { result in
            if case .failure = result { model.error = "保存失败，请重试" }
        }
    }
    private func copy() {
        UIPasteboard.general.string = CodeComments.copy(plan.content)
        withAnimation(motion.animation(PocketMotion.state)) { copied = true }
    }
    private func save() {
        document = PlanMarkdownDocument(text: plan.markdownText); exporting = true
    }
}

/// The preview is cut at a height; when the plan runs past it a fade says the rest is behind the reader.
private struct PlanPreview: View {
    let text: String
    let maxHeight: CGFloat
    @State private var contentHeight: CGFloat = 0
    private var overflowing: Bool { contentHeight > maxHeight + 1 }
    init(text: String, maxHeight: CGFloat) { self.text = text; self.maxHeight = maxHeight }
    var body: some View {
        MarkdownView(text: text)
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { geometry in
                Color.clear.preference(key: PlanPreviewHeightKey.self, value: geometry.size.height)
            })
            .frame(maxHeight: maxHeight, alignment: .top)
            .clipped()
            .overlay(alignment: .bottom) {
                if overflowing {
                    LinearGradient(colors: [PColor.surface.opacity(0), PColor.surface], startPoint: .top, endPoint: .bottom)
                        .frame(height: 40).allowsHitTesting(false)
                }
            }
            .onPreferenceChange(PlanPreviewHeightKey.self) { contentHeight = $0 }
    }
}

private struct PlanPreviewHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The whole plan, read on its own screen: copy, save as Markdown, close. Reading never submits anything.
struct PlanReader: View {
    @EnvironmentObject private var model: PocketModel
    let plan: ProposedPlan
    let writing: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var exporting = false
    @State private var document: PlanMarkdownDocument?
    private var motion = PocketMotionPolicy()
    init(plan: ProposedPlan, writing: Bool) { self.plan = plan; self.writing = writing }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                PocketGlyph(icon: "Lightbulb", size: 19).foregroundStyle(PColor.ink)
                Text(writing ? "编写计划" : "计划").pocketText(PType.title).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 8)
                planGlyphButton("ArrowDownToLine", label: "保存计划 Markdown", disabled: exporting) { save() }
                planGlyphButton(copied ? "Check" : "ContentCopy", label: "复制完整计划") { copy() }
                planGlyphButton("Close", label: "关闭计划阅读") { dismiss() }
            }.padding(.leading, 12).padding(.trailing, 4)
            ScrollView {
                MarkdownView(text: plan.content).padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }.accessibilityIdentifier("plan-reader-scroll")
        }
        .background(PColor.bg.ignoresSafeArea())
        .accessibilityIdentifier("plan-reader")
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .milliseconds(1500)); withAnimation(motion.animation(PocketMotion.state)) { copied = false } } catch { }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: PlanMarkdownDocument.contentType, defaultFilename: plan.markdownFilename) { result in
            if case .failure = result { model.error = "保存失败，请重试" }
        }
    }
    private func copy() {
        UIPasteboard.general.string = CodeComments.copy(plan.content)
        withAnimation(motion.animation(PocketMotion.state)) { copied = true }
    }
    private func save() {
        document = PlanMarkdownDocument(text: plan.markdownText); exporting = true
    }
}

/// The words of a message that implemented a proposal: the prompt is Pocket's, the plan is what the reader wrote down.
struct ImplementedPlanBubble: View {
    let plan: ProposedPlan
    @State private var showing = false
    private var motion = PocketMotionPolicy()
    init(plan: ProposedPlan) { self.plan = plan }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(motion.animation(PocketMotion.unfold)) { showing.toggle() } } label: {
                HStack(spacing: 6) {
                    Text("是，实施此计划").pocketText(PType.body)
                    PocketGlyph(icon: "ChevronRight", size: 14).rotationEffect(.degrees(showing ? 90 : 0))
                }.frame(minHeight: 32).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(showing ? "已展开" : "已折叠")
            if showing {
                MarkdownView(text: plan.content).padding(.top, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }.padding(.horizontal, 16).padding(.vertical, 11)
            .background(PColor.fillStrong, in: RoundedRectangle(cornerRadius: 22))
            .frame(maxWidth: 560, alignment: .trailing)
    }
}

/// The dock that stands where the composer does while a proposal waits: implement it, answer it with changes, or skip.
struct PlanConfirmationView: View {
    @EnvironmentObject private var model: PocketModel
    let plan: ProposedPlan
    @State private var feedbackText = ""
    @FocusState private var feedbackFocused: Bool
    private var feedback: PlanFeedbackDraft? { model.planFeedbackFor(plan) }
    private var editing: Bool { feedback != nil }
    private var reason: String? { model.planUnavailable(plan) }
    private var submitting: Bool { reason == "正在提交" }
    private var feedbackReady: Bool { reason == nil && !feedbackText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    init(plan: ProposedPlan) { self.plan = plan }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Text(editing ? "修改计划" : "实施此计划？").pocketText(PType.titleSmall)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 2)
                if editing {
                    planGlyphButton("ArrowBack", label: "返回方案确认", disabled: submitting) {
                        model.run("plan-feedback") { await model.cancelPlanFeedback(plan) }
                    }
                }
                planGlyphButton("Close", label: "关闭计划确认", disabled: submitting) {
                    model.run("plan-dismiss") { await model.dismissPlan(plan) }
                }
            }
            if editing {
                TextField("补充你希望修改的内容", text: $feedbackText, axis: .vertical)
                    .lineLimit(2...5).pocketTextField(focus: $feedbackFocused).disabled(reason != nil)
                    .padding(.trailing, 8).padding(.top, 4)
                    .accessibilityIdentifier("plan-feedback-input")
                    .onChange(of: feedbackText) { _, text in
                        Task { await model.editPlanFeedback(plan, text: text) }
                    }
                HStack(spacing: 0) {
                    Text("Plan").pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted).frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        model.run("plan-feedback") { await model.cancelPlanFeedback(plan) }
                    } label: {
                        Text("取消").pocketText(PType.label).foregroundStyle(PColor.inkMuted).padding(.horizontal, 12).frame(minHeight: 48).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(submitting).accessibilityIdentifier("plan-feedback-cancel")
                    Button {
                        model.run("plan-send") { try await model.submitPlanFeedback(plan) }
                    } label: {
                        HStack(spacing: 8) { Text("提交修改").pocketText(PType.label); PocketGlyph(icon: "ArrowUpward", size: 18) }
                            .padding(.horizontal, 8).frame(minHeight: 48).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!feedbackReady).accessibilityIdentifier("plan-feedback-submit")
                }.padding(.trailing, 12)
            } else {
                Button {
                    model.run("plan-send") { try await model.implementPlan(plan) }
                } label: {
                    HStack(spacing: 10) {
                        PocketGlyph(icon: "CheckCircle", size: 19).foregroundStyle(PColor.inkMuted)
                        Text("是，实施此计划").pocketText(PType.body).frame(maxWidth: .infinity, alignment: .leading)
                        PocketGlyph(icon: "ArrowForward", size: 20)
                    }.padding(.leading, 2).padding(.trailing, 12).frame(minHeight: 52).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(reason != nil).accessibilityIdentifier("plan-implement")
                HStack(spacing: 0) {
                    Button {
                        model.run("plan-feedback") { _ = await model.beginPlanFeedback(plan) }
                    } label: {
                        HStack(spacing: 8) {
                            PocketGlyph(icon: "Edit", size: 17).foregroundStyle(PColor.inkMuted)
                            Text("提出修改…").pocketText(PType.body).foregroundStyle(PColor.inkMuted)
                            Spacer(minLength: 0)
                        }.frame(minHeight: 48).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(reason != nil).accessibilityIdentifier("plan-modify")
                    Button {
                        model.run("plan-dismiss") { await model.dismissPlan(plan) }
                    } label: {
                        Text("跳过").pocketText(PType.label).foregroundStyle(PColor.inkMuted).padding(.horizontal, 14).frame(minHeight: 48).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(submitting).accessibilityIdentifier("plan-skip")
                }
            }
            if let reason {
                Text(reason).pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(2)
                    .padding(.trailing, 10).padding(.bottom, 6)
            }
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.top, 4).padding(.bottom, 8)
        .background(PColor.surface, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(PColor.line.opacity(0.65), lineWidth: 1))
        .padding(.horizontal, 16).padding(.vertical, 6).frame(maxWidth: 720)
        .accessibilityIdentifier("plan-confirmation")
        .onChange(of: editing, initial: true) { _, active in
            if active {
                feedbackText = feedback?.text ?? ""
                feedbackFocused = true
            }
        }
        .onChange(of: plan.revision) { _, _ in feedbackText = feedback?.text ?? "" }
    }
}

/// A 48-point glyph action shared by the plan card, the reader and the confirmation dock.
struct PlanGlyphButton: View {
    let icon: String
    let label: String
    var disabled = false
    let action: () -> Void
    @State private var taps = 0
    private var motion = PocketMotionPolicy()
    init(icon: String, label: String, disabled: Bool = false, action: @escaping () -> Void) {
        self.icon = icon; self.label = label; self.disabled = disabled; self.action = action
    }
    var body: some View {
        Button { taps += 1; action() } label: {
            PocketGlyph(icon: icon, size: 19, trigger: taps).foregroundStyle(PColor.inkMuted)
                .frame(width: 48, height: 48).contentShape(Rectangle())
        }.buttonStyle(PocketRowButtonStyle()).disabled(disabled)
            .opacity(disabled ? 0.5 : 1).accessibilityLabel(label)
    }
}

private func planGlyphButton(_ icon: String, label: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
    PlanGlyphButton(icon: icon, label: label, disabled: disabled, action: action)
}

/// The plan as a Markdown file the reader saves where they like.
struct PlanMarkdownDocument: FileDocument {
    static let contentType: UTType = UTType(filenameExtension: "md") ?? .plainText
    static let readableContentTypes: [UTType] = [contentType]
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
