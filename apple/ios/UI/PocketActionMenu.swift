import SwiftUI
import UIKit

struct PocketMenuAction {
    let title: String
    let icon: String
    let enabled: Bool
    let perform: () -> Void
    init(_ title: String, icon: String, enabled: Bool = true, perform: @escaping () -> Void) { self.title = title; self.icon = icon; self.enabled = enabled; self.perform = perform }
}

/// Native UIButton retains its target while an editor is first responder. The
/// anchored panel itself uses Android PMenu's geometry, icon order and spring.
struct PocketActionMenu: UIViewRepresentable {
    let title: String
    let identifier: String
    let actions: [PocketMenuAction]
    var icon: String? = "MoreHoriz"
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.addAction(UIAction { [weak button, weak coordinator = context.coordinator] _ in
            if let button { coordinator?.open(from: button) }
        }, for: .touchUpInside)
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) {
        button.accessibilityLabel = title; button.accessibilityIdentifier = identifier
        button.setImage(icon.flatMap { PocketSymbols.assetName(for: $0) }.flatMap { UIImage(named: $0) }, for: .normal)
        button.tintColor = UIColor(PColor.ink); context.coordinator.actions = actions
    }
    final class Coordinator {
        var actions: [PocketMenuAction] = []
        weak var presented: UIViewController?
        func open(from button: UIButton) {
            guard presented == nil, let window = button.window else { return }
            var responder: UIResponder? = button
            while responder != nil && !(responder is UIViewController) { responder = responder?.next }
            guard let controller = responder as? UIViewController else { return }
            let anchor = button.convert(button.bounds, to: window)
            let host = UIHostingController(rootView: PocketMenuPanel(anchor: anchor, actions: actions, close: { _ in }))
            host.rootView = PocketMenuPanel(anchor: anchor, actions: actions) { [weak host] action in
                host?.dismiss(animated: false, completion: action)
            }
            host.view.backgroundColor = .clear; host.modalPresentationStyle = .overFullScreen
            presented = host; controller.present(host, animated: false)
        }
    }
}

struct PocketAnchoredMenu<Label: View>: View {
    let title: String
    let identifier: String
    let actions: [PocketMenuAction]
    @ViewBuilder let label: Label
    var body: some View {
        label.accessibilityHidden(true).overlay {
            PocketActionMenu(title: title, identifier: identifier, actions: actions, icon: nil)
        }
    }
}
private struct PocketMenuPanel: View {
    let anchor: CGRect
    let actions: [PocketMenuAction]
    let close: (@escaping () -> Void) -> Void
    @State private var shown = false
    @State private var closing = false
    private var motion = PocketMotionPolicy()
    init(anchor: CGRect, actions: [PocketMenuAction], close: @escaping (@escaping () -> Void) -> Void) {
        self.anchor = anchor; self.actions = actions; self.close = close
    }
    var body: some View {
        GeometryReader { geometry in
            let width = min(300.0, geometry.size.width - 24)
            let height = min(CGFloat(actions.count) * 48 + 12, geometry.size.height - geometry.safeAreaInsets.top - geometry.safeAreaInsets.bottom - 24)
            let below = anchor.maxY + height + 8 < geometry.size.height - geometry.safeAreaInsets.bottom
            let left = min(geometry.size.width - width - 12, max(12, anchor.maxX - width))
            let top = below ? anchor.maxY + 6 : max(geometry.safeAreaInsets.top + 12, anchor.minY - height - 6)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(shown ? 0.12 : 0).ignoresSafeArea().contentShape(Rectangle()).onTapGesture { finish({}) }
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
                            Button { finish(action.perform) } label: { PRow(title: action.title, icon: action.icon, chevron: false) }.disabled(!action.enabled)
                        }
                    }.padding(6)
                }.frame(width: width, height: height).pocketGlass(in: RoundedRectangle(cornerRadius: 22), dense: true)
                    .buttonStyle(PocketRowButtonStyle()).foregroundStyle(PColor.ink).font(PFont.body)
                    .scaleEffect(x: shown || !motion.allowed ? 1 : max(0.34, anchor.width / width), y: shown || !motion.allowed ? 1 : max(0.2, anchor.height / height), anchor: below ? .topTrailing : .bottomTrailing)
                    .opacity(shown || !motion.allowed ? 1 : 0).offset(x: left, y: top)
                    .accessibilityAddTraits(.isModal)
            }.onAppear { withAnimation(motion.animation(PocketMotion.morph)) { shown = true } }
        }.ignoresSafeArea().interactiveDismissDisabled()
    }
    private func finish(_ action: @escaping () -> Void) {
        guard !closing else { return }; closing = true
        withAnimation(motion.animation(PocketMotion.exit)) { shown = false }
        Task { if motion.allowed { try? await Task.sleep(for: .milliseconds(140)) }; close(action) }
    }
}

struct PocketTextShare: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
