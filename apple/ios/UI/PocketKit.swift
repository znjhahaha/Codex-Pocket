import SwiftUI
import UIKit

enum PColor {
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { trait in UIColor(rgb: trait.userInterfaceStyle == .dark ? dark : light) })
    }
    static let bg = adaptive(0xFAFAFA, 0x19191B)
    static let background = bg
    static let surface = adaptive(0xFFFFFF, 0x242426)
    static let sunken = adaptive(0xF6F6F6, 0x252527)
    static let fill = adaptive(0xF0F0F0, 0x303033)
    static let fillStrong = adaptive(0xEAEAEA, 0x37373A)
    static let fillStrongest = adaptive(0xE2E2E4, 0x404044)
    static let ink = adaptive(0x242426, 0xEEEEF0)
    static let inkMuted = adaptive(0x67676C, 0xACACB3)
    static let inkFaint = adaptive(0x8A8A90, 0x84848C)
    static let muted = inkMuted
    static let faint = inkFaint
    static let line = adaptive(0xE3E3E5, 0x39393D)
    static let solid = adaptive(0x242426, 0xF0F0F2)
    static let onSolid = adaptive(0xFFFFFF, 0x242426)
    static let accent = adaptive(0x70568D, 0xC5AAE0)
    static let accentSoft = adaptive(0xEDE8F5, 0x393044)
    static let onAccentSoft = adaptive(0x5C477E, 0xD4BCEB)
    static let positive = adaptive(0x1F7A47, 0x7FD6A2)
    static let connection = Color(uiColor: UIColor(rgb: 0x34C759))
    static let positiveSoft = adaptive(0xE3F3E9, 0x233A2D)
    static let danger = adaptive(0xB3261E, 0xF2B8B5)
    static let onDanger = adaptive(0xFFFFFF, 0x601410)
    static let dangerSoft = adaptive(0xF9DEDC, 0x8C1D18)
    static let onDangerSoft = adaptive(0x8C1D18, 0xF9DEDC)
    static let warning = adaptive(0x96600A, 0xEFC06A)
    static let warningSoft = adaptive(0xFBF0DC, 0x3D3220)
    static let persistentInk = adaptive(0x5D2DA9, 0xC9ACFF)
    static let persistentNight = adaptive(0x2D1A61, 0x392573)
    static let persistentGlow = adaptive(0x7952B3, 0x9364D3)
}
extension UIColor {
    convenience init(rgb: UInt32) { self.init(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1) }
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
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) { content }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity, alignment: .top)
                .pocketSheetContent()
        }
        .environment(\.pocketForm, true)
        .scrollDismissesKeyboard(.interactively)
        .pocketScreen()
    }
}

