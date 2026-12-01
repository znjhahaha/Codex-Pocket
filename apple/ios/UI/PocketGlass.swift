import SwiftUI

/// Glass belongs to floating controls. Content surfaces keep Pocket's opaque palette.
private struct PocketGlass<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased || PocketAccessibilityFixture.reducedEffects {
            content.background(PColor.surface, in: shape)
                .overlay(shape.stroke(PColor.line, lineWidth: 1))
        } else if #available(iOS 26.0, *) {
            if interactive { content.glassEffect(.regular.interactive(), in: shape) }
            else { content.glassEffect(.regular, in: shape) }
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay(shape.stroke(PColor.line.opacity(0.6), lineWidth: 0.5))
        }
    }
}

extension View {
    func pocketGlass<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        modifier(PocketGlass(shape: shape, interactive: interactive))
    }

    func pocketFloatingBar() -> some View {
        pocketGlass(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .padding(.horizontal, 12).padding(.vertical, 8)
    }
}
