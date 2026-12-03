import SwiftUI

/// PocketTutorialScenes.kt's 280 × 200 drawing space, adapted to iPhone controls.
/// A disabled motion policy holds each scene at its completed picture.
struct PocketTourScene: View {
    let chapter: PocketTourChapter
    let active: Bool
    private var motion = PocketMotionPolicy()
    @State private var started = Date()

    init(chapter: PocketTourChapter, active: Bool) {
        self.chapter = chapter
        self.active = active
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !active || !motion.allowed)) { clock in
            let period = chapter == .welcome ? 6.4 : 5.8
            let t = active && motion.allowed ? max(0, clock.date.timeIntervalSince(started)).truncatingRemainder(dividingBy: period) / period : 1
            ZStack {
                Canvas { context, size in
                    var scaled = context
                    scaled.scaleBy(x: size.width / 280, y: size.height / 200)
                    TutorialDrawing(context: scaled, t: t).draw(chapter)
                }
                if chapter == .welcome {
                    GeometryReader { geometry in
                        PocketMark(size: min(geometry.size.width, geometry.size.height) * 0.5)
                            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                    }
                }
            }
        }.aspectRatio(1.4, contentMode: .fit)
            .onChange(of: active, initial: true) { _, visible in if visible { started = Date() } }
    }
}

