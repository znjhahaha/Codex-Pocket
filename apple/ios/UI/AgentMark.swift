import SwiftUI
import PocketCore

/// One filled outline of an agent's mark, on the 24-unit icon grid (AgentMark.kt AgentShape).
struct AgentShape {
    let data: String
    let evenOdd: Bool
    let alpha: Double
    let path: Path

    init(_ data: String, evenOdd: Bool = false, alpha: Double = 1) {
        self.data = data; self.evenOdd = evenOdd; self.alpha = alpha
        self.path = AgentShape.parse(data)
    }

    /// SVG path data as the registry publishes it: only M, L, C, Q and Z are used by the marks.
    static func parse(_ data: String) -> Path {
        var path = Path()
        var tokens: [String] = []
        var current = ""
        for ch in data {
            if ch.isLetter {
                if !current.isEmpty { tokens.append(current); current = "" }
                tokens.append(String(ch))
            } else if ch == " " || ch == "," || ch == "\n" || ch == "\t" {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else if ch == "-" && !current.isEmpty && current.last != "e" && current.last != "E" {
                tokens.append(current); current = "-"
            } else if ch == "." && current.contains(".") {
                tokens.append(current); current = "."
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        var index = 0
        var command: Character = "M"
        func number() -> CGFloat {
            guard index < tokens.count, let value = Double(tokens[index]) else { return 0 }
            index += 1
            return CGFloat(value)
        }
        while index < tokens.count {
            if let first = tokens[index].first, first.isLetter, tokens[index].count == 1 {
                command = first
                index += 1
                if command == "Z" || command == "z" { path.closeSubpath(); command = "Z"; continue }
            } else if command == "Z" {
                break
            }
            switch command {
            case "M":
                let x = number(), y = number()
                path.move(to: CGPoint(x: x, y: y))
                command = "L"
            case "L":
                path.addLine(to: CGPoint(x: number(), y: number()))
            case "C":
                let x1 = number(), y1 = number(), x2 = number(), y2 = number(), x = number(), y = number()
                path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
            case "Q":
                let x1 = number(), y1 = number(), x = number(), y = number()
                path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x1, y: y1))
            default:
                return path
            }
        }
        return path
    }
}

/// How a mark moves while its agent works. Every one of them is back in the mark's own pose at the end of a pass, so a
/// pass cut short settles into the mark and never jumps.
enum AgentMotion {
    /// Claude's spark: a star that opens out of a point and folds back, turning as it goes. The mark gives way to it.
    case spark
    /// A mark that is the same after a part of a turn goes round by that part: `degrees` a pass.
    case turn(degrees: Double, millis: Int)
    /// A four-pointed star draws breath over a quarter turn.
    case twinkle
    /// Any other mark: it draws in a little and comes back.
    case breathe

    var millis: Int {
        switch self {
        case .spark: return 1500
        case .turn(_, let millis): return millis
        case .twinkle: return 1800
        case .breathe: return 1700
        }
    }
}

/// What an agent looks like: its mark, the colour that is its own where it has one, and how it moves at work.
struct AgentLook {
    let shapes: [AgentShape]?
    let accent: Color?
    let motion: AgentMotion
}

enum AgentLooks {
    static let claude = Color(uiColor: UIColor(rgb: 0xD97757))
    private static let accents: [String: Color] = [
        "claude": claude, "gemini": Color(uiColor: UIColor(rgb: 0x4C8DF6)), "qwen": Color(uiColor: UIColor(rgb: 0x6B66F0)),
        "duo": Color(uiColor: UIColor(rgb: 0xFC6D26)), "vibe": Color(uiColor: UIColor(rgb: 0xFA520F)),
    ]
    private static let motions: [String: AgentMotion] = [
        "claude": .spark, CodingAgents.codex: .turn(degrees: 60, millis: 2400), "gemini": .twinkle, "qwen": .turn(degrees: 120, millis: 3600),
    ]

