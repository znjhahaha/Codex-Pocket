import SwiftUI
import UIKit

/// Same positions (in items), springs, end resistance and throw as Android PSlide.
final class PocketSlideState: NSObject, ObservableObject {
    @Published private(set) var start: Double
    @Published private(set) var end: Double
    @Published private(set) var held = false
    @Published private(set) var shown: Int
    private var leftVelocity = 0.0, rightVelocity = 0.0
    private var target = 0.5, grip = 0.0
    private var leftStiffness = 300.0, rightStiffness = 640.0
    private var link: CADisplayLink?
    private var lastTime = 0.0
    private let haptic: Bool
    init(_ selected: Int, haptic: Bool = true) { start = Double(selected); end = Double(selected + 1); shown = selected; target = Double(selected) + 0.5; self.haptic = haptic }
    deinit { link?.invalidate() }
    func settle(_ selected: Int, animated: Bool) {
        held = false; shown = selected; aim(Double(selected) + 0.5, animated: animated)
    }
    func grab(at finger: Double, count: Int, animated: Bool) {
        held = true
        grip = (start...max(start, end)).contains(finger) ? (start + end) / 2 - finger : 0
        carry(at: finger, count: count, animated: animated)
    }
    func carry(at finger: Double, count: Int, animated: Bool) {
        let wanted = finger + grip, low = 0.5, high = Double(count) - 0.5
        let centre = wanted < low ? low - resistance(low - wanted) : wanted > high ? high + resistance(wanted - high) : wanted
        let next = min(count - 1, max(0, Int(floor(centre))))
        if next != shown { shown = next; if haptic { UISelectionFeedbackGenerator().selectionChanged() } }
        aim(centre, animated: animated)
    }
    func landing(velocity: Double, count: Int) -> Int { min(count - 1, max(0, Int(floor(target + velocity * 0.1)))) }
    func stop() { link?.invalidate(); link = nil; lastTime = 0 }
    private func resistance(_ over: Double) -> Double { 0.32 * (1 - 1 / (over / 0.32 + 1)) }
    private func aim(_ centre: Double, animated: Bool) {
        let forward = centre >= (start + end) / 2
        target = centre
        leftStiffness = held ? (forward ? 1100 : 3200) : (forward ? 300 : 640)
        rightStiffness = held ? (forward ? 3200 : 1100) : (forward ? 640 : 300)
        if !animated { stop(); start = centre - 0.5; end = centre + 0.5; leftVelocity = 0; rightVelocity = 0; return }
        if link == nil {
            let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
            self.link = link; link.add(to: .main, forMode: .common)
        }
    }
    @objc private func frame(_ link: CADisplayLink) {
        let dt = min(1.0 / 30, lastTime == 0 ? link.duration : link.timestamp - lastTime); lastTime = link.timestamp
        let left = step(start, velocity: leftVelocity, target: target - 0.5, stiffness: leftStiffness, dt: dt)
        let right = step(end, velocity: rightVelocity, target: target + 0.5, stiffness: rightStiffness, dt: dt)
        start = left.0; leftVelocity = left.1; end = right.0; rightVelocity = right.1
        if abs(start - target + 0.5) + abs(end - target - 0.5) < 0.0003 && abs(leftVelocity) + abs(rightVelocity) < 0.003 {
            start = target - 0.5; end = target + 0.5; stop()
        }
    }
    private func step(_ value: Double, velocity: Double, target: Double, stiffness: Double, dt: Double) -> (Double, Double) {
        let omega = sqrt(stiffness), damping = held ? 1.0 : 0.85, x = value - target
        let decay = exp(-damping * omega * dt)
        if damping == 1 {
            let b = velocity + omega * x
            return (target + (x + b * dt) * decay, (velocity - omega * b * dt) * decay)
        }
        let w = omega * sqrt(1 - damping * damping), a = damping * omega, b = (velocity + a * x) / w
        let c = cos(w * dt), s = sin(w * dt)
        return (target + decay * (x * c + b * s), decay * ((b * w - a * x) * c - (x * w + a * b) * s))
    }
}

