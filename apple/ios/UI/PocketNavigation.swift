import SwiftUI
import UIKit

private struct PocketBackActionKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}
extension EnvironmentValues {
    var pocketBackAction: (() -> Void)? {
        get { self[PocketBackActionKey.self] }
        set { self[PocketBackActionKey.self] = newValue }
    }
}

/// Native navigation owns the destination and swipe-back; Pocket owns the visible chrome.
struct PocketNavigationBar<Title: View, Trailing: View>: View {
    var back = true
    @ViewBuilder var title: Title
    @ViewBuilder var trailing: Trailing
    @Environment(\.dismiss) private var dismiss
    @Environment(\.pocketBackAction) private var backAction

    var body: some View {
        HStack(spacing: 8) {
            if back {
                PocketIconButton(icon: "arrow.left", label: "返回") {
                    if let backAction { backAction() } else { dismiss() }
                }.accessibilityIdentifier("pocket-back")
            }
            title.frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .frame(minHeight: 48)
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 4)
    }
}

extension View {
    func pocketHeader<Title: View, Trailing: View>(back: Bool = true,
        @ViewBuilder title: () -> Title, @ViewBuilder trailing: () -> Trailing) -> some View {
        toolbar(.hidden, for: .navigationBar)
            .background { if back { PocketNativeBackGesture().allowsHitTesting(false) } }
            .safeAreaInset(edge: .top, spacing: 0) {
                PocketNavigationBar(back: back, title: title, trailing: trailing)
            }
    }
    func pocketNavigation<Trailing: View>(title: String, subtitle: String? = nil, back: Bool = true,
        @ViewBuilder trailing: () -> Trailing) -> some View {
        pocketHeader(back: back) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(PFont.titleLarge).foregroundStyle(PColor.ink)
                    .lineLimit(1).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("pocket-navigation-title")
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(PFont.bodySmall).foregroundStyle(PColor.muted).lineLimit(1)
                }
            }
        } trailing: { trailing() }
    }
    func pocketNavigation(title: String, subtitle: String? = nil, back: Bool = true) -> some View {
        pocketNavigation(title: title, subtitle: subtitle, back: back) { EmptyView() }
    }
}

