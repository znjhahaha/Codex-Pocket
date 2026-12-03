import SwiftUI
import UIKit

/// The same unmodified files used by Android's ReadingTypography.kt.
enum PocketFontFace: String, CaseIterable {
    case regular = "MiSans-Regular"
    case medium = "MiSans-Medium"
    case semibold = "MiSans-Semibold"
    case bold = "MiSans-Bold"
}

struct PocketTextStyle {
    let size: CGFloat
    let lineHeight: CGFloat
    let face: PocketFontFace
    var tracking: CGFloat = 0

    // One body-relative multiplier preserves the Android scale at every Dynamic Type size.
    var font: Font { .custom(face.rawValue, size: size, relativeTo: .body) }
    // MiSans hhea: (1044 - -282) / 1000. Extra leading is split above and below.
    var extraLeading: CGFloat { lineHeight - size * 1.326 }
}

/// Sizes, line heights, weights and tracking from kit/PocketTokens.kt.
enum PType {
    static let display = PocketTextStyle(size: 30, lineHeight: 38, face: .semibold, tracking: -0.6)
    static let headline = PocketTextStyle(size: 26, lineHeight: 34, face: .semibold, tracking: -0.4)
    static let titleLarge = PocketTextStyle(size: 21, lineHeight: 29, face: .medium)
    static let title = PocketTextStyle(size: 17, lineHeight: 25, face: .medium)
    static let titleSmall = PocketTextStyle(size: 15, lineHeight: 23, face: .medium)
    static let body = PocketTextStyle(size: 16, lineHeight: 26, face: .regular)
    static let bodySmall = PocketTextStyle(size: 13, lineHeight: 21, face: .regular)
    static let label = PocketTextStyle(size: 15, lineHeight: 23, face: .medium)
    static let labelSmall = PocketTextStyle(size: 13, lineHeight: 20, face: .medium)
    static let caption = PocketTextStyle(size: 13, lineHeight: 20, face: .regular)
    static let number = PocketTextStyle(size: 26, lineHeight: 32, face: .semibold, tracking: -0.4)
}

enum PFont {
    static let attribution = "本应用使用 MiSans 字体。"
    static var licenseURL: URL? { Bundle.main.url(forResource: "misans-license", withExtension: "txt") }
    static let display: Font = PType.display.font
    static let headline: Font = PType.headline.font
    static let titleLarge: Font = PType.titleLarge.font
    static let title: Font = PType.title.font
    static let titleSmall: Font = PType.titleSmall.font
    static let body: Font = PType.body.font
    static let bodySmall: Font = PType.bodySmall.font
    static let label: Font = PType.label.font
    static let labelSmall: Font = PType.labelSmall.font
    static let caption: Font = PType.caption.font
    static let number: Font = PType.number.font.monospacedDigit()
    static let mono: Font = .custom("Menlo-Regular", size: 13, relativeTo: .body)

    /// UIKit editors use the same face and Dynamic Type multiplier as SwiftUI.
    /// Read when configuring/updating a view; do not cache a scaled font globally.
    static var uiBody: UIFont { uiFont(PType.body) }

    static func uiFont(_ style: PocketTextStyle, compatibleWith traits: UITraitCollection? = nil) -> UIFont {
        guard let font = UIFont(name: style.face.rawValue, size: style.size) else {
            preconditionFailure("Missing bundled Pocket font \(style.face.rawValue); check UIAppFonts in apple/project.yml")
        }
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: font, compatibleWith: traits)
    }

    /// Text storage can apply these without changing its foreground or reference decorations.
    static func uiAttributes(_ style: PocketTextStyle = PType.body, compatibleWith traits: UITraitCollection? = nil) -> [NSAttributedString.Key: Any] {
        let font = uiFont(style, compatibleWith: traits)
        let scale = font.pointSize / style.size
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = style.lineHeight * scale
        paragraph.maximumLineHeight = style.lineHeight * scale
        return [.font: font, .paragraphStyle: paragraph, .kern: style.tracking * scale]
    }
}

private struct PocketTextMetrics: ViewModifier {
    let style: PocketTextStyle
    @ScaledMetric(relativeTo: .body) private var leading: CGFloat = 0
    @ScaledMetric(relativeTo: .body) private var tracking: CGFloat = 0

    init(_ style: PocketTextStyle) {
        self.style = style
        _leading = ScaledMetric(wrappedValue: style.extraLeading, relativeTo: .body)
        _tracking = ScaledMetric(wrappedValue: style.tracking, relativeTo: .body)
    }

    func body(content: Content) -> some View {
        content.font(style.font).tracking(tracking).lineSpacing(leading)
            .padding(.vertical, leading / 2)
    }
}

extension View {
    /// Use for text whose line box must also match Android; PFont remains usable with .font().
    func pocketText(_ style: PocketTextStyle = PType.body) -> some View {
        modifier(PocketTextMetrics(style))
    }
}
