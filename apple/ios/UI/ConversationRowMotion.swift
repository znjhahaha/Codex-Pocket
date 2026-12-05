import SwiftUI

struct ConversationMotionAnimations {
    let across: Animation
    let rise: Animation
    let arrival: Animation
    // PSendFlight.kt / PocketEffects.kt parameters. The system spring and the
    // shared Pocket motion policy remain the only animation implementation.
    static let android = ConversationMotionAnimations(
        across: .spring(response: 0.4, dampingFraction: 1),
        rise: .spring(response: 0.5, dampingFraction: 0.76),
        arrival: .spring(response: 0.42, dampingFraction: 0.85))
}

private struct ConversationFlightKey: EnvironmentKey {
    static let defaultValue: CGRect? = nil
}
extension EnvironmentValues {
    var conversationFlight: CGRect? {
        get { self[ConversationFlightKey.self] }
        set { self[ConversationFlightKey.self] = newValue }
    }
}

/// The outer arrival transforms the row layer only. A user bubble with a send
/// origin takes its own route and leaves its accompanying controls behind.
struct ConversationRowMotion<Content: View>: View {
    let key: String
    let user: Bool
    let tail: Bool
    let state: ConversationMotionState
    let animations: ConversationMotionAnimations
    @ViewBuilder let content: Content
    @State private var began = false
    @State private var claim = ConversationArrival()
    @State private var progress: CGFloat = 1
    private var motion = PocketMotionPolicy()
    init(key: String, user: Bool, tail: Bool, state: ConversationMotionState, animations: ConversationMotionAnimations,
         @ViewBuilder content: () -> Content) {
        self.key = key; self.user = user; self.tail = tail; self.state = state; self.animations = animations
        self.content = content()
    }
    var body: some View {
        content.environment(\.conversationFlight, claim.origin)
            .modifier(ConversationArrivalDrawing(progress: progress, user: user))
            .onAppear {
                guard !began else { return }; began = true
                claim = state.take(key, user: user, tail: tail)
                if claim.fresh { progress = 0 }
            }
            .task(id: claim) {
                guard claim.fresh else { return }
                withAnimation(motion.animation(animations.arrival)) { progress = 1 }
            }
    }
}

private struct ConversationArrivalDrawing: AnimatableModifier {
    var progress: CGFloat
    let user: Bool
    var animatableData: CGFloat { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        content.opacity(Double(min(1, max(0, progress * 1.4))))
            .scaleEffect(0.96 + 0.04 * progress, anchor: user ? .bottomTrailing : .bottomLeading)
            .offset(y: 12 * (1 - progress))
    }
}

struct ConversationSendLanding: ViewModifier {
    @Environment(\.conversationFlight) private var origin
    let animations: ConversationMotionAnimations
    @State private var across: CGFloat = 0
    @State private var rise: CGFloat = 0
    private var motion = PocketMotionPolicy()
    init(animations: ConversationMotionAnimations) { self.animations = animations }
    func body(content: Content) -> some View {
        content.modifier(ConversationFlightDrawing(origin: motion.allowed ? origin : nil, across: across, rise: rise))
            .task(id: origin) {
                guard origin != nil else { return }
                withAnimation(motion.animation(animations.across)) { across = 1 }
                withAnimation(motion.animation(animations.rise)) { rise = 1 }
            }
    }
}

struct ConversationFlightPose: Equatable {
    let x: CGFloat
    let y: CGFloat
    let alpha: CGFloat
    let scale: CGFloat
    init(origin: CGRect, target: CGRect, across: CGFloat, rise: CGFloat) {
        x = (origin.minX - target.minX - 16) * (1 - across)
        y = (origin.minY - target.minY - 11) * (1 - rise)
        alpha = min(1, max(0, rise * 8))
        scale = 1 + 0.03 * (1 - min(1, max(0, across)))
    }
}

private struct ConversationFlightDrawing: AnimatableModifier {
    let origin: CGRect?
    var across: CGFloat
    var rise: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(across, rise) }
        set { across = newValue.first; rise = newValue.second }
    }
    func body(content: Content) -> some View {
        // visualEffect's proxy is the layout target, before this layer moves.
        // It continues to follow the target while history scrolls underneath.
        content.visualEffect { view, geometry in
            let target = geometry.frame(in: .global)
            let pose = ConversationFlightPose(origin: origin ?? target, target: target,
                                              across: origin == nil ? 1 : across, rise: origin == nil ? 1 : rise)
            return view.opacity(Double(pose.alpha)).scaleEffect(pose.scale, anchor: .topLeading).offset(x: pose.x, y: pose.y)
        }
    }
}

struct ConversationSendTrail: ViewModifier {
    @Environment(\.conversationFlight) private var origin
    @State private var shown = false
    private var motion = PocketMotionPolicy()
    init() {}
    func body(content: Content) -> some View {
        content.opacity(origin == nil || shown || !motion.allowed ? 1 : 0)
            .task(id: origin) {
                guard origin != nil else { return }
                do {
                    try await Task.sleep(for: .milliseconds(260)); try Task.checkCancellation()
                    withAnimation(motion.animation(PocketMotion.entrance)) { shown = true }
                } catch { }
            }
    }
}
