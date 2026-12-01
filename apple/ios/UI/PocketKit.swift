import SwiftUI
import UIKit

enum PColor {
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { trait in UIColor(rgb: trait.userInterfaceStyle == .dark ? dark : light) })
    }
    static let background = adaptive(0xFAFAFA, 0x19191B)
    static let surface = adaptive(0xFFFFFF, 0x242426)
    static let sunken = adaptive(0xF6F6F6, 0x252527)
    static let fill = adaptive(0xF0F0F0, 0x303033)
    static let ink = adaptive(0x242426, 0xEEEEF0)
    static let muted = adaptive(0x67676C, 0xACACB3)
    static let line = adaptive(0xE3E3E5, 0x39393D)
    static let accent = adaptive(0x70568D, 0xC5AAE0)
    static let accentSoft = adaptive(0xEDE8F5, 0x393044)
    static let positive = adaptive(0x1F7A47, 0x7FD6A2)
    static let danger = adaptive(0xB3261E, 0xF2B8B5)
    static let warning = adaptive(0x96600A, 0xEFC06A)
}
extension UIColor {
    convenience init(rgb: UInt32) { self.init(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1) }
}

struct PocketButtonStyle: PrimitiveButtonStyle {
    var primary = false
    init(primary: Bool = false) { self.primary = primary }
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if #available(iOS 26.0, *) {
            if primary { Button(configuration).buttonStyle(.glassProminent).controlSize(.large) }
            else { Button(configuration).buttonStyle(.glass).controlSize(.large) }
        } else {
            if primary { Button(configuration).buttonStyle(.borderedProminent).controlSize(.large) }
            else { Button(configuration).buttonStyle(.bordered).controlSize(.large) }
        }
    }
}

private struct PocketFormKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var pocketForm: Bool {
        get { self[PocketFormKey.self] }
        set { self[PocketFormKey.self] = newValue }
    }
}
struct PocketForm<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { Form { content }.environment(\.pocketForm, true) }
}

struct PSection<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content
    @Environment(\.pocketForm) private var inForm
    init(_ title: String? = nil, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    @ViewBuilder var body: some View {
        if inForm {
            Section { content } header: { if let title { Text(title) } }
        } else {
            GroupBox {
                VStack(alignment: .leading, spacing: 0) { content }.frame(maxWidth: .infinity, alignment: .leading)
            } label: { if let title { Text(title) } }
        }
    }
}
struct PRow: View {
    let title: String
    var subtitle: String? = nil
    var icon: String? = nil
    var chevron = true
    @Environment(\.pocketForm) private var inForm
    var body: some View {
        HStack(spacing: 12) {
            if let icon { Image(systemName: icon).font(.body).foregroundStyle(.secondary).frame(width: 22).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 4) { Text(title).foregroundStyle(PColor.ink); if let subtitle, !subtitle.isEmpty { Text(subtitle).font(.footnote).foregroundStyle(PColor.muted).lineLimit(2) } }
            Spacer(minLength: 4)
            if chevron { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true) }
        }.padding(inForm ? 0 : 12).frame(minHeight: inForm ? 32 : 44).contentShape(Rectangle())
    }
}
struct PocketPage<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { ScrollView { VStack(alignment: .leading, spacing: 22) { content }.padding(20).frame(maxWidth: 760) }.environment(\.pocketForm, false).background(PColor.background) }
}
struct PocketEmpty: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { Image(pocket: icon).resizable().scaledToFit().frame(width: 36, height: 36).foregroundStyle(PColor.accent).accessibilityHidden(true); Text(title).font(.title2.weight(.semibold)); Text(detail).font(.body).foregroundStyle(PColor.muted).fixedSize(horizontal: false, vertical: true) }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 28)
    }
}
struct PocketMark: View {
    var size: CGFloat = 60
    var body: some View {
        Canvas { context, canvas in
            let scale = canvas.width / 72
            context.scaleBy(x: scale, y: scale); context.translateBy(x: -18, y: -18)
            let tile = Path(roundedRect: CGRect(x: 18, y: 18, width: 72, height: 72), cornerRadius: 19)
            context.fill(tile, with: .linearGradient(Gradient(colors: [Color(uiColor: UIColor(rgb: 0x2E2547)), Color(uiColor: UIColor(rgb: 0x121017))]), startPoint: CGPoint(x: 20, y: 16), endPoint: CGPoint(x: 88, y: 92)))
            var pocket = Path(); pocket.move(to: CGPoint(x: 32, y: 37)); pocket.addQuadCurve(to: CGPoint(x: 38, y: 31), control: CGPoint(x: 32, y: 31)); pocket.addLine(to: CGPoint(x: 70, y: 31)); pocket.addQuadCurve(to: CGPoint(x: 76, y: 37), control: CGPoint(x: 76, y: 31)); pocket.addLine(to: CGPoint(x: 76, y: 61)); pocket.addCurve(to: CGPoint(x: 69, y: 72), control1: CGPoint(x: 76, y: 66), control2: CGPoint(x: 73.4, y: 69.6)); pocket.addLine(to: CGPoint(x: 58, y: 78.2)); pocket.addQuadCurve(to: CGPoint(x: 50, y: 78.2), control: CGPoint(x: 54, y: 80.3)); pocket.addLine(to: CGPoint(x: 39, y: 72)); pocket.addCurve(to: CGPoint(x: 32, y: 61), control1: CGPoint(x: 34.6, y: 69.6), control2: CGPoint(x: 32, y: 66)); pocket.closeSubpath()
            context.fill(pocket, with: .linearGradient(Gradient(colors: [.white, Color(uiColor: UIColor(rgb: 0xE4DDF2))]), startPoint: CGPoint(x: 54, y: 31), endPoint: CGPoint(x: 54, y: 79)))
            var prompt = Path(); prompt.move(to: CGPoint(x: 44, y: 45)); prompt.addLine(to: CGPoint(x: 53, y: 53.5)); prompt.addLine(to: CGPoint(x: 44, y: 62))
            context.stroke(prompt, with: .color(Color(uiColor: UIColor(rgb: 0x1B1724))), style: StrokeStyle(lineWidth: 5.2, lineCap: .round, lineJoin: .round))
            var cursor = Path(); cursor.move(to: CGPoint(x: 57.5, y: 62)); cursor.addLine(to: CGPoint(x: 66, y: 62))
            context.stroke(cursor, with: .color(Color(uiColor: UIColor(rgb: 0x8257D8))), style: StrokeStyle(lineWidth: 5.2, lineCap: .round))
        }.frame(width: size, height: size).accessibilityLabel("Codex Pocket")
    }
}

