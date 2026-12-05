import SwiftUI
import UIKit

final class PocketSheetContext: ObservableObject {
    @Published var depth = 1
    @Published var contentHeight: CGFloat = 0
    @Published var headerHeight: CGFloat = 66
    @Published var drag: CGFloat = 0
    var close: () -> Void = {}
}
private struct PocketSheetContextKey: EnvironmentKey { static let defaultValue: PocketSheetContext? = nil }
extension EnvironmentValues {
    var pocketSheetContext: PocketSheetContext? {
        get { self[PocketSheetContextKey.self] }
        set { self[PocketSheetContextKey.self] = newValue }
    }
}

/// Close a Pocket sheet at its root; pushed pages retain native back behavior.
struct PocketDismiss: DynamicProperty {
    @Environment(\.dismiss) private var nativeDismiss
    @Environment(\.pocketSheetContext) private var sheet
    init() {}
    func callAsFunction() {
        if let sheet, sheet.depth == 1 { sheet.close() }
        else { nativeDismiss() }
    }
}

/// Native presentation and keyboard avoidance, with the same unscaled panel as
/// Android. A system detent sheet adds its own backing and scales the panel.
private struct PocketSheetSurface<Content: View>: View {
    let fraction: CGFloat
    let visible: Bool
    let ready: Bool
    let close: () -> Void
    @ViewBuilder let content: Content
    @StateObject private var context = PocketSheetContext()
    @EnvironmentObject private var model: PocketModel
    private var motion = PocketMotionPolicy()
    init(fraction: CGFloat, visible: Bool, ready: Bool, close: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.fraction = fraction; self.visible = visible; self.ready = ready; self.close = close; self.content = content()
    }
    var body: some View {
        GeometryReader { geometry in
            let maximum = max(0, geometry.size.height - 16) * min(1, max(0.1, fraction))
            let height = context.contentHeight > 0 ? min(maximum, context.contentHeight + context.headerHeight + 8) : maximum
            ZStack(alignment: .bottom) {
                Color.black.opacity(visible ? 0.18 : 0).ignoresSafeArea()
                    .contentShape(Rectangle()).onTapGesture(perform: close)
                    .accessibilityHidden(true)
                PocketNativeSheetPanel(visible: visible, ready: ready, drag: context.drag,
                    hiddenOffset: height + geometry.safeAreaInsets.bottom + 24, animated: motion.allowed) {
                    VStack(spacing: 0) { content.environment(\.pocketSheetContext, context).environmentObject(model) }
                        .background(PocketSheetBoundsProbe())
                        .pocketGlass(in: RoundedRectangle(cornerRadius: 28), dense: true)
                        .clipShape(RoundedRectangle(cornerRadius: 28))
                        .accessibilityElement(children: .contain).accessibilityIdentifier("pocket-sheet-panel")
                }.frame(width: max(0, min(360, geometry.size.width - 16)), height: height).padding(8)
            }.frame(width: geometry.size.width, height: geometry.size.height)
        }.presentationBackground(.clear).interactiveDismissDisabled()
            .onAppear { context.close = close }
            .accessibilityAction(.escape, close)
    }
}