struct PSection<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content
    init(_ title: String? = nil, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).pocketText(PType.titleSmall).foregroundStyle(PColor.ink)
                    .padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                .pocketPanel()
                .buttonStyle(PocketRowButtonStyle())
                .toggleStyle(PocketToggleStyle())
                .textFieldStyle(PocketTextFieldStyle())
        }
    }
}
struct PRow: View {
    let title: String
    var subtitle: String? = nil
    var icon: String? = nil
    var chevron = true
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                PocketGlyph(icon: icon, size: 19)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(title).pocketText(PType.body).lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).pocketText(PType.caption).foregroundStyle(PColor.inkMuted)
                        .lineLimit(enabled ? 2 : nil).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if chevron {
                Image(pocket: "ChevronRight").resizable().scaledToFit().frame(width: 17, height: 17)
                    .foregroundStyle(PColor.inkMuted).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: PSpace.touch, alignment: .leading)
        .opacity(enabled ? 1 : 0.7)
        .contentShape(RoundedRectangle(cornerRadius: PRadii.control, style: .circular))
    }
}
struct PocketPage<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) { content }
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 24)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity, alignment: .top)
                .pocketSheetContent()
        }
        .environment(\.pocketForm, false)
        .scrollDismissesKeyboard(.interactively)
        .pocketScreen()
    }
}
struct PocketEmpty: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(pocket: icon).resizable().scaledToFit().frame(width: 36, height: 36)
                .foregroundStyle(PColor.accent).accessibilityHidden(true)
            Text(title).pocketText(PType.titleLarge).accessibilityAddTraits(.isHeader)
            Text(detail).pocketText(PType.body).foregroundStyle(PColor.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 28)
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
    var size: CGFloat = 48
    var held = false
    var cheer = 0
    var tint: Color = PColor.accent
    @State private var cheered: Date?
    private var motion = PocketMotionPolicy()
    init(lively: Bool = false, size: CGFloat = 48, held: Bool = false, cheer: Int = 0, tint: Color = PColor.accent) {
        self.lively = lively; self.size = size; self.held = held; self.cheer = cheer; self.tint = tint
    }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: (!lively && cheered == nil) || !motion.allowed)) { context in
            let phase = lively && motion.allowed ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4.6) / 4.6 : 1
            let hop = motion.allowed ? cheered.map { min(1, context.date.timeIntervalSince($0) / 0.76) } ?? 1 : 1
            let up = GlyphCurve.pulse(window(hop, 0, 0.5)), land = GlyphCurve.pulse(window(hop, 0.5, 0.82))
            let glad = max(held ? 1.0 : 0.0, window(hop, 0.04, 0.2) * (1 - window(hop, 0.7, 0.92)))
            let blink = [0.32, 0.84, 0.9].map { smooth(1 - abs(phase - $0) / 0.028) }.max() ?? 0
            let glance = 0.8 * (window(phase, 0.5, 0.56) - window(phase, 0.68, 0.74))
            ZStack {
                Image("Pocket.AssistantHead").renderingMode(.template).resizable().scaledToFit().foregroundStyle(tint)
                Canvas { drawing, size in
                    let scale = size.width / 24
                    drawing.scaleBy(x: scale, y: scale)
                    var eyes = Path(); let half = 0.15 + (1.15 - 0.15) * (1 - blink)
                    for x in [9.5, 14.5] { eyes.move(to: CGPoint(x: x + glance, y: 10.9 - half)); eyes.addLine(to: CGPoint(x: x + glance, y: 10.9 + half)) }
                    drawing.stroke(eyes, with: .color(tint.opacity(1 - glad)), style: StrokeStyle(lineWidth: 1.65, lineCap: .round))
                    var smile = Path()
                    for x in [8.3, 13.3] { smile.move(to: CGPoint(x: x, y: 11.7)); smile.addQuadCurve(to: CGPoint(x: x + 2.4, y: 11.7), control: CGPoint(x: x + 1.2, y: 9.7)) }
                    drawing.stroke(smile, with: .color(tint.opacity(glad)), style: StrokeStyle(lineWidth: 1.65, lineCap: .round))
                }
            }.frame(width: size, height: size)
                .scaleEffect(x: 1 + 0.05 * land, y: 1 - 0.06 * land, anchor: UnitPoint(x: 0.5, y: 20.1 / 24))
                .offset(y: -1.7 * up * size / 24)
        }.accessibilityHidden(true).onChange(of: cheer) { _, _ in if motion.allowed { cheered = .now } }
            .task(id: cheered) { guard let cheered else { return }; try? await Task.sleep(for: .seconds(0.76)); if !Task.isCancelled && self.cheered == cheered { self.cheered = nil } }
    }
    private func smooth(_ value: Double) -> Double { let t = min(1, max(0, value)); return t * t * (3 - 2 * t) }
    private func window(_ t: Double, _ a: Double, _ b: Double) -> Double { smooth((t - a) / (b - a)) }
}
struct QuietWorking: View {
    private var motion = PocketMotionPolicy()
    var body: some View { if !motion.allowed { Image(pocket: "ellipsis").foregroundStyle(PColor.inkMuted) } else { ProgressView().controlSize(.small).tint(PColor.inkMuted) } }
}
extension View {
    func pocketScreen() -> some View {
        background(PColor.background).foregroundStyle(PColor.ink).tint(PColor.accent)
            .font(PFont.body)
            .buttonStyle(PocketRowButtonStyle())
            .toggleStyle(PocketToggleStyle())
            .textFieldStyle(PocketTextFieldStyle())
    }

    /// Opaque Android reading surface; padding belongs to the content or PSection.
    func pocketPanel() -> some View {
        background(PColor.surface, in: RoundedRectangle(cornerRadius: PRadii.card, style: .circular))
            .overlay(RoundedRectangle(cornerRadius: PRadii.card, style: .circular)
                .strokeBorder(PColor.line.opacity(0.55), lineWidth: 1).allowsHitTesting(false))
            .clipShape(RoundedRectangle(cornerRadius: PRadii.card, style: .circular))
            .foregroundStyle(PColor.ink)
    }
}
