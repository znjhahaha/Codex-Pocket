import SwiftUI
import PocketCore

/// AssistantModelPanel.kt: the capsule opens a 320-point panel above its own bounds.
struct AssistantModelDock: View {
    @EnvironmentObject private var model: PocketModel
    @State private var opened = false
    @State private var anchor = CGRect.zero
    @State private var role = 0
    @State private var queries = ["", ""]
    @State private var browsing = [false, false]
    @State private var context: AssistantContext?
    @State private var taps = 0
    private var settings: JSON { model.assistant.raw["settings"] }
    private var catalog: [JSON] { AssistantModels.catalog(model.assistant.raw["models"]) }
    private var requested: String? { settings["coordinator_model"].optionalString ?? settings["model"].optionalString }
    private var effective: JSON? { AssistantModelPresentation.selected(catalog, requested: requested) }
    private var label: String { effective?["displayName"].optionalString ?? requested ?? (settings.isNull ? "模型加载中" : "继承默认模型") }
    private var effort: String? { settings["coordinator_effort"].optionalString ?? settings["effort"].optionalString ?? effective?["defaultReasoningEffort"].optionalString }
    var body: some View {
        HStack {
            HStack(spacing: 6) {
                PocketGlyph(icon: "Settings", size: 16, trigger: taps).foregroundStyle(PColor.muted)
                Text(label).pocketText(PType.labelSmall).lineLimit(1)
                Text("· " + AssistantModelPresentation.effortLabel(effort)).pocketText(PType.labelSmall).foregroundStyle(effort == persistentEffort ? PColor.persistentInk : PColor.muted).lineLimit(1)
                PocketGlyph(icon: "ExpandMore", size: 14).foregroundStyle(PColor.muted)
            }.padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 44)
                .pocketGlass(in: Capsule(), interactive: true).accessibilityHidden(true)
                .overlay { AssistantModelAnchor { bounds in
                    context = try? model.assistantContext(); anchor = bounds; taps += 1
                    var transaction = Transaction(); transaction.disablesAnimations = true
                    withTransaction(transaction) { opened = true }
                }.disabled(!model.online || !model.assistant.known || model.busy.contains("assistant-model")) }
            Spacer(minLength: 0)
        }.fullScreenCover(isPresented: $opened) {
            AssistantModelPopup(anchor: anchor, context: context, role: $role, queries: $queries, browsing: $browsing) {
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { opened = false }
            }.environmentObject(model).presentationBackground(.clear).interactiveDismissDisabled()
        }.onChange(of: "\(model.computer?.id ?? ""):\(model.assistant.identity)") { _, _ in opened = false; role = 0; queries = ["", ""]; browsing = [false, false] }
    }
}

