import SwiftUI
import UIKit

/// Source locations are live UI geometry; no destinations or data are owned here.
@MainActor final class PocketMorphSources {
    static let shared = PocketMorphSources()
    struct Source { weak var view: UIView?; let radius: CGFloat; let picture: Bool }
    var entries: [String: Source] = [:]
    var pending: (String, Date)?
    func selected(_ key: String) { pending = (key, .now) }
    func take() -> String? {
        defer { pending = nil }
        guard let (key, date) = pending, Date.now.timeIntervalSince(date) < 10 else { return nil }
        return key
    }
}

private struct PocketMorphAnchor: UIViewRepresentable {
    let key: String
    let radius: CGFloat
    let picture: Bool
    final class Anchor: UIView { var key = ""; deinit { } }
    func makeUIView(context: Context) -> Anchor {
        let view = Anchor(); view.key = key; view.isUserInteractionEnabled = false; view.accessibilityElementsHidden = true
        return view
    }
    func updateUIView(_ view: Anchor, context: Context) {
        if view.key != key { PocketMorphSources.shared.entries.removeValue(forKey: view.key); view.key = key }
        PocketMorphSources.shared.entries[key] = .init(view: view, radius: radius, picture: picture)
    }
    static func dismantleUIView(_ view: Anchor, coordinator: ()) {
        if PocketMorphSources.shared.entries[view.key]?.view === view { PocketMorphSources.shared.entries.removeValue(forKey: view.key) }
    }
}

extension View {
    func pocketMorphSource(_ key: String, radius: CGFloat = 16, picture: Bool = true) -> some View {
        background(PocketMorphAnchor(key: key, radius: radius, picture: picture))
            .simultaneousGesture(TapGesture().onEnded { PocketMorphSources.shared.selected(key) })
    }
    func pocketTransitions() -> some View { background(PocketTransitionBridge().allowsHitTesting(false)) }
}

/// UIKit owns the navigation stack, focus and dismissal. Pocket supplies exactly
/// the source/slide geometry and spring used by Android PStage, including edge-back.
struct PocketTransitionBridge: UIViewControllerRepresentable {
    private var motion = PocketMotionPolicy()
    @Environment(\.pocketSheetContext) private var sheet
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.motion = motion.allowed; controller.sheet = sheet; controller.install() }
    final class Controller: UIViewController {
        var motion = true
        var coordinator: PocketNavigationMotion?
        var sheet: PocketSheetContext?
        override func loadView() { view = UIView(); view.isUserInteractionEnabled = false }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); install() }
        override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); install() }
        func install() {
            guard let navigation = navigationController else { return }
            if let sheet, sheet.depth != navigation.viewControllers.count {
                DispatchQueue.main.async { sheet.depth = navigation.viewControllers.count }
            }
            if let existing = navigation.delegate as? PocketNavigationMotion { existing.allowed = motion; return }
            if coordinator == nil { coordinator = PocketNavigationMotion(navigation: navigation) }
            coordinator?.allowed = motion; coordinator?.install()
        }
    }
}

@MainActor final class PocketNavigationMotion: NSObject, UINavigationControllerDelegate, UIGestureRecognizerDelegate {
    weak var navigation: UINavigationController?
    weak var original: UINavigationControllerDelegate?
    var allowed = true
    private var edge: UIScreenEdgePanGestureRecognizer?
    private var interactive: UIPercentDrivenInteractiveTransition?
    private var opened: [ObjectIdentifier: String] = [:]
    init(navigation: UINavigationController) { self.navigation = navigation; original = navigation.delegate; super.init() }
    func install() {
        guard let navigation else { return }
        if navigation.delegate !== self { original = navigation.delegate; navigation.delegate = self }
        navigation.interactivePopGestureRecognizer?.isEnabled = false
        if edge == nil {
            let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(back(_:)))
            edge.edges = .left; edge.delegate = self; navigation.view.addGestureRecognizer(edge); self.edge = edge
        }
    }
    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) {
        original?.navigationController?(navigationController, willShow: viewController, animated: animated)
    }
    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        original?.navigationController?(navigationController, didShow: viewController, animated: animated)
        let alive = Set(navigationController.viewControllers.map(ObjectIdentifier.init))
        opened = opened.filter { alive.contains($0.key) }; install()
    }
    func navigationController(_ navigationController: UINavigationController, animationControllerFor operation: UINavigationController.Operation, from fromVC: UIViewController, to toVC: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        let key: String?
        if operation == .push { key = PocketMorphSources.shared.take(); if let key { opened[ObjectIdentifier(toVC)] = key } }
        else { key = opened[ObjectIdentifier(fromVC)] }
        return PocketPageAnimator(push: operation == .push, source: key, allowed: allowed)
    }
    func navigationController(_ navigationController: UINavigationController, interactionControllerFor animationController: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? { interactive }
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let navigation else { return false }
        return navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil
    }
    @objc private func back(_ gesture: UIScreenEdgePanGestureRecognizer) {
        guard let navigation else { return }
        let width = max(1, navigation.view.bounds.width)
        let raw = min(1, max(0, gesture.translation(in: navigation.view).x / width))
        let morph = navigation.topViewController.flatMap { opened[ObjectIdentifier($0)] } != nil
        switch gesture.state {
        case .began:
            interactive = UIPercentDrivenInteractiveTransition(); interactive?.completionCurve = .easeOut
            navigation.popViewController(animated: true)
        case .changed: interactive?.update(raw * (morph ? 0.3 : 0.86))
        case .ended:
            if raw > 0.32 || gesture.velocity(in: navigation.view).x > 650 { interactive?.finish() } else { interactive?.cancel() }
            interactive = nil
        case .cancelled, .failed: interactive?.cancel(); interactive = nil
        default: break
        }
    }
}

