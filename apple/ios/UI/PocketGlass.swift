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
        let blurAmount: CGFloat = clear ? 0.125 : dense ? 0.4 : 0.25
        content
            .background {
                ZStack {
                    if opaque {
                        PColor.surface
                    } else {
                        if #available(iOS 26.0, *) {
                            Color.clear.glassEffect(.regular.tint(tint.opacity(clear ? 0.08 : dense ? 0.30 : 0.16)), in: shape)
                        } else {
                        PocketBackdropBlur(dark: dark, amount: blurAmount)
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

/// Public UIKit blur only. Its intensity approximates Android's 2.5/5/8dp blur;
/// UIKit exposes neither a pixel radius nor Android's lens refraction. Calibrate
/// diffusion on the Mac visual pass; Pocket tint and rim are independent of it.
private struct PocketBackdropBlur: UIViewRepresentable {
    let dark: Bool
    let amount: CGFloat

    final class Coordinator {
        var dark: Bool?
        var amount: CGFloat?

        func update(_ view: UIVisualEffectView, dark: Bool, amount: CGFloat) {
            guard self.dark != dark || self.amount != amount else { return }
            view.effect = nil
            let effect = UIBlurEffect(style: dark ? .dark : .light)
            let next = UIViewPropertyAnimator(duration: 1, curve: .linear) { view.effect = effect }
            // Finish at the chosen intensity so no active animator keeps the
            // interface waiting for an animation that is only a static backdrop.
            next.fractionComplete = amount
            next.stopAnimation(false)
            next.finishAnimation(at: .current)
            self.dark = dark
            self.amount = amount
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        context.coordinator.update(view, dark: dark, amount: amount)
        return view
    }
    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        context.coordinator.update(view, dark: dark, amount: amount)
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
