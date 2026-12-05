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
    var body: some View {
        GeometryReader { geometry in
            let maximum = max(0, geometry.size.height - 16) * min(1, max(0.1, fraction))
            let height = context.contentHeight > 0 ? min(maximum, context.contentHeight + context.headerHeight + 8) : maximum
            ZStack(alignment: .bottom) {
                Color.black.opacity(visible ? 0.18 : 0).ignoresSafeArea()
                    .contentShape(Rectangle()).onTapGesture(perform: close)
                    .accessibilityHidden(true)
                VStack(spacing: 0) { content.environment(\.pocketSheetContext, context) }
                    .frame(width: max(0, min(360, geometry.size.width - 16)), height: height)
                    .background(PocketSheetBoundsProbe())
                    .pocketGlass(in: RoundedRectangle(cornerRadius: 28), dense: true)
                    .clipShape(RoundedRectangle(cornerRadius: 28))
                    .accessibilityElement(children: .contain).accessibilityIdentifier("pocket-sheet-panel")
                    .accessibilityHidden(!ready).allowsHitTesting(ready)
                    .offset(y: (visible ? 0 : height + geometry.safeAreaInsets.bottom + 24) + context.drag)
                    .padding(8)
            }.frame(width: geometry.size.width, height: geometry.size.height)
        }.presentationBackground(.clear).interactiveDismissDisabled()
            .onAppear { context.close = close }
            .accessibilityAction(.escape, close)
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