/// Keep native navigation's screen coordinates and its displayed layer together.
/// Applying a SwiftUI offset above NavigationStack leaves stale AX frames on iOS 18.
private struct PocketNativeSheetPanel<Content: View>: UIViewControllerRepresentable {
    let visible: Bool
    let ready: Bool
    let drag: CGFloat
    let hiddenOffset: CGFloat
    let animated: Bool
    @ViewBuilder let content: Content
    func makeUIViewController(context: Context) -> Controller {
        Controller(root: AnyView(content.environment(\.self, context.environment)), hiddenOffset: hiddenOffset)
    }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.host.rootView = AnyView(content.environment(\.self, context.environment))
        controller.update(visible: visible, ready: ready, drag: drag, hiddenOffset: hiddenOffset, animated: animated)
    }
    final class Controller: UIViewController {
        let host: UIHostingController<AnyView>
        private var shown = false
        private var previousDrag: CGFloat = 0
        private let initialOffset: CGFloat
        private var animator: UIViewPropertyAnimator?
        init(root: AnyView, hiddenOffset: CGFloat) {
            host = UIHostingController(rootView: root); initialOffset = hiddenOffset
            super.init(nibName: nil, bundle: nil)
            host.safeAreaRegions = []
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            addChild(host); view.addSubview(host.view); host.didMove(toParent: self)
            host.view.backgroundColor = .clear
            host.view.frame = view.bounds
            host.view.transform = CGAffineTransform(translationX: 0, y: initialOffset)
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            host.view.bounds = CGRect(origin: .zero, size: view.bounds.size)
            host.view.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        }
        func update(visible: Bool, ready: Bool, drag: CGFloat, hiddenOffset: CGFloat, animated: Bool) {
            loadViewIfNeeded()
            view.isUserInteractionEnabled = ready; view.accessibilityElementsHidden = !ready
            let switched = shown != visible
            let rebound = visible && drag == 0 && previousDrag != 0
            shown = visible; previousDrag = drag
            let target = CGAffineTransform(translationX: 0, y: visible ? drag : hiddenOffset + drag)
            guard switched || rebound || host.view.transform != target else { return }
            animator?.stopAnimation(true); animator = nil
            if animated && (switched || rebound) {
                let next = visible ? UIViewPropertyAnimator(duration: 0.36, dampingRatio: 0.84) : UIViewPropertyAnimator(duration: 0.14, curve: .easeOut)
                next.addAnimations { [weak self] in self?.host.view.transform = target }
                animator = next; next.startAnimation()
            } else { host.view.transform = target }
        }
    }
}

/// UI tests measure this actual native view, not SwiftUI's presentation-wide
/// accessibility container. It adds no user-facing accessibility element.
private struct PocketSheetBoundsProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        #if DEBUG
        view.isAccessibilityElement = ProcessInfo.processInfo.arguments.contains("--ui-testing")
        view.accessibilityIdentifier = "pocket-sheet-bounds"
        #endif
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

private struct PocketSheetModifier<Sheet: View>: ViewModifier {
    @Binding var isPresented: Bool
    let fraction: CGFloat
    let onDismiss: (() -> Void)?
    @ViewBuilder let sheet: () -> Sheet
    @State private var mounted = false
    @State private var visible = false
    @State private var ready = false
    private var motion = PocketMotionPolicy()
    init(isPresented: Binding<Bool>, fraction: CGFloat, onDismiss: (() -> Void)?, @ViewBuilder sheet: @escaping () -> Sheet) {
        _isPresented = isPresented; self.fraction = fraction; self.onDismiss = onDismiss; self.sheet = sheet
    }
    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $mounted, onDismiss: {
            visible = false; ready = false; isPresented = false; onDismiss?()
        }) {
            PocketSheetSurface(fraction: fraction, visible: visible, ready: ready, close: { isPresented = false }, content: sheet)
                .onAppear {
                    // iOS 18 otherwise caches offscreen AX coordinates from the
                    // first frame of the entering native navigation content.
                    withAnimation(motion.animation(PocketMotion.morph), completionCriteria: .removed) { visible = true } completion: {
                        if isPresented { ready = true }
                    }
                }
        }.onChange(of: isPresented, initial: true) { _, presented in
            if presented {
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { mounted = true }
            } else {
                ready = false
                withAnimation(motion.animation(PocketMotion.exit)) { visible = false }
            }
        }.task(id: isPresented) {
            if !isPresented && mounted {
                if motion.allowed { try? await Task.sleep(for: .milliseconds(140)) }
                if !Task.isCancelled && !isPresented {
                    var transaction = Transaction(); transaction.disablesAnimations = true
                    withTransaction(transaction) { mounted = false }
                }
            }
        }
    }
}

