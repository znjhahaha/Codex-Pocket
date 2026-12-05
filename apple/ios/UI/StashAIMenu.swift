import SwiftUI
import UIKit
import PocketCore

struct StashAIMenuButton: View {
    @ObservedObject var ai: StashAIController
    let model: PocketModel
    let note: Int
    let written: Bool
    let selected: Bool
    let run: (StashAIAction) -> Void
    let undo: () -> Void
    @State private var taps = 0
    var body: some View {
        PocketGlyph(icon: "AutoAwesome", trigger: taps)
            .foregroundStyle(ai.pending(note).isEmpty ? PColor.ink : PColor.accent)
            .frame(width: 48, height: 48).accessibilityHidden(true)
            .overlay {
                StashAIAnchor(ai: ai, model: model, note: note, written: written, selected: selected, run: run, undo: undo) { taps += 1 }
            }
    }
}

/// A single native target keeps the text selection and the same anchor for both menus.
private struct StashAIAnchor: UIViewRepresentable {
    let ai: StashAIController
    let model: PocketModel
    let note: Int
    let written: Bool
    let selected: Bool
    let run: (StashAIAction) -> Void
    let undo: () -> Void
    let tapped: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.accessibilityLabel = "让电脑上的 AI 帮忙"; button.accessibilityIdentifier = "stash-ai"
        button.addAction(UIAction { [weak button, weak coordinator = context.coordinator] _ in if let button { coordinator?.open(button) } }, for: .touchUpInside)
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) { context.coordinator.value = self }
    final class Coordinator {
        var value: StashAIAnchor?
        weak var presented: UIViewController?
        func open(_ button: UIButton) {
            guard presented == nil, let value, let window = button.window else { return }
            var responder: UIResponder? = button
            while responder != nil && !(responder is UIViewController) { responder = responder?.next }
            guard let controller = responder as? UIViewController else { return }
            value.tapped()
            let anchor = button.convert(button.bounds, to: window)
            let host = UIHostingController(rootView: StashAIMenuPanel(ai: value.ai, model: value.model, note: value.note, written: value.written, selected: value.selected, anchor: anchor, run: value.run, undo: value.undo, close: { _ in }))
            host.rootView = StashAIMenuPanel(ai: value.ai, model: value.model, note: value.note, written: value.written, selected: value.selected, anchor: anchor, run: value.run, undo: value.undo) { [weak host] action in host?.dismiss(animated: false, completion: action) }
            host.view.backgroundColor = .clear; host.modalPresentationStyle = .overFullScreen
            host.view.accessibilityViewIsModal = true
            presented = host; controller.present(host, animated: false)
        }
    }
}

