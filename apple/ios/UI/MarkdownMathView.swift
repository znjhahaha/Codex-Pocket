import SwiftUI
import UIKit
import CoreText
import SwiftMath
import PocketCore

/// Immutable output can cross the worker boundary; no UIKit view is created there.
struct MarkdownMathImage: @unchecked Sendable {
    let image: UIImage
    let descent: CGFloat
}
enum MarkdownMathRun {
    case text(AttributedString)
    case formula(MarkdownMathImage, String)
}
struct MarkdownMathText: @unchecked Sendable {
    let runs: [MarkdownMathRun]
}

/// One actor owns SwiftMath's font/parser state and a bounded cache for streamed revisions.
actor MarkdownMathRenderer {
    static let shared = MarkdownMathRenderer()
    private var cache: [String: MarkdownMathImage] = [:]
    private var order: [String] = []
    private var cachedBytes = 0

    func image(_ formula: MarkdownFormula, size: CGFloat, dark: Bool, width: CGFloat) -> MarkdownMathImage? {
        guard formula.complete, !formula.latex.isEmpty, formula.latex.count <= 16_000 else { return nil }
        let key = "\(size):\(dark):\(width):\(formula.display):\(formula.latex)"
        if let image = cache[key] { order.removeAll { $0 == key }; order.append(key); return image }
        let math = MTMathImage(latex: Self.nativeLatex(formula.latex), fontSize: size,
            textColor: UIColor(PColor.ink).resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)),
            labelMode: formula.display ? .display : .text, textAlignment: .left)
        math.font?.fallbackFont = CTFontCreateWithName(PocketFontFace.regular.rawValue as CFString, size, nil)
        math.contentInsets = MTEdgeInsets(top: 2, left: 2, bottom: 2, right: 2)
        let (error, drawn) = math.asImage()
        guard error == nil, let drawn else { return nil }
        let natural = drawn.size
        guard natural.width.isFinite, natural.height.isFinite, natural.width > 4, natural.height > 4 else { return nil }
        let scale = min(1, max(1, width) / natural.width)
        let target = CGSize(width: ceil(natural.width * scale), height: ceil(natural.height * scale))
        guard target.width * target.height < 2_000_000 else { return nil }
        let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = false
        let image = scale == 1 ? drawn : UIGraphicsImageRenderer(size: target, format: format).image { _ in
            drawn.draw(in: CGRect(origin: .zero, size: target))
        }
        // Inline math is centred on the text's mathematical axis, a quarter-em above its baseline.
        let value = MarkdownMathImage(image: image, descent: max(0, natural.height / 2 - size / 4) * scale)
        let bytes = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        if bytes <= 12_000_000 {
            cache[key] = value; order.append(key); cachedBytes += bytes
            while order.count > 96 || cachedBytes > 12_000_000 {
                if let removed = cache.removeValue(forKey: order.removeFirst()), let pixels = removed.image.cgImage {
                    cachedBytes -= pixels.bytesPerRow * pixels.height
                }
            }
        }
        return value
    }

    // SwiftMath supports row breaks, but treats their optional gap as text.
    // Use the engine's standard row spacing without changing the copyable source.
    private static let rowGap = try! NSRegularExpression(pattern: #"(?<!\\)(\\\\)\*?\s*\[\s*[+-]?(?:\d+(?:\.\d*)?|\.\d+)\s*(?:pt|pc|in|bp|cm|mm|dd|cc|sp|ex|em|mu)\s*\]"#)
    private static func nativeLatex(_ latex: String) -> String {
        rowGap.stringByReplacingMatches(in: latex, range: NSRange(latex.startIndex..., in: latex), withTemplate: "$1")
    }

    func text(_ source: String, size: CGFloat, dark: Bool, width: CGFloat) -> MarkdownMathText {
        let parts = MarkdownMath.inline(source)
        let prefix = "POCKETMATH" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var marked = "", formulas: [(String, MarkdownFormula)] = []
        for part in parts {
            switch part {
            case .text(let text): marked += text
            case .math(let formula):
                let marker = prefix + "N\(formulas.count)END"
                formulas.append((marker, formula)); marked += marker
            }
        }
        let attributed = (try? AttributedString(markdown: marked, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(marked)
        var runs: [MarkdownMathRun] = [], cursor = attributed.startIndex
        for (marker, formula) in formulas {
            guard let range = attributed.range(of: marker) else { continue }
            if cursor < range.lowerBound { runs.append(.text(AttributedString(attributed[cursor..<range.lowerBound]))) }
            if let value = image(formula, size: size, dark: dark, width: width) { runs.append(.formula(value, formula.source)) }
            else { runs.append(.text(AttributedString(formula.source))) }
            cursor = range.upperBound
        }
        if cursor < attributed.endIndex { runs.append(.text(AttributedString(attributed[cursor...]))) }
        return MarkdownMathText(runs: runs)
    }
}

struct MarkdownInlineText: View {
    let value: String
    let alignment: Alignment
    @ScaledMetric(relativeTo: .body) private var size = CGFloat(16)
    @Environment(\.colorScheme) private var scheme
    @State private var width: CGFloat = 320
    @State private var rendered: MarkdownMathText?
    init(_ value: String, fontSize: CGFloat = 16, alignment: Alignment = .leading) {
        self.value = value; self.alignment = alignment; _size = ScaledMetric(wrappedValue: fontSize, relativeTo: .body)
    }
    var body: some View {
        let parts = MarkdownMath.inline(value)
        if parts.contains(where: { $0.formula != nil }) {
            content.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(value)
                .frame(maxWidth: .infinity, alignment: alignment)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0.rounded(.down) } }
                .task(id: "\(value):\(size):\(scheme):\(width)") {
                    let result = await MarkdownMathRenderer.shared.text(value, size: size, dark: scheme == .dark, width: width)
                    if !Task.isCancelled { rendered = result }
                }
        } else {
            Text((try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(value))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var content: Text {
        guard let rendered else { return Text(value) }
        return rendered.runs.reduce(Text("")) { result, run in
            switch run {
            case .text(let text): return result + Text(text)
            case .formula(let value, _):
                return result + Text(Image(uiImage: value.image)).baselineOffset(-value.descent)
            }
        }
    }
}

struct MarkdownDisplayMath: View {
    let formula: MarkdownFormula
    @ScaledMetric(relativeTo: .body) private var size = CGFloat(16)
    @Environment(\.colorScheme) private var scheme
    @State private var rendered: MarkdownMathImage?
    var body: some View {
        Group {
            if let rendered {
                ScrollView(.horizontal) {
                    Image(uiImage: rendered.image).accessibilityLabel(formula.source).fixedSize()
                }.accessibilityIdentifier("markdown-math")
            } else { Text(formula.source).pocketText(PType.body).textSelection(.enabled) }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .task(id: "\(formula.source):\(size):\(scheme)") {
                let result = await MarkdownMathRenderer.shared.image(formula, size: size, dark: scheme == .dark, width: 16_384)
                if !Task.isCancelled { rendered = result }
            }
    }
}