struct PocketSlideRow<Label: View>: View {
    @Binding var selection: Int
    let count: Int
    var height: CGFloat = 48
    var radius: CGFloat = 24
    var lift: CGFloat = -0.05
    var tint: Color = PColor.accentSoft
    var inset: CGFloat = 0
    var identifiers: [String] = []
    var haptic = true
    @ViewBuilder let label: (Int, Bool) -> Label
    @StateObject private var slide: PocketSlideState
    @Environment(\.layoutDirection) private var direction
    private var motion = PocketMotionPolicy()
    init(selection: Binding<Int>, count: Int, height: CGFloat = 48, radius: CGFloat = 24, lift: CGFloat = -0.05, tint: Color = PColor.accentSoft, inset: CGFloat = 0, identifiers: [String] = [], haptic: Bool = true, @ViewBuilder label: @escaping (Int, Bool) -> Label) {
        _selection = selection; self.count = count; self.height = height; self.radius = radius; self.lift = lift; self.tint = tint; self.label = label
        _slide = StateObject(wrappedValue: PocketSlideState(selection.wrappedValue, haptic: haptic))
        self.identifiers = identifiers; self.inset = inset; self.haptic = haptic
    }
    var body: some View {
        GeometryReader { geometry in
            let cell = geometry.size.width / CGFloat(max(1, count))
            let left = min(Double(count), max(0, slide.start)), right = min(Double(count), max(left, slide.end))
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: radius, style: .circular).fill(tint)
                    .frame(width: max(0, cell * (right - left) - inset * 2), height: max(0, geometry.size.height - inset * 2))
                    .scaleEffect(slide.held && motion.allowed ? 1 + lift : 1)
                    .offset(x: cell * (direction == .rightToLeft ? Double(count) - right : left) + inset)
                    .animation(motion.animation(slide.held ? PocketMotion.press : PocketMotion.release), value: slide.held)
                    .allowsHitTesting(false).accessibilityHidden(true)
                HStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { index in
                        Button { if selection != index && haptic { UISelectionFeedbackGenerator().selectionChanged() }; selection = index } label: {
                            label(index, slide.held ? slide.shown == index : selection == index)
                                .frame(maxWidth: .infinity).frame(height: height).contentShape(RoundedRectangle(cornerRadius: radius))
                        }.buttonStyle(.plain).accessibilityAddTraits(selection == index ? [.isSelected] : [])
                            .accessibilityIdentifier(identifiers.indices.contains(index) ? identifiers[index] : "pocket-segment-\(index)")
                    }
                }
            }
            // Once the pill is being carried, the button where the touch began
            // must not also activate on release and restore the old selection.
            .highPriorityGesture(DragGesture(minimumDistance: 6).onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) || slide.held else { return }
                let x = direction == .rightToLeft ? geometry.size.width - value.location.x : value.location.x
                if !slide.held { slide.grab(at: Double((direction == .rightToLeft ? geometry.size.width - value.startLocation.x : value.startLocation.x) / cell), count: count, animated: motion.allowed) }
                slide.carry(at: Double(x / cell), count: count, animated: motion.allowed)
            }.onEnded { value in
                guard slide.held else { return }
                let next = slide.landing(velocity: Double(value.velocity.width / cell) * (direction == .rightToLeft ? -1 : 1), count: count)
                selection = next; slide.settle(next, animated: motion.allowed)
            })
        }.frame(height: height)
            .onChange(of: selection) { _, next in if !slide.held { slide.settle(next, animated: motion.allowed) } }
            .onChange(of: motion.allowed) { _, allowed in slide.settle(selection, animated: allowed) }
            .onDisappear { slide.stop() }
    }
}

struct PocketSegments: View {
    let labels: [String]
    @Binding var selection: Int
    var haptic = true
    var body: some View {
        PocketSlideRow(selection: $selection, count: labels.count, haptic: haptic) { index, selected in
            Text(labels[index]).pocketText(PType.labelSmall).foregroundStyle(selected ? PColor.onAccentSoft : PColor.inkMuted)
        }.padding(5).background(PColor.fill, in: RoundedRectangle(cornerRadius: 28))
            .accessibilityElement(children: .contain)
    }
}
