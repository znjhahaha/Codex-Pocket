import SwiftUI

private struct PocketIconPressedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var pocketIconPressed: Bool {
        get { self[PocketIconPressedKey.self] }
        set { self[PocketIconPressedKey.self] = newValue }
    }
}

/// Native vector drawing of Android IconGlyphs/ToolGlyphs. The source trajectories
/// are exported by scripts/apple/generate-motion.py; static artwork stays in the catalog.
struct PocketGlyph: View {
    let icon: String
    var size: CGFloat = 20
    var trigger: Int = 0
    var working = false
    @Environment(\.pocketIconPressed) private var pressed
    @State private var began: Date?
    private var motion = PocketMotionPolicy()

    init(icon: String, size: CGFloat = 20, trigger: Int = 0, working: Bool = false) {
        self.icon = icon; self.size = size; self.trigger = trigger; self.working = working
    }

    private var name: String { PocketSymbols.names[icon] ?? icon.replacingOccurrences(of: "Pocket.", with: "") }
    private var duration: Double {
        if !working { return PocketGlyphLibrary.shared.frames[name] == nil ? 0.44 : 0.62 }
        switch name { case "BookOpen", "Folder", "Edit": return 1.9; case "Sparkle", "Globe": return 1.8; default: return 1.6 }
    }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 120, paused: !motion.allowed || (!working && began == nil))) { clock in
            let elapsed = began.map { clock.date.timeIntervalSince($0) } ?? 1
            let progress = !motion.allowed ? 1 : working ? elapsed.truncatingRemainder(dividingBy: duration) / duration : min(1, max(0, elapsed / duration))
            let key = working && PocketGlyphLibrary.shared.frames["work." + name] != nil ? "work." + name : name
            Group {
                if progress < 1, PocketGlyphLibrary.shared.frames[key] != nil {
                    PocketGlyphFrame(name: key, progress: progress)
                } else {
                    Image(pocket: icon).resizable().scaledToFit()
                        .modifier(PocketIconFallback(name: name, progress: progress))
                }
            }.frame(width: size, height: size)
        }
        .accessibilityHidden(true)
        .onChange(of: trigger) { _, _ in play() }
        .onChange(of: pressed) { old, new in if old && !new { play() } }
        .onChange(of: working, initial: true) { _, active in if active && motion.allowed { began = .now } }
        .onChange(of: motion.allowed) { _, allowed in if !allowed { began = nil } }
        .task(id: began) {
            guard let began, !working else { return }
            try? await Task.sleep(for: .seconds(duration))
            if !Task.isCancelled, self.began == began { self.began = nil }
        }
    }
    private func play() {
        guard motion.allowed else { return }
        // Android's pulse continues its current pass when tapped again in flight.
        if began == nil || Date.now.timeIntervalSince(began!) >= duration { began = .now }
    }
}

/// A spring joins two poses without replacing the artwork with SF Symbols.
struct PocketToggleGlyph: View, Animatable {
    let name: String
    var progress: Double
    var size: CGFloat = 20
    var animatableData: Double { get { progress } set { progress = newValue } }
    var body: some View { PocketGlyphFrame(name: "toggle." + name, progress: min(1, max(0, progress))).frame(width: size, height: size).accessibilityHidden(true) }
}

private struct PocketIconFallback: ViewModifier {
    let name: String
    let progress: Double
    func body(content: Content) -> some View {
        let t = progress
        let lean = GlyphCurve.pulse(GlyphCurve.window(t, 0, 0.55)) - 0.28 * GlyphCurve.pulse(GlyphCurve.window(t, 0.5, 1))
        let horizontal: Double = name == "ArrowBack" ? -1 : ["ArrowForward", "ChevronRight", "SubdirectoryArrowRight"].contains(name) ? 1 : 0
        let vertical: Double = ["ArrowDownward", "ExpandMore"].contains(name) ? 1 : ["ArrowUpward", "ExpandLess"].contains(name) ? -1 : 0
        let turn = ["Close", "Add"].contains(name)
        let scale = horizontal == 0 && vertical == 0 && !turn ? 1 - 0.2 * GlyphCurve.pulse(GlyphCurve.window(t, 0, 0.4)) + 0.09 * GlyphCurve.pulse(GlyphCurve.window(t, 0.35, 1)) : 1
        content.scaleEffect(t >= 1 ? 1 : scale)
            .offset(x: t >= 1 ? 0 : horizontal * 3.2 * lean, y: t >= 1 ? 0 : vertical * 3.2 * lean)
            .rotationEffect(.degrees(turn && t < 1 ? 90 * (1 - pow(1 - t, 3)) : 0))
    }
}