/// Retain UINavigationController's interactive pop when Pocket draws its header.
/// The system gesture and transition remain in charge; only the hidden-bar gate
/// is replaced while a pushed Pocket page is visible.
private struct PocketNativeBackGesture: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.restore() }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var gesture: UIGestureRecognizer?
        private weak var original: UIGestureRecognizerDelegate?
        private var wasEnabled = true
        #if DEBUG
        private var lastTrace = ""
        private func trace(_ phase: String) {
            guard ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return }
            let navigation = navigationController
            let pop = navigation?.interactivePopGestureRecognizer
            let state = "\(phase) parent=\(parent.map { String(describing: type(of: $0)) } ?? "none") count=\(navigation?.viewControllers.count ?? -1) hidden=\(navigation?.isNavigationBarHidden ?? false) enabled=\(pop?.isEnabled ?? false) owner=\(pop?.delegate === self) delegate=\(pop?.delegate.map { String(describing: type(of: $0)) } ?? "none") window=\(pop?.view?.window != nil) interactive=\(pop?.view?.isUserInteractionEnabled ?? false) state=\(pop?.state.rawValue ?? -1)"
            if state != lastTrace { print("PocketBack \(state)"); lastTrace = state }
            if phase == "after-3.0", let surface = pop?.view, let window = surface.window {
                let point = CGPoint(x: 2, y: window.bounds.midY)
                let hit = window.hitTest(point, with: nil)
                var chain: [String] = []
                var ancestor = hit
                while let current = ancestor {
                    chain.append("\(type(of: current)) frame=\(current.frame) enabled=\(current.isUserInteractionEnabled) hidden=\(current.isHidden)")
                    ancestor = current.superview
                }
                print("PocketBack hit=\(chain.joined(separator: " -> "))")
                print("PocketBack surface=\(type(of: surface)) bounds=\(surface.bounds) frame=\(surface.convert(surface.bounds, to: window)) hitInside=\(hit?.isDescendant(of: surface) ?? false) recognizer=\(String(describing: pop))")
            }
        }
        #endif

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            install()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                for seconds in [1.0, 3.0, 8.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                        self?.trace("after-\(seconds)")
                    }
                }
            }
            #endif
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            if view.window != nil { install() }
        }
        private func install() {
            #if DEBUG
            trace("install")
            #endif
            guard let navigation = navigationController, navigation.isNavigationBarHidden,
                  navigation.viewControllers.count > 1, let pop = navigation.interactivePopGestureRecognizer else { return }
            // An outgoing page can lay out again during a push. Only the page
            // at the top may own the shared navigation controller's recognizer.
            var page: UIViewController = self
            while let parent = page.parent, parent !== navigation { page = parent }
            guard page === navigation.topViewController else { return }
            guard pop.delegate !== self else { return }
            if let previous = pop.delegate as? Controller {
                // Transfer the original UIKit delegate, never another Pocket
                // proxy: forwarding between page proxies can recurse forever.
                original = previous.original; wasEnabled = previous.wasEnabled
                previous.gesture = nil; previous.original = nil
            } else {
                original = pop.delegate; wasEnabled = pop.isEnabled
            }
            gesture = pop
            pop.delegate = self; pop.isEnabled = true
        }
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            restore()
        }
        func restore() {
            if let gesture, gesture.delegate === self {
                gesture.delegate = original
                gesture.isEnabled = wasEnabled
            }
            gesture = nil; original = nil
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            #if DEBUG
            trace("begin")
            #endif
            guard let navigation = navigationController, navigation.viewControllers.count > 1,
                  navigation.transitionCoordinator == nil else { return false }
            if navigation.isNavigationBarHidden { return true }
            return original?.gestureRecognizerShouldBegin?(gestureRecognizer) ?? true
        }
        // UIKit can reject the input before asking shouldBegin when its bar is
        // hidden. Keep the native recognizer and transition, but admit that input
        // for a pushed Pocket page as well as admitting the eventual gesture.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            let accepted = original?.gestureRecognizer?(gestureRecognizer, shouldReceive: touch) ?? true
            #if DEBUG
            trace("touch original=\(accepted)")
            #endif
            return admitsHiddenBarPop || accepted
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
            let accepted = original?.gestureRecognizer?(gestureRecognizer, shouldReceive: event) ?? true
            #if DEBUG
            trace("event original=\(accepted)")
            #endif
            return admitsHiddenBarPop || accepted
        }
        private var admitsHiddenBarPop: Bool {
            guard let navigation = navigationController else { return false }
            return navigation.isNavigationBarHidden && navigation.viewControllers.count > 1
                && navigation.transitionCoordinator == nil
        }
        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || original?.responds(to: selector) == true
        }
        override func forwardingTarget(for selector: Selector!) -> Any? {
            if original?.responds(to: selector) == true { return original }
            return super.forwardingTarget(for: selector)
        }
    }
}

struct PocketHomeDock: View {
    @Binding var selection: Int
    var assistant: () -> Void
    @Namespace private var pill
    private var motion = PocketMotionPolicy()
    private let tabs: [(Int, String, String, String)] = [
        (0, "会话", "bubble.left", "chats"), (1, "灵感", "lightbulb", "stash"), (3, "管理", "slider.horizontal.3", "devices")
    ]
    init(selection: Binding<Int>, assistant: @escaping () -> Void) {
        _selection = selection
        self.assistant = assistant
    }
    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(tabs, id: \.0) { tab in
                    let selected = selection == tab.0
                    Button {
                        withAnimation(motion.animation(PocketMotion.follow)) { selection = tab.0 }
                    } label: {
                        VStack(spacing: 2) {
                            Image(pocket: tab.2).resizable().scaledToFit().frame(width: 21, height: 21)
                            Text(tab.1).font(PFont.labelSmall)
                        }.foregroundStyle(selected ? PColor.onAccentSoft : PColor.muted)
                            .frame(maxWidth: .infinity).frame(minHeight: 58)
                            .background {
                                if selected { Capsule().fill(PColor.accentSoft).matchedGeometryEffect(id: "selection", in: pill) }
                            }.contentShape(Capsule())
                    }.buttonStyle(.plain)
                        .accessibilityIdentifier("home-tab-" + tab.3)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                }
            }.padding(6).pocketGlass(in: Capsule(), dense: true)
            Button(action: assistant) {
                AssistantFace(lively: true).frame(width: 48, height: 48)
                    .frame(width: 60, height: 60).pocketGlass(in: Circle(), interactive: true)
            }.buttonStyle(.plain).accessibilityLabel("助理").accessibilityIdentifier("home-assistant")
        }.padding(.horizontal, 18).padding(.vertical, 10)
    }
}
