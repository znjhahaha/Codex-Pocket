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
                .onChange(of: model.initialized) { _, ready in if ready { delegate.flushPending() } }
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
    var body: some View {
        Group {
            if let failure = model.storageError {
                VStack(spacing: 20) { PocketMark(); Text("资料暂时无法打开").font(.title2.bold()); Text(failure); Button("重新打开") { model.storageError = nil; Task { await model.initialize() } }.buttonStyle(PocketButtonStyle(primary: true)) }.padding(30)
            } else {
                TabView(selection: $model.tab) {
                    Tab("对话", systemImage: "bubble.left.and.bubble.right", value: 0) {
                        NavigationStack { SessionsView() }
                            .toolbar(model.selected == nil ? .visible : .hidden, for: .tabBar)
                    }
                    Tab("灵感", systemImage: "lightbulb", value: 1) { NavigationStack { StashHomeView() } }
                    Tab("助理", systemImage: "bubble.left.and.text.bubble.right", value: 2) { NavigationStack { AssistantView() } }
                    Tab("设置", systemImage: "slider.horizontal.3", value: 3) { NavigationStack { SettingsView() } }
                }
            }
        }.pocketScreen()
            .alert("暂时无法完成", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("好") { model.error = nil } } message: { Text(model.error ?? "") }
            .sheet(isPresented: $tutorial, onDismiss: { tutorialVersion = 1 }) { TutorialView() }
            .task { if tutorialVersion < 1 && !ProcessInfo.processInfo.arguments.contains("--ui-testing") { tutorial = true } }
    }
}
