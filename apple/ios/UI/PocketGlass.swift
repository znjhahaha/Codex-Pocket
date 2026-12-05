import SwiftUI
import UIKit

/// Pocket owns geometry and motion. iOS only supplies the glass material inside it.
private struct PocketGlass<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let clear: Bool
    let dense: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    private var motion = PocketMotionPolicy()
    @AppStorage("glass-effects") private var enabled = true

    init(shape: S, interactive: Bool, clear: Bool, dense: Bool) {
        self.shape = shape
        self.interactive = interactive
        self.clear = clear
        self.dense = dense
    }

    private var opaque: Bool {
        !enabled || reduceTransparency || contrast == .increased || !motion.glassAllowed
    }

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let tint = Color(uiColor: UIColor(rgb: dark ? 0x232325 : 0xFFFFFF))
        let alpha: Double = clear ? (dark ? 0.26 : 0.20) : dense ? (dark ? 0.66 : 0.68) : (dark ? 0.44 : 0.40)
        let blurStyle: UIBlurEffect.Style = clear ? (dark ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight)
            : dense ? (dark ? .systemMaterialDark : .systemMaterialLight)
            : (dark ? .systemThinMaterialDark : .systemThinMaterialLight)
        content
            .background {
                ZStack {
                    if opaque {
                        PColor.surface
                    } else {
                        if #available(iOS 26.0, *) {
                            Color.clear.glassEffect(.regular.tint(tint.opacity(clear ? 0.08 : dense ? 0.30 : 0.16)), in: shape)
                        } else {
                        PocketBackdropBlur(style: blurStyle)
                        tint.opacity(alpha)
                        GeometryReader { geometry in
                            let reach: CGFloat = min(28, min(geometry.size.width, geometry.size.height) / 2) + 14
                            shape.stroke(LinearGradient(stops: [
                                .init(color: .white, location: 0),
                                .init(color: .white, location: 0.35),
                                .init(color: .white.opacity(0), location: 1)
                            ], startPoint: .topLeading,
                               endPoint: UnitPoint(x: reach / max(1, geometry.size.width), y: reach / max(1, geometry.size.height))),
                                lineWidth: 1)
                                .opacity(dark ? 0.16 : 0.32)
                        }
                        }
                    }
                }
                .clipShape(shape)
                .shadow(color: .black.opacity(interactive && !opaque ? 0.04 : 0), radius: 2, y: 1)
                .allowsHitTesting(false)
            }
    }
}

/// A stable native material. Finishing a partially completed effect animator
/// discarded the blur on iOS 18 and left background text legible through dialogs.
private struct PocketBackdropBlur: UIViewRepresentable {
    let style: UIBlurEffect.Style

    final class Coordinator {
        var style: UIBlurEffect.Style?

        func update(_ view: UIVisualEffectView, style: UIBlurEffect.Style) {
            guard self.style != style else { return }
            view.effect = UIBlurEffect(style: style)
            self.style = style
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        context.coordinator.update(view, style: style)
        return view
    }
    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        context.coordinator.update(view, style: style)
    }
    static func dismantleUIView(_ view: UIVisualEffectView, coordinator: Coordinator) {
        view.effect = nil
    }
}

extension View {
    func pocketGlass<S: Shape>(in shape: S, interactive: Bool = false, clear: Bool = false, dense: Bool = false) -> some View {
        modifier(PocketGlass(shape: shape, interactive: interactive, clear: clear, dense: dense))
    }

    func pocketFloatingBar() -> some View {
        pocketGlass(in: RoundedRectangle(cornerRadius: 28, style: .circular), dense: true)
            .padding(.horizontal, 16).padding(.vertical, 8)
    }
}