private struct StashAIMenuPanel: View {
    @ObservedObject var ai: StashAIController
    @ObservedObject var model: PocketModel
    let note: Int
    let written: Bool
    let selected: Bool
    let anchor: CGRect
    let run: (StashAIAction) -> Void
    let undo: () -> Void
    let close: (@escaping () -> Void) -> Void
    @State private var modelMenu = false
    @State private var models: [NativeModel]?
    @State private var height: CGFloat = 0
    @State private var shown = false
    @State private var closing = false
    private var motion = PocketMotionPolicy()
    init(ai: StashAIController, model: PocketModel, note: Int, written: Bool, selected: Bool, anchor: CGRect,
         run: @escaping (StashAIAction) -> Void, undo: @escaping () -> Void, close: @escaping (@escaping () -> Void) -> Void) {
        self.ai = ai; self.model = model; self.note = note; self.written = written; self.selected = selected
        self.anchor = anchor; self.run = run; self.undo = undo; self.close = close
    }
    var body: some View {
        GeometryReader { geometry in
            let viewport = geometry.frame(in: .global)
            let width = min(modelMenu ? CGFloat(280) : 260, viewport.width)
            let bottom = max(viewport.minY, min(viewport.maxY, anchor.minY - 8))
            let available = max(0, min(viewport.height * 0.55, bottom - viewport.minY))
            let left = min(viewport.maxX - width, max(viewport.minX, anchor.minX))
            let panelHeight = min(height, available)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(shown ? 0.18 : 0).ignoresSafeArea().contentShape(Rectangle()).onTapGesture { finish({}) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if modelMenu { modelRows } else { actionRows }
                    }.padding(6).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { next in
                        height = next
                        if !closing { withAnimation(motion.animation(PocketMotion.morph)) { shown = true } }
                    }
                }.frame(width: width, height: panelHeight)
                    .pocketGlass(in: RoundedRectangle(cornerRadius: 22), dense: true)
                    .buttonStyle(PocketRowButtonStyle()).foregroundStyle(PColor.ink)
                    .modifier(StashAIMenuMorph(progress: shown || !motion.allowed ? 1 : 0,
                        wide: min(1, max(0.34, anchor.width / max(1, width))), tall: min(1, max(0.2, anchor.height / max(1, panelHeight)))))
                    .offset(x: left - viewport.minX, y: bottom - viewport.minY - panelHeight)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(modelMenu ? "stash-ai-model-panel" : "stash-ai-menu-panel")
                    .accessibilityAddTraits(.isModal)
                    .accessibilityLabel(modelMenu ? "模型" : "让 AI 帮忙")
            }
        }.interactiveDismissDisabled()
    }
    @ViewBuilder private var actionRows: some View {
        ForEach(StashAIAction.allCases, id: \.self) { action in
            StashAIMenuRow(title: action == .polish && selected ? "润色选中的文字" : action.label,
                subtitle: action == .clarify ? "整理成一条清楚的需求" : nil,
                icon: action == .clarify ? "AutoAwesome" : action == .polish ? "Edit" : "Description") { finish { run(action) } }
                .disabled(!written || ai.pending(note).contains { $0.action == action }).accessibilityIdentifier("stash-ai-" + action.rawValue)
        }
        if ai.undoHistory[note] != nil {
            StashAIMenuRow(title: "撤销 AI 改写", icon: "ArrowBack") { finish(undo) }.accessibilityIdentifier("stash-ai-undo")
        }
        Rectangle().fill(PColor.line).frame(height: 1).padding(.vertical, 4)
        StashAIMenuRow(title: "模型", subtitle: ai.selectedModel ?? "默认模型", icon: "Cube", action: openModels).accessibilityIdentifier("stash-ai-model")
    }
    @ViewBuilder private var modelRows: some View {
        modelRow(title: "默认模型", subtitle: "用电脑上 Codex 的默认设置", value: nil)
        if let models {
            if models.isEmpty {
                Text(model.online ? "电脑没有提供模型列表" : "连接电脑后可选择模型").pocketText(PType.bodySmall).foregroundStyle(PColor.muted).padding(12)
            } else {
                ForEach(models) { value in modelRow(title: value.name.isEmpty ? value.id : value.name, subtitle: value.name == value.id ? nil : value.id, value: value.id) }
            }
        } else {
            HStack(spacing: 8) { StashAISpinner(); Text("正在读取电脑上的模型").pocketText(PType.bodySmall) }.padding(12)
        }
    }
    private func modelRow(title: String, subtitle: String?, value: String?) -> some View {
        StashAIMenuRow(title: title, subtitle: subtitle, selected: ai.selectedModel == value) {
            finish { Task { do { try await ai.chooseModel(value) } catch { model.storageError = PocketModel.friendly(error) } } }
        }.accessibilityIdentifier("stash-ai-model:" + (value ?? "default"))
    }
    private func openModels() {
        guard !closing else { return }; closing = true
        withAnimation(motion.animation(PocketMotion.exit)) { shown = false }
        Task {
            if motion.allowed { try? await Task.sleep(for: .milliseconds(140)) }
            modelMenu = true; closing = false; models = nil
            withAnimation(motion.animation(PocketMotion.morph)) { shown = true }
            models = (try? await model.stashAIModels()) ?? []
        }
    }
    private func finish(_ action: @escaping () -> Void) {
        guard !closing else { return }; closing = true
        withAnimation(motion.animation(PocketMotion.exit)) { shown = false }
        Task { if motion.allowed { try? await Task.sleep(for: .milliseconds(140)) }; close(action) }
    }
}

private struct StashAIMenuMorph: AnimatableModifier {
    var progress: CGFloat
    let wide: CGFloat
    let tall: CGFloat
    var animatableData: CGFloat { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        content.scaleEffect(x: wide + progress * (1 - wide), y: tall + progress * (1 - tall), anchor: .bottomLeading)
            .opacity(Double(min(1, max(0, progress * 1.6))))
    }
}

/// Android PRow's selection and tap glyph, including its optional explanation.
private struct StashAIMenuRow: View {
    let title: String
    var subtitle: String? = nil
    var icon: String? = nil
    var selected = false
    let action: () -> Void
    @State private var taps = 0
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button { taps += 1; action() } label: {
            HStack(spacing: 12) {
                if let icon { PocketGlyph(icon: icon, size: 19, trigger: taps) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).pocketText(PType.body).lineLimit(1)
                    if let subtitle, !subtitle.isEmpty { Text(subtitle).pocketText(PType.caption).foregroundStyle(PColor.muted).lineLimit(2) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if selected { PocketGlyph(icon: "Check", size: 17) }
            }.padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 48)
                .foregroundStyle(enabled ? PColor.ink : PColor.muted.opacity(0.7))
                .background(selected ? PColor.fillStrong.opacity(0.7) : .clear, in: RoundedRectangle(cornerRadius: PRadii.control))
                .contentShape(RoundedRectangle(cornerRadius: PRadii.control))
        }.accessibilityValue(selected ? "已选" : "")
    }
}

/// PProgress.kt's 270-degree arc, one 900-ms turn, stopped by the shared motion policy.
struct StashAISpinner: View {
    let size: CGFloat
    let stroke: CGFloat
    @State private var start = Date()
    private var motion = PocketMotionPolicy()
    init(size: CGFloat = 18, stroke: CGFloat = 2) { self.size = size; self.stroke = stroke }
    var body: some View {
        TimelineView(.animation(paused: !motion.allowed)) { context in
            Circle().trim(from: 0, to: 0.75).stroke(PColor.muted, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                .padding(stroke / 2).rotationEffect(.degrees((motion.allowed ? context.date.timeIntervalSince(start).truncatingRemainder(dividingBy: 0.9) / 0.9 * 360 : 0) - 90))
        }.frame(width: size, height: size).accessibilityLabel("处理中")
    }
}
