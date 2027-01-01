import SwiftUI
import PocketCore

@main
struct CodexPocketApp: App {
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var delegate
    @StateObject private var model = PocketModel()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appearance") private var appearance = "system"
    var body: some Scene {
        WindowGroup {
            PocketRoot().environmentObject(model)
                .pocketAccessibilityFixture()
                .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
                .task { delegate.model = model; await model.initialize(); delegate.flushPending() }
                .onChange(of: model.initialized) { _, ready in
                    if ready { delegate.flushPending(); StashAIController.shared.bind(model) }
                }
                .onChange(of: scenePhase) { _, phase in Task { await model.setForeground(phase == .active) } }
                .onOpenURL { url in model.run("deep-link") { try await model.route(url) } }
                .onReceive(NotificationCenter.default.publisher(for: .pocketIntentDestination)) { _ in model.consumeIntentDestination() }
        }
    }
}

struct PocketRoot: View {
    @EnvironmentObject private var model: PocketModel
    @AppStorage("tutorial-version") private var tutorialVersion = 0
    @State private var tutorial = false
    @State private var previousHomeTab = 0
    var body: some View {
        Group {
            if let failure = model.storageError {
                VStack(spacing: 20) { PocketMark(); Text("资料暂时无法打开").font(PFont.titleLarge); Text(failure); Button("重新打开") { model.storageError = nil; Task { await model.initialize() } }.buttonStyle(PocketButtonStyle(primary: true)) }.padding(30)
            } else {
                NavigationStack {
                ZStack {
                    PocketSiblingPage(index: 0, selected: homeSelection) { SessionsView() }
                    PocketSiblingPage(index: 1, selected: homeSelection) { StashHomeView() }
                    PocketSiblingPage(index: 3, selected: homeSelection) { SettingsView() }
                }.safeAreaInset(edge: .bottom, spacing: 0) { homeDock }
                    .navigationDestination(isPresented: Binding(get: { model.tab == 2 }, set: { if !$0 { model.tab = previousHomeTab } })) {
                        AssistantView().pocketScreen()
                    }
                    .pocketTransitions()
                }
            }
        }.pocketScreen()
            .alert("暂时无法完成", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("好") { model.error = nil } } message: { Text(model.error ?? "") }
            .fullScreenCover(isPresented: $tutorial, onDismiss: { tutorialVersion = 1 }) { TutorialView() }
            .pocketSheet(isPresented: $model.taskCenterOpen, fraction: 0.92) { NavigationStack { TaskCenterView() } }
            .task { if tutorialVersion < 1 && !ProcessInfo.processInfo.arguments.contains("--ui-testing") { tutorial = true } }
            .onChange(of: model.tab) { _, tab in if tab != 2 { previousHomeTab = tab } }
    }
    private var homeSelection: Int { model.tab == 2 ? previousHomeTab : model.tab }
    @ViewBuilder private var homeDock: some View {
        if model.tab != 0 || model.selected == nil {
            PocketHomeDock(selection: $model.tab) {
                previousHomeTab = model.tab
                model.tab = 2
            }
        }
    }
}