    /// The look of `agent`. One the app has no mark for has none: it is shown as a program, which is all that is known of it.
    static func of(_ agent: String) -> AgentLook {
        AgentLook(shapes: AgentMarkArt.byAgent[agent], accent: accents[agent], motion: motions[agent] ?? .breathe)
    }
    /// The colour that is `agent`'s own, where it has one.
    static func accent(_ agent: String) -> Color? { accents[agent] }
}

/// Whether the app has `agent`'s own mark; one it has none for is named in words where there is room for them.
func agentHasMark(_ agent: String?) -> Bool {
    guard let agent else { return false }
    return AgentMarkArt.byAgent[agent] != nil
}

/// The mark of `agent`: its maker's, in the agent's own colour where it has one (else the ink it stands in), or in `tint`.
/// While `working` it moves in its own way; Claude's becomes the spark Claude Code thinks with. It is a picture of whose
/// the thing beside it is: `label` is given only where nothing else names the agent.
struct AgentMark: View {
    let agent: String
    var size: CGFloat = 18
    var tint: Color?
    var working = false
    var label: String?
    private var motion = PocketMotionPolicy()

    init(agent: String, size: CGFloat = 18, tint: Color? = nil, working: Bool = false, label: String? = nil) {
        self.agent = agent; self.size = size; self.tint = tint; self.working = working; self.label = label
    }

    var body: some View {
        let look = AgentLooks.of(agent)
        let ink = tint ?? look.accent ?? PColor.ink
        Group {
            if let shapes = look.shapes {
                let moving = working && motion.allowed
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !moving)) { clock in
                    let period = Double(look.motion.millis) / 1000
                    let t = moving ? clock.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period : 0
                    Canvas { context, canvas in
                        drawAgentMark(context, size: canvas, shapes: shapes, motion: look.motion, t: t, work: working ? 1 : 0, ink: ink)
                    }
                }
            } else {
                PocketGlyph(icon: "Terminal", size: size, working: working).foregroundStyle(ink)
            }
        }.frame(width: size, height: size)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label ?? "")
            .accessibilityHidden(label == nil)
    }
}

/// Draws one agent mark into `context` (already sized): `t` is where the pass stands, `work` how far the mark has gone
/// over to working (0 at rest, 1 at work).
func drawAgentMark(_ context: GraphicsContext, size: CGSize, shapes: [AgentShape], motion: AgentMotion, t: Double, work: Double, ink: Color) {
    let unit = min(size.width, size.height) / 24
    let centre = CGPoint(x: 12, y: 12)
    func drawShapes(_ context: GraphicsContext, alpha: Double = 1) {
        guard alpha > 0 else { return }
        for shape in shapes {
            let opacity = shape.alpha * alpha
            context.fill(shape.path, with: .color(ink.opacity(opacity)), style: FillStyle(eoFill: shape.evenOdd))
        }
    }
    func scaled(_ context: GraphicsContext, _ factor: Double, _ body: (GraphicsContext) -> Void) {
        var copy = context
        copy.translateBy(x: centre.x, y: centre.y)
        copy.scaleBy(x: factor, y: factor)
        copy.translateBy(x: -centre.x, y: -centre.y)
        body(copy)
    }
    func rotated(_ context: GraphicsContext, _ degrees: Double, _ body: (GraphicsContext) -> Void) {
        var copy = context
        copy.translateBy(x: centre.x, y: centre.y)
        copy.rotate(by: .degrees(degrees))
        copy.translateBy(x: -centre.x, y: -centre.y)
        body(copy)
    }
    context.drawLayer { layer in
        layer.translateBy(x: (size.width - 24 * unit) / 2, y: (size.height - 24 * unit) / 2)
        layer.scaleBy(x: unit, y: unit)
        switch motion {
        case .spark:
            // The mark draws in as the spark comes out of its middle, and the other way when the work is done.
            if work < 1 { scaled(layer, 1 - 0.3 * work) { drawShapes($0, alpha: 1 - work) } }
            if work > 0 { drawSpark(layer, t: t, work: work, ink: ink, centre: centre) }
        case .turn(let degrees, _):
            rotated(layer, degrees * t) { inner in scaled(inner, 1 - 0.05 * GlyphCurve.pulse(t)) { drawShapes($0) } }
        case .twinkle:
            rotated(layer, 90 * GlyphCurve.smooth(t)) { inner in scaled(inner, 1 - 0.24 * GlyphCurve.pulse(t)) { drawShapes($0) } }
        case .breathe:
            let p = GlyphCurve.pulse(t)
            scaled(layer, 1 - 0.12 * p) { drawShapes($0, alpha: 1 - 0.32 * p) }
        }
    }
}