enum GlyphCurve {
    static func smooth(_ t: Double) -> Double { let v = min(1, max(0, t)); return v * v * (3 - 2 * v) }
    static func window(_ t: Double, _ start: Double, _ end: Double) -> Double { smooth((t - start) / (end - start)) }
    static func pulse(_ t: Double) -> Double { sin(.pi * min(1, max(0, t))) }
}

struct PocketGlyphLibrary: Decodable {
    let steps: Int
    let paths: [[[Double]]]
    let commands: [[Double]]
    let frames: [String: [[Int]]]
    static let shared: PocketGlyphLibrary = {
        guard let url = Bundle.main.url(forResource: "PocketGlyphMotion", withExtension: "json"),
              let data = try? Data(contentsOf: url), let library = try? JSONDecoder().decode(PocketGlyphLibrary.self, from: data) else {
            preconditionFailure("Missing Android glyph motion resource; run scripts/apple/generate-motion.py")
        }
        return library
    }()
    static let outlines: [Path] = shared.paths.map { commands in
        var path = Path()
        for c in commands {
            switch Int(c[0]) {
            case 0: path.move(to: CGPoint(x: c[1], y: c[2]))
            case 1: path.addLine(to: CGPoint(x: c[1], y: c[2]))
            case 2: path.addCurve(to: CGPoint(x: c[5], y: c[6]), control1: CGPoint(x: c[1], y: c[2]), control2: CGPoint(x: c[3], y: c[4]))
            case 3: path.addQuadCurve(to: CGPoint(x: c[3], y: c[4]), control: CGPoint(x: c[1], y: c[2]))
            case 4: path.closeSubpath()
            default: break
            }
        }
        return path
    }
}

private struct PocketGlyphFrame: View {
    let name: String
    let progress: Double
    var body: some View {
        Canvas { initial, size in
            let library = PocketGlyphLibrary.shared
            guard let frames = library.frames[name] else { return }
            let index = min(library.steps, max(0, Int((progress * Double(library.steps)).rounded())))
            var pen = initial
            let unit = min(size.width, size.height) / 24
            pen.translateBy(x: (size.width - 24 * unit) / 2, y: (size.height - 24 * unit) / 2)
            pen.scaleBy(x: unit, y: unit)
            var stack: [GraphicsContext] = []
            let stroke = StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round)
            for id in frames[index] {
                let c = library.commands[id]
                switch Int(c[0]) {
                case 0: stack.append(pen)
                case 1: if let restored = stack.popLast() { pen = restored }
                case 2:
                    pen.translateBy(x: c[2], y: c[3]); pen.rotate(by: .degrees(c[1])); pen.translateBy(x: -c[2], y: -c[3])
                case 3: pen.translateBy(x: c[1], y: c[2])
                case 4:
                    pen.translateBy(x: c[3], y: c[4]); pen.scaleBy(x: c[1], y: c[2]); pen.translateBy(x: -c[3], y: -c[4])
                case 5:
                    let path = PocketGlyphLibrary.outlines[Int(c[1])]
                    draw(c[4] < 1 ? path.trimmedPath(from: 0, to: c[4]) : path, alpha: c[2], filled: c[3] == 1, pen: pen, stroke: stroke)
                case 6:
                    var line = Path(); line.move(to: CGPoint(x: c[1], y: c[2])); line.addLine(to: CGPoint(x: c[3], y: c[4]))
                    draw(line, alpha: c[5], pen: pen, stroke: stroke)
                case 7:
                    draw(Path(ellipseIn: CGRect(x: c[1] - c[3], y: c[2] - c[3], width: c[3] * 2, height: c[3] * 2)), alpha: c[4], filled: c[5] == 1, pen: pen, stroke: stroke)
                case 8:
                    var arc = Path(); arc.addArc(center: CGPoint(x: c[1], y: c[2]), radius: c[3], startAngle: .degrees(c[4]), endAngle: .degrees(c[4] + c[5]), clockwise: c[5] < 0)
                    draw(arc, alpha: c[6], pen: pen, stroke: stroke)
                case 9:
                    draw(Path(roundedRect: CGRect(x: c[1], y: c[2], width: c[3], height: c[4]), cornerRadius: c[5]), alpha: c[6], filled: c[7] == 1, pen: pen, stroke: stroke)
                default: break
                }
            }
        }
    }
    private func draw(_ path: Path, alpha: Double, filled: Bool = false, pen: GraphicsContext, stroke: StrokeStyle) {
        var pen = pen; pen.opacity *= min(1, max(0, alpha))
        if filled { pen.fill(path, with: .foreground) } else { pen.stroke(path, with: .foreground, style: stroke) }
    }
}