private final class PocketPageAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    let push: Bool
    let source: String?
    let allowed: Bool
    private var cached: UIViewPropertyAnimator?
    init(push: Bool, source: String?, allowed: Bool) { self.push = push; self.source = source; self.allowed = allowed }
    func transitionDuration(using context: UIViewControllerContextTransitioning?) -> TimeInterval { allowed ? (source == nil ? 0.44 : 0.46) : 0 }
    func animateTransition(using context: UIViewControllerContextTransitioning) { interruptibleAnimator(using: context).startAnimation() }
    func interruptibleAnimator(using context: UIViewControllerContextTransitioning) -> UIViewImplicitlyAnimating {
        if let cached { return cached }
        guard let from = context.view(forKey: .from), let to = context.view(forKey: .to), let target = context.viewController(forKey: .to) else { return UIViewPropertyAnimator() }
        let container = context.containerView, full = context.finalFrame(for: target)
        to.frame = full
        if push { container.addSubview(to) } else { container.insertSubview(to, belowSubview: from) }
        to.layoutIfNeeded()
        let sourceView = source.flatMap { PocketMorphSources.shared.entries[$0] }
        let rect = sourceView?.view.map { $0.convert($0.bounds, to: container) }
        let morph = allowed && rect.map { $0.width > 1 && $0.height > 1 && $0.intersects(container.bounds) } == true
        let upper = push ? to : from, lower = push ? from : to
        let dim = UIView(frame: lower.bounds); dim.backgroundColor = .black; dim.isUserInteractionEnabled = false
        lower.addSubview(dim); dim.alpha = push ? 0 : 0.14
        let wrapper = UIView(frame: full); wrapper.backgroundColor = .clear
        var picture: UIView?
        if morph, let rect {
            if push, sourceView?.picture == true { picture = lower.resizableSnapshotView(from: lower.convert(rect, from: container), afterScreenUpdates: false, withCapInsets: .zero) }
            else if !push, sourceView?.picture == true { picture = lower.resizableSnapshotView(from: lower.convert(rect, from: container), afterScreenUpdates: true, withCapInsets: .zero) }
            container.addSubview(wrapper); wrapper.clipsToBounds = true
            upper.removeFromSuperview(); wrapper.addSubview(upper); upper.frame = CGRect(origin: .zero, size: full.size)
            upper.layer.anchorPoint = .zero; upper.layer.position = .zero
            if let picture { wrapper.addSubview(picture); picture.frame = CGRect(origin: .zero, size: rect.size); picture.alpha = push ? 1 : 0 }
            if push {
                wrapper.frame = rect; wrapper.layer.cornerRadius = sourceView?.radius ?? 16
                upper.transform = CGAffineTransform(scaleX: rect.width / full.width, y: rect.width / full.width); upper.alpha = 0
            } else { lower.transform = CGAffineTransform(scaleX: 0.95, y: 0.95) }
        } else {
            if push { to.transform = CGAffineTransform(translationX: full.width, y: 0) }
            else { to.transform = CGAffineTransform(translationX: -full.width * 0.28, y: 0) }
        }
        let response = morph ? 0.46 : 0.44, omega = 2 * Double.pi / response
        let spring = UISpringTimingParameters(mass: 1, stiffness: omega * omega, damping: 2 * (morph ? 0.86 : 1) * omega, initialVelocity: .zero)
        let animator = UIViewPropertyAnimator(duration: allowed ? response : 0, timingParameters: spring)
        animator.addAnimations {
            dim.alpha = self.push ? 0.14 : 0
            if morph, let rect {
                wrapper.frame = self.push ? full : rect
                wrapper.layer.cornerRadius = self.push ? 0 : sourceView?.radius ?? 16
                upper.transform = self.push ? .identity : CGAffineTransform(scaleX: rect.width / full.width, y: rect.width / full.width)
                lower.transform = self.push ? CGAffineTransform(scaleX: 0.95, y: 0.95) : .identity
                upper.alpha = self.push ? 1 : 0; picture?.alpha = self.push ? 0 : 1
            } else {
                from.transform = CGAffineTransform(translationX: self.push ? -full.width * 0.28 : full.width, y: 0); to.transform = .identity
            }
        }
        animator.addCompletion { _ in
            let cancelled = context.transitionWasCancelled
            if morph {
                upper.removeFromSuperview(); upper.layer.anchorPoint = CGPoint(x: 0.5, y: 0.5); upper.transform = .identity; upper.alpha = 1; upper.frame = full
                if self.push { container.addSubview(upper) } else { container.addSubview(from) }
                wrapper.removeFromSuperview()
            }
            from.transform = .identity; to.transform = .identity; dim.removeFromSuperview()
            context.completeTransition(!cancelled); self.cached = nil
        }
        cached = animator; return animator
    }
}