private struct PocketItemSheetModifier<Item: Identifiable, Sheet: View>: ViewModifier {
    @Binding var item: Item?
    let fraction: CGFloat
    let onDismiss: (() -> Void)?
    @ViewBuilder let sheet: (Item) -> Sheet
    @State private var retained: Item?
    func body(content: Content) -> some View {
        content.modifier(PocketSheetModifier(isPresented: Binding(get: { item != nil }, set: { if !$0 { item = nil } }), fraction: fraction, onDismiss: {
            retained = nil; onDismiss?()
        }) {
            if let current = item ?? retained { sheet(current) }
        }).onChange(of: item?.id, initial: true) { _, _ in if let item { retained = item } }
    }
}

extension View {
    /// Report the scroll content's natural size, so a short Android sheet wraps
    /// its rows and a long one scrolls within the requested maximum height.
    func pocketSheetContent() -> some View { modifier(PocketSheetMeasurement(header: false)) }
    func pocketSheet<Content: View>(isPresented: Binding<Bool>, fraction: CGFloat = 0.55, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) -> some View {
        modifier(PocketSheetModifier(isPresented: isPresented, fraction: fraction, onDismiss: onDismiss, sheet: content))
    }
    func pocketSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, fraction: CGFloat = 0.55, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        modifier(PocketItemSheetModifier(item: item, fraction: fraction, onDismiss: onDismiss, sheet: content))
    }
}

private struct PocketSheetMeasurement: ViewModifier {
    let header: Bool
    @Environment(\.pocketSheetContext) private var context
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            guard let context, height > 0 else { return }
            if header { if abs(context.headerHeight - height) > 0.5 { context.headerHeight = height } }
            else if abs(context.contentHeight - height) > 0.5 { context.contentHeight = height }
        }
    }
}

struct PocketSheetNavigationBar<Title: View, Trailing: View>: View {
    @ObservedObject var context: PocketSheetContext
    let back: Bool
    @ViewBuilder let title: Title
    @ViewBuilder let trailing: Trailing
    @Environment(\.dismiss) private var dismiss
    private var motion = PocketMotionPolicy()
    init(context: PocketSheetContext, back: Bool, @ViewBuilder title: () -> Title, @ViewBuilder trailing: () -> Trailing) {
        self.context = context; self.back = back; self.title = title(); self.trailing = trailing()
    }
    var body: some View {
        bar.modifier(PocketSheetMeasurement(header: true))
            .contentShape(Rectangle())
            .gesture(DragGesture(coordinateSpace: .global).onChanged { value in
                let distance = value.translation.height
                context.drag = distance >= 0 ? distance : -120 * (1 - 1 / (abs(distance) / 120 + 1))
            }.onEnded { value in
                if value.translation.height > 72 || (value.translation.height > 8 && value.velocity.height > 900) { context.close() }
                else { withAnimation(motion.animation(PocketMotion.state)) { context.drag = 0 } }
            })
    }
    @ViewBuilder private var bar: some View {
        if context.depth > 1 {
            HStack(spacing: 8) {
                if back { PocketIconButton(icon: "ArrowBack", label: "返回") { dismiss() }.accessibilityIdentifier("pocket-back") }
                title.frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }.frame(minHeight: 48).padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 4)
        } else {
            VStack(spacing: 0) {
                Capsule().fill(PColor.line).frame(width: 36, height: 4).padding(.top, 8).padding(.bottom, 2)
                HStack(spacing: 8) {
                    title.frame(maxWidth: .infinity, alignment: .leading)
                    trailing
                    Button { context.close() } label: {
                        PocketGlyph(icon: "Close", size: 15).foregroundStyle(PColor.muted)
                            .frame(width: 30, height: 30).background(PColor.fillStrong, in: Circle()).frame(width: 48, height: 48)
                    }.buttonStyle(PocketRowButtonStyle()).accessibilityLabel("关闭").accessibilityIdentifier("pocket-back")
                }.padding(.leading, 20).padding(.trailing, 6).padding(.bottom, 4)
            }
        }
    }
}