private struct TutorialDrawing {
    let context: GraphicsContext
    let t: Double
    private func window(_ a: Double, _ b: Double) -> Double { min(1, max(0, (t - a) / (b - a))) }
    private func kept(_ a: Double, _ b: Double) -> Double { max(window(a, b), 1 - window(0, 0.05)) }
    private func ease(_ p: Double) -> Double { 1 - pow(1 - p, 3) }
    private func pulse(_ p: Double) -> Double { sin(.pi * min(1, max(0, p))) }
    private func mix(_ a: Double, _ b: Double, _ p: Double) -> Double { a + (b - a) * p }
    private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, _ color: Color, _ alpha: Double = 1) {
        guard w > 0, h > 0, alpha > 0 else { return }
        context.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r), with: .color(color.opacity(min(1, alpha))))
    }
    private func ring(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, _ color: Color, _ alpha: Double = 1) {
        context.stroke(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r), with: .color(color.opacity(min(1, max(0, alpha)))), lineWidth: 1.2)
    }
    private func card(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double = 12, _ alpha: Double = 1) {
        box(x, y, w, h, r, PColor.surface, alpha); ring(x, y, w, h, r, PColor.line, alpha)
    }
    private func bar(_ x: Double, _ y: Double, _ w: Double, _ color: Color = PColor.fillStrongest, _ h: Double = 6, _ alpha: Double = 1) {
        box(x, y, w, h, h / 2, color, alpha)
    }
    private func dot(_ x: Double, _ y: Double, _ r: Double, _ color: Color, _ alpha: Double = 1) {
        guard r > 0 else { return }
        context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(color.opacity(min(1, max(0, alpha)))))
    }
    private func line(_ x: Double, _ y: Double, _ x2: Double, _ y2: Double, _ color: Color = PColor.line, _ alpha: Double = 1) {
        var path = Path(); path.move(to: CGPoint(x: x, y: y)); path.addLine(to: CGPoint(x: x2, y: y2))
        context.stroke(path, with: .color(color.opacity(min(1, max(0, alpha)))), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
    }
    private func arc(_ x: Double, _ y: Double, _ r: Double, _ start: Double, _ sweep: Double, _ color: Color, _ width: Double) {
        var path = Path(); path.addArc(center: CGPoint(x: x, y: y), radius: r, startAngle: .degrees(start), endAngle: .degrees(start + sweep), clockwise: false)
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
    }
    private func icon(_ name: String, _ x: Double, _ y: Double, _ size: Double, _ color: Color = PColor.muted, _ alpha: Double = 1) {
        var image = context.resolve(Image(pocket: name))
        image.shading = .color(color.opacity(min(1, max(0, alpha))))
        context.draw(image, in: CGRect(x: x, y: y, width: size, height: size))
    }
    private func done(_ x: Double, _ y: Double, _ r: Double, _ shown: Double) {
        let size = r * (0.4 + 0.6 * ease(shown)) * (1 + 0.14 * pulse(shown))
        dot(x, y, size, PColor.positive, shown * 3)
        icon("checkmark", x - size * 0.62, y - size * 0.62, size * 1.24, PColor.background, shown * 2)
    }
    private func finger(_ x: Double, _ y: Double, _ shown: Double, _ press: Double = 0) {
        dot(x, y, 11 - 2.5 * press, PColor.ink, 0.16 * shown)
        dot(x, y, 6 - 1.5 * press, PColor.ink, 0.34 * shown)
    }
    func draw(_ chapter: PocketTourChapter) {
        switch chapter {
        case .welcome: welcome()
        case .pair: pair()
        case .locations: locations()
        case .home: home()
        case .send: send()
        case .process: process()
        case .approve: approve()
        case .edit: edit()
        case .assistant: assistant()
        case .usage: usage()
        }
    }
    private func welcome() {
        let spots: [(Double, Double, String)] = [(26, 26, "terminal"), (218, 20, "desktopcomputer"), (30, 138, "iphone"), (216, 142, "sparkles")]
        for (index, spot) in spots.enumerated() {
            let dy = 4.5 * sin(2 * .pi * (t + Double(index) * 0.25)), dx = 2 * sin(2 * .pi * (t + Double(index) * 0.4))
            line(spot.0 + 18 + dx, spot.1 + 18 + dy, 140, 100, PColor.line, 0.7)
            card(spot.0 + dx, spot.1 + dy, 36, 36, 12)
            icon(spot.2, spot.0 + dx + 8, spot.1 + dy + 8, 20)
        }
    }
    private func pair() {
        card(22, 36, 124, 88, 10); box(10, 128, 148, 8, 4, PColor.fillStrongest)
        let cells = [0b11101, 0b10011, 0b01110, 0b11001, 0b10111]
        for row in 0..<5 { for col in 0..<5 where (cells[row] >> col) & 1 == 1 {
            box(57 + Double(col) * 11, 52 + Double(row) * 11, 9, 9, 2, PColor.ink, 0.86)
        } }
        card(190, 26, 66, 132, 15); bar(214, 34, 18, PColor.fillStrongest, 4)
        let reading = window(0.06, 0.44)
        icon("qrcode.viewfinder", 203, 70, 40, PColor.accent)
        line(52, 50 + 58 * reading, 116, 50 + 58 * reading, PColor.accent, pulse(reading))
        for step in 0..<6 { dot(152 + Double(step) * 6.4, 82 + Double(step) * 2.4, 1.7, PColor.accent, kept(0.44, 0.68) * 6 - Double(step)) }
        done(170, 60, 12, kept(0.66, 0.8))
    }
    private func locations() {
        let at = window(0.2, 0.4) - window(0.7, 0.9)
        for index in 0..<2 { card(40, 44 + Double(index) * 62, 200, 44, 14) }
        box(40, 44 + at * 62, 200, 44, 14, PColor.accentSoft); ring(40, 44 + at * 62, 200, 44, 14, PColor.accent, 0.5)
        for index in 0..<2 {
            let y = 44 + Double(index) * 62, near = max(0, 1 - abs(at - Double(index)))
            icon(["desktopcomputer", "terminal"][index], 54, y + 11, 22, near > 0.5 ? PColor.onAccentSoft : PColor.muted)
            bar(88, y + 13, index == 1 ? 64 : 78, near > 0.5 ? PColor.onAccentSoft : PColor.fillStrongest, 7)
            bar(88, y + 26, 44, PColor.fillStrongest, 5, 0.8); dot(222, y + 22, 4, PColor.positive, near)
        }
    }
    private func home() {
        card(80, 6, 120, 188, 18); bar(92, 18, 46, PColor.ink, 7, 0.85); dot(184, 21, 7, PColor.fillStrong)
        for row in 0..<4 {
            let y = 38 + Double(row) * 28
            dot(98, y + 11, 7, row == 1 ? PColor.accentSoft : PColor.fillStrong)
            bar(112, y + 5, row % 2 == 0 ? 58 : 70); bar(112, y + 15, 40, PColor.fillStrongest, 4, 0.7)
        }
        box(94, 162, 92, 24, 12, PColor.fill); box(97, 165, 28, 18, 9, PColor.accentSoft)
        for tab in 0..<3 { dot(111 + Double(tab) * 29, 174, 3.2, tab == 0 ? PColor.onAccentSoft : PColor.inkFaint) }
        let press = pulse(window(0.1, 0.28))
        box(86, 63, 108, 28, 9, PColor.accentSoft, press * 0.6)
        finger(160, 78, window(0.04, 0.1) * (1 - window(0.28, 0.34)), press)
        // A tap opens a full page. No row-to-page morph is implemented on iPhone.
        let page = ease(window(0.3, 0.42)) * (1 - ease(window(0.8, 0.94)))
        box(81, 7, 118, 186, 17, PColor.surface, page)
        icon("arrow.left", 91, 17, 14, PColor.ink, page)
        bar(111, 21, 52, PColor.ink, 7, 0.85 * page)
        box(121, 49, 66, 22, 11, PColor.fillStrong, page)
        for row in 0..<3 { bar(93, 85 + Double(row) * 13, 88 * (1 - Double(row) * 0.22), PColor.fillStrongest, 6, page) }
        box(91, 159, 98, 24, 12, PColor.fill, page)
    }
    private func send() {
        card(22, 150, 236, 38, 19); dot(42, 169, 9, PColor.fill); icon("plus", 34, 161, 16)
        let typed = window(0.05, 0.3), gone = window(0.32, 0.36)
        bar(60, 166, 112 * typed, PColor.ink, 6, 0.8 * (1 - gone) * window(0.05, 0.08))
        dot(238, 169, 12 * (1 - 0.14 * pulse(window(0.28, 0.38))), typed > 0.5 ? PColor.solid : PColor.fillStrong)
        icon("arrow.up", 229, 160, 18, PColor.onSolid)
        let sent = kept(0.34, 0.56)
        box(134, 26, 124, 28, 14, PColor.fillStrong, sent); bar(146, 37, 96, PColor.ink, 6, 0.8 * sent)
        let writing = window(0.58, 0.64) * (1 - window(0.72, 0.76))
        box(22, 70, 52, 26, 13, PColor.fillStrong, writing)
        for index in 0..<3 { dot(36 + Double(index) * 12, 83, 2.8, PColor.muted, writing) }
        for (index, width) in [170.0, 148, 96].enumerated() { bar(24, 72 + Double(index) * 14, width, PColor.fillStrongest, 6, kept(0.74 + Double(index) * 0.05, 0.82 + Double(index) * 0.05)) }
    }
    private func process() {
        for index in 0..<4 {
            let begin = 0.05 + Double(index) * 0.17, shown = kept(begin, begin + 0.05), y = 22 + Double(index) * 29
            icon(["terminal", "book", "magnifyingglass", "pencil"][index], 30, y, 20, PColor.muted, shown)
            bar(60, y + 4, 52, PColor.ink, 6, 0.7 * shown); bar(118, y + 4, 70 + Double(index % 2) * 14, PColor.fillStrongest, 6, shown)
            done(238, y + 10, 7, kept(begin + 0.15, begin + 0.22))
        }
        let expanded = kept(0.76, 0.9)
        box(28, 146, 224, 40, 12, PColor.sunken, expanded)
        bar(40, 157, 7, PColor.danger, 2, expanded); bar(58, 155, 112, PColor.danger, 6, 0.75 * expanded)
        icon("plus", 37, 166, 13, PColor.positive, expanded); bar(58, 169, 156, PColor.positive, 6, 0.75 * expanded)
    }
    private func approve() {
        card(36, 22, 208, 132, 18); icon("checkmark.shield", 50, 36, 24, PColor.warning)
        bar(84, 40, 96, PColor.ink, 7, 0.85); bar(84, 54, 60, PColor.fillStrongest, 5, 0.8)
        box(50, 72, 180, 30, 9, PColor.sunken); icon("chevron.right", 58, 79, 16); bar(80, 84, 110, PColor.muted, 5, 0.7)
        let settled = kept(0.52, 0.66)
        box(50, 114, 84, 28, 14, PColor.fillStrong, 1 - settled); bar(76, 125, 32, PColor.muted, 6, 1 - settled)
        box(146, 114, 84, 28, 14, PColor.solid, 1 - settled); bar(172, 125, 32, PColor.onSolid, 6, 1 - settled)
        done(140, 128, 13, kept(0.56, 0.72)); bar(160, 125, 44, PColor.positive, 6, 0.8 * settled)
        let reach = window(0.2, 0.4) * (1 - window(0.56, 0.66))
        finger(mix(236, 190, ease(window(0.2, 0.4))), mix(190, 130, ease(window(0.2, 0.4))), reach, pulse(window(0.4, 0.52)))
    }
    private func edit() {
        let editing = window(0.18, 0.3) * (1 - window(0.68, 0.78)), retyped = kept(0.34, 0.58)
        let width = mix(92, 124, retyped) - 46 * pulse(window(0.34, 0.58))
        let x = mix(mix(142, 110, retyped), 86, editing), w = mix(mix(114, 146, retyped), 170, editing)
        box(x, 24, w, 30, 15, editing > 0.5 ? PColor.surface : PColor.fillStrong); ring(x, 24, w, 30, 15, PColor.accent, editing)
        bar(x + 13, 36, width, PColor.ink, 6, 0.8)
        line(x + 16 + width, 32, x + 16 + width, 46, PColor.accent, editing * (0.5 + 0.5 * cos(30 * .pi * t)))
        let menu = window(0.08, 0.14) * (1 - window(0.18, 0.3))
        card(154, 60, 100, 32, 10, menu); icon("pencil", 166, 68, 16, PColor.ink, menu)
        bar(192, 73, 44, PColor.ink, 6, menu)
        box(116, 62, 54, 26, 13, PColor.fillStrong, editing); bar(131, 72, 24, PColor.ink, 6, editing)
        box(178, 62, 76, 26, 13, PColor.solid, editing); bar(190, 72, 52, PColor.onSolid, 6, editing)
        let old = t < 0.7 ? window(0, 0.05) * (1 - 0.64 * window(0.18, 0.3)) * (1 - window(0.62, 0.7)) : 0
        for (index, value) in [168.0, 140, 104].enumerated() { bar(24, 104 + Double(index) * 14, value, PColor.fillStrongest, 6, old) }
        for (index, value) in [150.0, 176, 120, 84].enumerated() {
            bar(24, 104 + Double(index) * 14, value, PColor.fillStrongest, 6, t < 0.7 ? 1 - window(0, 0.05) : window(0.8 + Double(index) * 0.04, 0.86 + Double(index) * 0.04))
        }
        finger(214, 40, window(0.01, 0.04) * (1 - window(0.1, 0.14)), window(0.04, 0.08))
        finger(204, 76, window(0.14, 0.18) * (1 - window(0.22, 0.28)), pulse(window(0.18, 0.24)))
        finger(216, 76, window(0.56, 0.62) * (1 - window(0.7, 0.76)), pulse(window(0.6, 0.7)))
    }
    private func assistant() {
        for index in 0..<3 {
            let out = kept(0.3 + Double(index) * 0.08, 0.5 + Double(index) * 0.08)
            let x = mix(104, 24 + Double(index) * 80, ease(out)), y = mix(60, 128, ease(out))
            line(140, 86, x + 36, y + 4, PColor.line, out); card(x, y, 72, 54, 13, out)
            icon(["checklist", "PendingActions", "book"][index], x + 10, y + 9, 18, PColor.muted, out)
            bar(x + 10, y + 34, 40, PColor.fillStrongest, 5, out); bar(x + 10, y + 43, 26, PColor.fillStrongest, 4, 0.7 * out)
            done(x + 58, y + 14, 7, kept(0.76 + Double(index) * 0.05, 0.84 + Double(index) * 0.05))
        }
        dot(140, 56, 34, PColor.accentSoft); arc(140, 56, 34, 360 * t - 90, 70, PColor.accent, 2)
        var face = context.resolve(Image("Pocket.AssistantHead")); face.shading = .color(PColor.onAccentSoft)
        context.draw(face, in: CGRect(x: 116, y: 32, width: 48, height: 48))
        line(135, 51.5, 135, 56.1, PColor.onAccentSoft); line(145, 51.5, 145, 56.1, PColor.onAccentSoft)
    }
    private func usage() {
        card(22, 18, 236, 72, 16)
        icon("desktopcomputer", 36, 28, 22); bar(70, 32, 88, PColor.ink, 6, 0.8)
        bar(70, 44, 52, PColor.fillStrongest, 4, 0.7); done(236, 39, 7, kept(0.08, 0.25))
        icon("terminal", 36, 60, 22); bar(70, 64, 66, PColor.ink, 6, 0.8)
        bar(70, 76, 44, PColor.fillStrongest, 4, 0.7)
        card(22, 102, 236, 40, 14); icon("moon", 34, 111, 22)
        let selected = kept(0.5, 0.7)
        box(76, 109, 166, 26, 13, PColor.fill)
        box(79, 112, 52, 20, 10, PColor.accentSoft, 1 - selected)
        box(187, 112, 52, 20, 10, PColor.accentSoft, selected)
        for index in 0..<3 { bar(91 + Double(index) * 54, 120, 28, PColor.ink, 4, 0.75) }
        finger(213, 122, window(0.36, 0.46) * (1 - window(0.64, 0.74)), pulse(window(0.46, 0.64)))
        card(22, 154, 236, 32, 12); icon("book", 36, 161, 18)
        bar(70, 166, 66, PColor.ink, 6, 0.8); icon("chevron.right", 230, 163, 14)
    }
}
