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
    @State private var previousHomeTab = 0
    var body: some View {
        Group {
            if let failure = model.storageError {
                VStack(spacing: 20) { PocketMark(); Text("资料暂时无法打开").font(PFont.titleLarge); Text(failure); Button("重新打开") { model.storageError = nil; Task { await model.initialize() } }.buttonStyle(PocketButtonStyle(primary: true)) }.padding(30)
            } else {
                TabView(selection: Binding(get: { model.tab == 2 ? previousHomeTab : model.tab }, set: { model.tab = $0 })) {
                    NavigationStack { SessionsView().safeAreaInset(edge: .bottom, spacing: 0) { homeDock } }
                        .toolbar(.hidden, for: .tabBar).tag(0)
                    NavigationStack { StashHomeView().safeAreaInset(edge: .bottom, spacing: 0) { homeDock } }
                        .toolbar(.hidden, for: .tabBar).tag(1)
                    NavigationStack { SettingsView().safeAreaInset(edge: .bottom, spacing: 0) { homeDock } }
                        .toolbar(.hidden, for: .tabBar).tag(3)
                }
                    .fullScreenCover(isPresented: Binding(get: { model.tab == 2 }, set: { if !$0 { model.tab = previousHomeTab } })) {
                        NavigationStack { AssistantView() }.pocketScreen()
                    }
            }
        }.pocketScreen()
            .alert("暂时无法完成", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("好") { model.error = nil } } message: { Text(model.error ?? "") }
            .sheet(isPresented: $tutorial, onDismiss: { tutorialVersion = 1 }) { TutorialView() }
            .task { if tutorialVersion < 1 && !ProcessInfo.processInfo.arguments.contains("--ui-testing") { tutorial = true } }
    }
    @ViewBuilder private var homeDock: some View {
        if model.tab != 0 || model.selected == nil {
            PocketHomeDock(selection: $model.tab) {
                previousHomeTab = model.tab
                model.tab = 2
            }
        }
    }
}
