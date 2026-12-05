import SwiftUI

/// Android PStage's short sibling travel; each visited page retains its own state.
struct PocketSiblingPage<Content: View>: View {
    let index: Int
    let selected: Int
    @ViewBuilder let content: () -> Content
    @State private var visited = false
    @State private var alpha = 0.0
    @State private var shift: CGFloat = 0
    private var motion = PocketMotionPolicy()
    init(index: Int, selected: Int, @ViewBuilder content: @escaping () -> Content) {
        self.index = index; self.selected = selected; self.content = content
    }
    var body: some View {
        Group {
            if visited || selected == index {
                content().opacity(alpha).offset(x: shift)
                    .allowsHitTesting(selected == index).accessibilityHidden(selected != index)
                    .zIndex(selected == index ? 1 : 0)
            }
        }.onChange(of: selected, initial: true) { old, new in
            guard old != new else { if new == index { visited = true; alpha = 1; shift = 0 }; return }
            let direction: CGFloat = new > old ? 1 : -1
            if new == index {
                visited = true
                var instant = Transaction(); instant.disablesAnimations = true
                withTransaction(instant) { shift = motion.allowed ? 26 * direction : 0; alpha = motion.allowed ? 0 : 1 }
                DispatchQueue.main.async {
                    withAnimation(motion.animation(PocketMotion.page)) { shift = 0 }
                    withAnimation(motion.animation(PocketMotion.entrance)) { alpha = 1 }
                }
            } else if old == index {
                withAnimation(motion.animation(PocketMotion.page)) { shift = motion.allowed ? -18 * direction : 0 }
                withAnimation(motion.animation(PocketMotion.exit)) { alpha = 0 }
            }
        }
    }
}