struct AssistantFace: View {
    var lively = false
    private var motion = PocketMotionPolicy()
    init(lively: Bool = false) { self.lively = lively }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !lively || !motion.allowed)) { context in
            let phase = lively && motion.allowed ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 6) / 6 : 1
            let blink = [0.32, 0.84, 0.9].map { smooth(1 - abs(phase - $0) / 0.028) }.max() ?? 0
            let glance = 0.8 * (window(phase, 0.5, 0.56) - window(phase, 0.68, 0.74))
            ZStack {
                Image("Pocket.AssistantHead").renderingMode(.template).resizable().scaledToFit().foregroundStyle(PColor.accent)
                Canvas { drawing, size in
                    let scale = size.width / 24
                    drawing.scaleBy(x: scale, y: scale)
                    var eyes = Path(); let half = 0.15 + (1.15 - 0.15) * (1 - blink)
                    for x in [9.5, 14.5] { eyes.move(to: CGPoint(x: x + glance, y: 10.9 - half)); eyes.addLine(to: CGPoint(x: x + glance, y: 10.9 + half)) }
                    drawing.stroke(eyes, with: .color(PColor.accent), style: StrokeStyle(lineWidth: 1.65, lineCap: .round))
                }
            }.frame(width: 48, height: 48)
        }.accessibilityHidden(true)
    }
    private func smooth(_ value: Double) -> Double { let t = min(1, max(0, value)); return t * t * (3 - 2 * t) }
    private func window(_ t: Double, _ a: Double, _ b: Double) -> Double { smooth((t - a) / (b - a)) }
}
struct QuietWorking: View {
    private var motion = PocketMotionPolicy()
    var body: some View { if !motion.allowed { Image(pocket: "ellipsis").foregroundStyle(PColor.muted) } else { ProgressView().controlSize(.small).tint(PColor.muted) } }
}
extension View {
    func pocketScreen() -> some View { self.background(PColor.background).foregroundStyle(PColor.ink).tint(PColor.accent) }
}