/// Eight rays about a point. Four open first and four after them, so the star passes through the shapes Claude Code
/// shows in a terminal as it thinks (a point, a cross, an asterisk, a full star) and back, an eighth of a turn each pass:
/// with eight rays that is the pose it began in.
private func drawSpark(_ context: GraphicsContext, t: Double, work: Double, ink: Color, centre: CGPoint) {
    let bloom = GlyphCurve.pulse(t)
    let tint = work >= 1 ? ink : ink.opacity(work)
    for ray in 0..<8 {
        let lead = ray % 2 == 0
        let open = lead ? bloom : min(1, max(0, (bloom - 0.32) / 0.68))
        let reach = (lead ? 2.6 + 7 * open : 1.2 + 6.4 * open) * (0.6 + 0.4 * work)
        var copy = context
        copy.translateBy(x: centre.x, y: centre.y)
        copy.rotate(by: .degrees(45 * t + 45 * Double(ray)))
        var line = Path()
        line.move(to: .zero)
        line.addLine(to: CGPoint(x: 0, y: -reach))
        copy.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: lead ? 2.3 : 1.9, lineCap: .round))
    }
}

/// Whose a conversation is, in the least room: the agent's mark, said aloud by `name`; an agent the app has no mark for
/// keeps its name in a badge. The mark is at work while the conversation is.
struct AgentTag: View {
    let agent: String
    let name: String
    var working = false

    var body: some View {
        if agentHasMark(agent) {
            AgentMark(agent: agent, size: 15, working: working, label: name)
        } else {
            Text(name).pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(1)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(PColor.fillStrong, in: Capsule())
                .frame(maxWidth: 132, alignment: .leading)
                .accessibilityLabel(name)
        }
    }
}

/// An agent's mark in a round well, for a row that offers it. The well takes the agent's colour (the app's accent where
/// it has none) when the row is the chosen one, and the mark tips and settles as it becomes so.
struct AgentWell: View {
    let agent: String
    let selected: Bool
    var size: CGFloat = 38
    var enabled = true
    var working = false
    @State private var tip = false

    init(agent: String, selected: Bool, size: CGFloat = 38, enabled: Bool = true, working: Bool = false) {
        self.agent = agent; self.selected = selected; self.size = size; self.enabled = enabled; self.working = working
    }

    var body: some View {
        let own = AgentLooks.accent(agent)
        let well: Color = selected ? (own?.opacity(0.16) ?? PColor.accentSoft) : PColor.sunken
        let ink: Color = !enabled ? PColor.inkMuted : own ?? (selected ? PColor.accent : PColor.ink)
        ZStack {
            Circle().fill(well)
            AgentMark(agent: agent, size: size * 0.53, tint: ink, working: working)
                .rotationEffect(.degrees(tip ? -14 : 0))
                .scaleEffect(tip ? 1.14 : 1)
        }.frame(width: size, height: size)
            .onChange(of: selected) { old, new in
                guard old != new, new else { return }
                withAnimation(.spring(response: 0.42, dampingFraction: 0.55)) { tip = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.55)) { tip = false }
                }
            }
    }
}

/// What a mode of an agent is drawn with. Agents name their modes themselves; the words they share say what kind of
/// mode it is: one that never asks, one that only plans, one that changes files unasked, one that decides by itself, and
/// one that asks first. A mode that says none of this is a setting like any other.
func agentModeIcon(_ mode: AgentMode) -> String {
    let said = (mode.id + " " + mode.name).lowercased()
    func says(_ words: String...) -> Bool { words.contains { said.contains($0) } }
    if mode.skipsConfirmation || says("danger", "full access", "full-access", "unrestricted") { return "Lightning" }
    if says("plan", "architect", "read-only", "readonly", "read only", "research") { return "Checklist" }
    if says("accept", "edit", "write") { return "FilePen" }
    if says("auto", "autonom") { return "AutoAwesome" }
    if says("default", "manual", "ask", "confirm", "supervis", "approve", "safe") { return "ShieldCheck" }
    if says("code", "build", "agent", "act") { return "Code" }
    return "Tune"
}
