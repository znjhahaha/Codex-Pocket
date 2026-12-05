import SwiftUI
import PocketCore

/// The model capsule is below the composer, matching AssistantModelPanel.kt.
struct AssistantModelDock: View {
    @EnvironmentObject private var model: PocketModel
    @State private var opened = false
    @State private var role = 0
    @State private var query = ""
    @State private var context: AssistantContext?
    private var settings: JSON { model.assistant.raw["settings"] }
    private var catalog: [JSON] { AssistantModels.catalog(model.assistant.raw["models"]) }
    private var effective: JSON? { AssistantModels.effective(settings: settings, models: catalog, coordinator: true) }
    private var label: String { effective?["displayName"].optionalString ?? settings["coordinator_model"].optionalString ?? settings["model"].optionalString ?? "继承默认模型" }
    private var effort: String { settings["coordinator_effort"].optionalString ?? settings["effort"].optionalString ?? effective?["defaultReasoningEffort"].optionalString ?? "继承强度" }
    var body: some View {
        HStack {
            Button { context = try? model.assistantContext(); opened = true } label: {
                HStack(spacing: 6) {
                    PocketGlyph(icon: "Settings", size: 16).foregroundStyle(PColor.muted)
                    Text(label).pocketText(PType.labelSmall).lineLimit(1)
                    Text("· " + effort).pocketText(PType.labelSmall).foregroundStyle(PColor.muted).lineLimit(1)
                    PocketGlyph(icon: "ExpandMore", size: 14).foregroundStyle(PColor.muted)
                }.padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 44).pocketGlass(in: Capsule(), interactive: true)
            }.buttonStyle(PocketRowButtonStyle()).disabled(!model.online || !model.assistant.known || model.busy.contains("assistant-model"))
                .accessibilityIdentifier("assistant-model-open")
            Spacer(minLength: 0)
        }.pocketSheet(isPresented: $opened, fraction: 0.62) {
            NavigationStack {
                AssistantPage {
                    HStack(spacing: 0) {
                        PocketSegments(labels: ["助理", "工作"], selection: $role)
                        PocketIconButton(icon: "Refresh", label: "重新读取目录") { model.run("assistant-model-read") { try await model.loadAssistant() } }.disabled(!model.online)
                    }
                    TextField("搜索模型", text: $query).pocketTextField()
                    let coordinator = role == 0
                    let selected = settings[coordinator ? "coordinator_model" : "model"].optionalString
                    let chosen = AssistantModels.effective(settings: settings, models: catalog, coordinator: coordinator)
                    Button { select(coordinator: coordinator) } label: { PRow(title: coordinator ? "跟随工作设置" : "跟随运行入口默认", chevron: false) }
                    ForEach(Array(catalog.filter { query.isEmpty || AssistantModels.name($0).localizedCaseInsensitiveContains(query) || $0["displayName"].string.localizedCaseInsensitiveContains(query) }.enumerated()), id: \.offset) { _, item in
                        Button { select(coordinator: coordinator, name: AssistantModels.name(item)) } label: {
                            HStack {
                                PRow(title: item["displayName"].optionalString ?? AssistantModels.name(item), subtitle: item["description"].optionalString, chevron: false)
                                if selected == AssistantModels.name(item) { PocketGlyph(icon: "Check", size: 18).foregroundStyle(PColor.accent).padding(.trailing, 12) }
                            }
                        }
                    }
                    let efforts = chosen.map(AssistantModels.efforts) ?? []
                    if !efforts.isEmpty {
                        AssistantChoice(title: "思考强度", selection: Binding(
                            get: { settings[coordinator ? "coordinator_effort" : "effort"].string },
                            set: { select(coordinator: coordinator, effort: $0.isEmpty ? nil : $0, selectingEffort: true) }),
                            options: [("", coordinator ? "跟随工作" : "默认")] + efforts.map { ($0, $0) })
                    }
                }.pocketNavigation(title: "选择模型")
            }.task { if model.online { model.run("assistant-model-read") { try await model.loadAssistant() } } }
        }
    }
    private func select(coordinator: Bool, name: String? = nil, effort: String? = nil, selectingEffort: Bool = false) {
        guard let context else { return }
        model.run("assistant-model") { try await model.updateAssistantModel(coordinator: coordinator, model: name, effort: effort, selectingEffort: selectingEffort, context: context) }
    }
}
