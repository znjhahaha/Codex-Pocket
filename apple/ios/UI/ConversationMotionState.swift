import SwiftUI
import UIKit

/// Identity bookkeeping from PSendFlight/PArrivals. One arming carries one
/// observed user row; a receipt never creates a synthetic transcript message.
struct ConversationArrivalLedger {
    private var seenFlight = Set<String>()
    private var seenArrival = Set<String>()
    private var origin: CGRect?
    private var armedAt: TimeInterval = 0
    var arrivalsAt: TimeInterval?

    mutating func seed(_ keys: [String]) { seenFlight.formUnion(keys); seenArrival.formUnion(keys) }
    mutating func arm(source: CGRect?, present: [String], now: TimeInterval, motion: Bool) {
        seenFlight.formUnion(present)
        origin = motion ? source : nil; armedAt = now
    }
    mutating func take(_ key: String, user: Bool, tail: Bool, now: TimeInterval, motion: Bool) -> ConversationArrival {
        let newFlight = seenFlight.insert(key).inserted
        let newArrival = seenArrival.insert(key).inserted
        if now - armedAt >= 8 || !motion { origin = nil }
        if newFlight, user, tail, let from = origin {
            origin = nil; return ConversationArrival(origin: from, fresh: false)
        }
        return ConversationArrival(origin: nil, fresh: motion && tail && newArrival && arrivalsAt.map { now >= $0 } == true)
    }
}

struct ConversationArrival: Equatable {
    var origin: CGRect?
    var fresh = false
}

struct ConversationViewport: Equatable {
    var height: CGFloat
    var offset: CGFloat
    var viewport: CGFloat
    var bottomInset: CGFloat
    var bottom: CGFloat { max(0, height + bottomInset - viewport) }
    func needsFollow(after previous: Self) -> Bool {
        // A scroll-offset notification is the result of scrolling, not another
        // request to scroll. Follow only when the measured content/viewport changes.
        (height != previous.height || viewport != previous.viewport || bottomInset != previous.bottomInset) &&
            abs(offset - bottom) > 1
    }
}

struct ConversationSettleGate {
    private var began: TimeInterval?
    private var previous: ConversationViewport?
    private var still = 0
    mutating func frame(_ value: ConversationViewport?, now: TimeInterval, resting: Bool) -> Bool {
        guard let value else { return false }
        if began == nil { began = now }
        still = resting && value == previous ? still + 1 : 0
        previous = value
        return still >= 2 || now - (began ?? now) >= 0.9
    }
}

/// The navigation controller owns page movement. This state only waits for its
/// real appearance, then watches display frames until the transcript is placed.
@MainActor final class ConversationMotionState: ObservableObject {
    @Published private(set) var landed = false
    @Published private(set) var settled = false
    var source: CGRect?
    var viewport: ConversationViewport?
    var following = true
    var scrolling = false
    var placed = false
    var motionAllowed = true
    private var ledger = ConversationArrivalLedger()
    private var gate = ConversationSettleGate()
    private var seeded = false

    func appeared() {
        if !landed { landed = true; ledger.arrivalsAt = ProcessInfo.processInfo.systemUptime + 0.32 }
    }
    func prepare(_ keys: [String]) {
        if !seeded, !keys.isEmpty { ledger.seed(keys); seeded = true }
    }
    func arm(_ keys: [String]) {
        seeded = true
        ledger.arm(source: source, present: keys, now: ProcessInfo.processInfo.systemUptime, motion: motionAllowed)
    }
    func take(_ key: String, user: Bool, tail: Bool) -> ConversationArrival {
        ledger.take(key, user: user, tail: tail, now: ProcessInfo.processInfo.systemUptime, motion: motionAllowed)
    }
    func frame() {
        guard landed, placed, !settled else { return }
        let atEnd = viewport.map { $0.offset >= $0.bottom - 1 } ?? false
        if gate.frame(viewport, now: ProcessInfo.processInfo.systemUptime, resting: !scrolling && (!following || atEnd)) {
            withAnimation(motionAllowed ? PocketMotion.entrance : nil) { settled = true }
        }
    }
}

struct ConversationAppearance: UIViewControllerRepresentable {
    let state: ConversationMotionState
    func makeUIViewController(context: Context) -> Controller { Controller(state: state) }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.state = state }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.stop() }
    final class Controller: UIViewController {
        var state: ConversationMotionState
        private var clock: CADisplayLink?
        init(state: ConversationMotionState) { self.state = state; super.init(nibName: nil, bundle: nil) }
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
        override func loadView() { view = UIView(); view.isUserInteractionEnabled = false }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            // Appearance is delivered after the containing navigation transition.
            state.appeared()
            if !state.settled, clock == nil {
                clock = CADisplayLink(target: self, selector: #selector(tick))
                clock?.add(to: .main, forMode: .common)
            }
        }
        override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); stop() }
        @objc private func tick() { state.frame(); if state.settled { stop() } }
        func stop() { clock?.invalidate(); clock = nil }
    }
}