private struct AssistantModelPopup: View {
    @EnvironmentObject private var model: PocketModel
    let anchor: CGRect
    let context: AssistantContext?
    @Binding var role: Int
    @Binding var queries: [String]
    @Binding var browsing: [Bool]
    let close: () -> Void
    @State private var shown = false
    @State private var closing = false
    @State private var readError: String?
    private var motion = PocketMotionPolicy()
    init(anchor: CGRect, context: AssistantContext?, role: Binding<Int>, queries: Binding<[String]>, browsing: Binding<[Bool]>, close: @escaping () -> Void) {
        self.anchor = anchor; self.context = context; _role = role; _queries = queries; _browsing = browsing; self.close = close
    }
    private var settings: JSON { model.assistant.raw["settings"] }
    private var catalog: [JSON] { AssistantModels.catalog(model.assistant.raw["models"]) }
    private var coordinator: Bool { role == 0 }
    private var selected: String? { settings[coordinator ? "coordinator_model" : "model"].optionalString }
    private var effective: JSON? { AssistantModelPresentation.selected(catalog, requested: selected ?? (coordinator ? settings["model"].optionalString : nil)) }
    private var choices: [String] { AssistantModelPresentation.efforts(effective) }
    private var effort: String? {
        settings[coordinator ? "coordinator_effort" : "effort"].optionalString ?? (coordinator ? settings["effort"].optionalString : nil)
            ?? effective?["defaultReasoningEffort"].optionalString.flatMap { choices.contains($0) ? $0 : nil }
    }
    private var enabled: Bool { model.online && !model.busy.contains("assistant-model") && context?.matches(computer: model.computer?.id, state: model.assistant, generation: model.generation) == true }
    var body: some View {
        GeometryReader { geometry in
            let origin = geometry.frame(in: .global).origin
            let localAnchor = anchor.offsetBy(dx: -origin.x, dy: -origin.y)
            ZStack {
                Color.black.opacity(shown ? 0.18 : 0).ignoresSafeArea().contentShape(Rectangle()).onTapGesture { finish() }
                AssistantModelPanelLayout(anchor: localAnchor) {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            PocketSlideRow(selection: $role, count: 2, height: 32, radius: 16) { index, selected in
                                Text(index == 0 ? "助理" : "工作").pocketText(PType.labelSmall).foregroundStyle(selected ? PColor.onAccentSoft : PColor.muted)
                            }.padding(5).background(PColor.fill, in: Capsule()).accessibilityIdentifier("assistant-model-role")
                            PocketIconButton(icon: "Refresh", label: "重新读取目录") { refresh() }.disabled(!model.online || model.assistantLoading)
                        }.frame(minHeight: 44)
                        if !browsing[role], let effective {
                            Button { browsing[role] = true } label: { PRow(title: effective["displayName"].optionalString ?? AssistantModels.name(effective)) }.accessibilityIdentifier("assistant-model-choose")
                        } else { modelChoices }
                        if let readError { Text(readError).pocketText(PType.bodySmall).foregroundStyle(PColor.warning).padding(.horizontal, 12) }
                        if model.assistantLoading && catalog.isEmpty { HStack(spacing: 8) { QuietWorking(); Text("正在读取模型目录").pocketText(PType.bodySmall) }.padding(12) }
                        if !choices.isEmpty {
                            Rectangle().fill(PColor.line).frame(height: 1).padding(.top, 4)
                            HStack(spacing: 0) {
                                Text("思考强度 · " + AssistantModelPresentation.effortLabel(effort)).pocketText(PType.labelSmall).foregroundStyle(effort == persistentEffort && choices.contains(persistentEffort) ? PColor.persistentInk : PColor.muted).padding(.leading, 12).frame(maxWidth: .infinity, alignment: .leading)
                                Button(coordinator ? "跟随工作" : "默认") { select(effort: nil, selectingEffort: true) }.pocketText(PType.labelSmall).frame(minHeight: 48).padding(.horizontal, 12).disabled(!enabled)
                            }
                            AssistantEffortTrack(choices: choices, selected: effort) { select(effort: $0, selectingEffort: true) }.disabled(!enabled)
                        }
                    }.padding(6).pocketGlass(in: RoundedRectangle(cornerRadius: 22), dense: true)
                        .modifier(AssistantModelPanelEntrance(anchor: localAnchor, shown: shown))
                        .accessibilityIdentifier("assistant-model-panel").accessibilityAddTraits(.isModal)
                }
            }.onAppear { withAnimation(motion.animation(PocketMotion.morph)) { shown = true }; refresh() }
        }.onDisappear { shown = false }
    }
    private var modelChoices: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                PocketGlyph(icon: "Search", size: 16).foregroundStyle(PColor.muted)
                TextField("搜索模型", text: Binding(get: { queries[role] }, set: { queries[role] = $0 })).pocketTextField(bare: true).accessibilityIdentifier("model-search")
            }.padding(.horizontal, 12).frame(minHeight: 48).background(PColor.fillStrong.opacity(0.8), in: Capsule()).padding(4)
            let matches = catalog.filter { queries[role].isEmpty || AssistantModels.name($0).localizedCaseInsensitiveContains(queries[role]) || $0["displayName"].string.localizedCaseInsensitiveContains(queries[role]) }
            if matches.isEmpty, !queries[role].isEmpty { Text("没有匹配的模型").pocketText(PType.body).foregroundStyle(PColor.muted).padding(12) }
            ScrollView {
                VStack(spacing: 0) {
                    modelRow(coordinator ? "跟随工作设置" : "跟随运行入口默认", selected: selected == nil) { select() }
                    if let selected, !catalog.contains(where: { AssistantModels.name($0) == selected }) { modelRow(selected + "（已保存）", selected: true, action: {}).disabled(true) }
                    ForEach(Array(matches.enumerated()), id: \.offset) { _, item in
                        modelRow(item["displayName"].optionalString ?? AssistantModels.name(item), selected: selected == AssistantModels.name(item)) { select(name: AssistantModels.name(item)) }
                    }
                }
            }.frame(maxHeight: 240).id("\(role):\(queries[role])").accessibilityIdentifier("model-list")
        }
    }
    private func modelRow(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) { Text(title).pocketText(PType.body).frame(maxWidth: .infinity, alignment: .leading); if selected { PocketGlyph(icon: "Check", size: 18).foregroundStyle(PColor.accent) } }
                .padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 48).contentShape(Rectangle())
        }.buttonStyle(PocketRowButtonStyle()).disabled(!enabled)
    }
    private func refresh() {
        guard model.online else { return }
        model.run("assistant-model-read") { do { try await model.loadAssistant(); readError = nil } catch { readError = PocketModel.friendly(error) } }
    }
    private func select(name: String? = nil, effort: String? = nil, selectingEffort: Bool = false) {
        guard let context else { return }
        let capturedRole = role
        model.run("assistant-model") {
            do { try await model.updateAssistantModel(coordinator: capturedRole == 0, model: name, effort: effort, selectingEffort: selectingEffort, context: context); if !selectingEffort { browsing[capturedRole] = false }; readError = nil }
            catch { readError = PocketModel.friendly(error) }
        }
    }
    private func finish() {
        guard !closing else { return }; closing = true
        withAnimation(motion.animation(PocketMotion.exit)) { shown = false }
        Task { if motion.allowed { try? await Task.sleep(for: .milliseconds(140)) }; close() }
    }
}

private struct AssistantModelPanelLayout: Layout {
    let anchor: CGRect
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let panel = subviews.first else { return }
        let room = AssistantModelPresentation.bounds(viewport: bounds.insetBy(dx: 12, dy: 12), anchor: anchor)
        let offer = ProposedViewSize(width: room.width, height: room.height)
        let measured = panel.sizeThatFits(offer)
        panel.place(at: CGPoint(x: room.maxX, y: room.maxY), anchor: .bottomTrailing, proposal: ProposedViewSize(width: room.width, height: min(room.height, measured.height)))
    }
}

private struct AssistantModelPanelEntrance: ViewModifier {
    let anchor: CGRect
    let shown: Bool
    @State private var size = CGSize(width: 320, height: 200)
    private var motion = PocketMotionPolicy()
    init(anchor: CGRect, shown: Bool) { self.anchor = anchor; self.shown = shown }
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0 }
            .scaleEffect(x: shown || !motion.allowed ? 1 : min(1, max(0.34, anchor.width / max(1, size.width))), y: shown || !motion.allowed ? 1 : min(1, max(0.2, anchor.height / max(1, size.height))), anchor: .bottomTrailing)
            .opacity(shown || !motion.allowed ? 1 : 0)
    }
}
