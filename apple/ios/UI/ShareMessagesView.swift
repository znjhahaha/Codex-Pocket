import SwiftUI
import UIKit
import CoreText
import PocketCore

/// The palette a shared page is drawn in: the app's current theme, or a fixed light or dark one the reader picked.
struct ShareColors {
    let surface: UIColor
    let ink: UIColor
    let inkMuted: UIColor
    let line: UIColor
    let accent: UIColor

    static let light = ShareColors(surface: 0xFFFFFF, ink: 0x242426, inkMuted: 0x67676C, line: 0xE3E3E5, accent: 0x70568D)
    static let dark = ShareColors(surface: 0x242426, ink: 0xEEEEF0, inkMuted: 0xACACB3, line: 0x39393D, accent: 0xC5AAE0)

    private init(surface: UInt32, ink: UInt32, inkMuted: UInt32, line: UInt32, accent: UInt32) {
        self.surface = UIColor(rgb: surface); self.ink = UIColor(rgb: ink); self.inkMuted = UIColor(rgb: inkMuted)
        self.line = UIColor(rgb: line); self.accent = UIColor(rgb: accent)
    }

    /// 0 follows the app's theme, 1 is light, 2 is dark, as Android `PocketLightColors` / `PocketDarkColors`.
    init(theme: Int, dark: Bool) {
        switch theme { case 1: self = .light; case 2: self = .dark; default: self = dark ? .dark : .light }
    }
}

/// One rectangle the reader dragged over a page to hide what is under it, kept in page-relative coordinates (0...1).
struct ShareMask: Equatable {
    var first: CGPoint
    var last: CGPoint
}

struct SharePage: Identifiable {
    let id = UUID()
    let image: UIImage
    var masks: [ShareMask] = []
}

/// Android `ShareMessages.kt` `Pages`: messages written onto 1200-wide pages, broken across pages line by line.
final class SharePageWriter {
    static let width = 1200
    static let height = 3800
    static let margin: CGFloat = 66
    private static let lineSpacing: CGFloat = 8

    let colors: ShareColors
    let project: String
    let author: String
    private(set) var pages: [UIImage] = []
    private var context: CGContext?
    private var y: CGFloat = 0

    init(colors: ShareColors, project: String, author: String) {
        self.colors = colors; self.project = project; self.author = author
        beginPage()
    }

    private func beginPage() {
        guard let ctx = CGContext(data: nil, width: Self.width, height: Self.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.translateBy(x: 0, y: CGFloat(Self.height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.setFillColor(colors.surface.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
        context = ctx
        draw("Pocket", x: Self.margin, baseline: 96, font: Self.font(36, bold: true), color: colors.ink)
        draw(String(project.prefix(23)), x: 230, baseline: 96, font: Self.font(30, bold: false), color: colors.inkMuted)
        draw(String(pages.count + 1), x: 1080, baseline: 96, font: Self.font(30, bold: false), color: colors.inkMuted)
        ctx.setFillColor(colors.line.cgColor)
        ctx.fill(CGRect(x: Self.margin, y: 136, width: 1134 - Self.margin, height: 3))
        y = 205
    }

    func finish() {
        defer { context = nil }
        guard let ctx = context, let full = ctx.makeImage() else { return }
        let pageHeight = min(Self.height, max(1, Int(y + Self.margin)))
        let cropped = full.cropping(to: CGRect(x: 0, y: 0, width: Self.width, height: pageHeight)) ?? full
        pages.append(UIImage(cgImage: cropped))
    }

    private func room(_ height: CGFloat) {
        if y + height > CGFloat(Self.height) - Self.margin { finish(); beginPage() }
    }

    private static func font(_ size: CGFloat, bold: Bool) -> UIFont {
        UIFont(name: bold ? "MiSans-Bold" : "MiSans-Regular", size: size) ?? .systemFont(ofSize: size, weight: bold ? .bold : .regular)
    }

    private func draw(_ text: String, x: CGFloat, baseline: CGFloat, font: UIFont, color: UIColor) {
        guard let ctx = context else { return }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
        ]))
        ctx.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, ctx)
    }

    func message(_ text: String, user: Bool, avatar: Bool) {
        room(180)
        let nameColor = user ? colors.accent : colors.inkMuted
        if avatar {
            context?.setFillColor(nameColor.cgColor)
            context?.fillEllipse(in: CGRect(x: 87 - 18, y: y + 12 - 18, width: 36, height: 36))
        }
        draw(user ? "我" : author, x: avatar ? 128 : Self.margin, baseline: y + 24, font: Self.font(33, bold: true), color: nameColor)
        y += 58
        let body = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): Self.font(43, bold: false),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): colors.ink.cgColor,
        ])
        let typesetter = CTTypesetterCreateWithAttributedString(body)
        let width = Double(Self.width) - Double(Self.margin) * 2
        var offset = 0
        while offset < body.length {
            let count = CTTypesetterSuggestLineBreak(typesetter, offset, width)
            guard count > 0 else { break }
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: count))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            let lineHeight = ceil(ascent + descent) + Self.lineSpacing
            if y + lineHeight > CGFloat(Self.height) - Self.margin { finish(); beginPage() }
            guard let ctx = context else { break }
            ctx.textPosition = CGPoint(x: Self.margin, y: y + ascent)
            CTLineDraw(line, ctx)
            y += lineHeight
            offset += count
        }
        y += 48
    }

    func picture(_ image: UIImage) {
        guard let cg = Self.upright(image) else { return }
        let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
        guard iw > 0, ih > 0 else { return }
        let scale = min((CGFloat(Self.width) - Self.margin * 2) / iw, 2000 / ih)
        let w = iw * scale, h = ih * scale
        room(h + 32)
        guard let ctx = context else { return }
        ctx.saveGState()
        ctx.translateBy(x: Self.margin, y: y + h)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.restoreGState()
        y += h + 32
    }

    func chart(_ values: [Float]) {
        room(380)
        guard !values.isEmpty, let ctx = context else { y += 380; return }
        let low = min(Float(0), values.min() ?? 0), high = max(Float(0), values.max() ?? 0)
        let range = max(high - low, 0.000001)
        let base = y + 300 * CGFloat(1 + low / range)
        let dx = (CGFloat(Self.width) - Self.margin * 2) / CGFloat(values.count)
        ctx.setFillColor(colors.accent.cgColor)
        for (index, number) in values.enumerated() {
            let left = Self.margin + CGFloat(index) * dx
            let end = base - 300 * CGFloat(number) / CGFloat(range)
            ctx.fill(CGRect(x: left, y: min(base, end), width: dx * 0.75, height: abs(base - end)))
        }
        y += 380
    }

    /// A CGImage drawn the right way up regardless of the UIImage's orientation.
    static func upright(_ image: UIImage) -> CGImage? {
        if image.imageOrientation == .up, let cg = image.cgImage { return cg }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }.cgImage
    }

    /// The page with every mask filled in the theme's ink, as Android `redact`.
    static func redacted(_ page: SharePage, color: UIColor) -> UIImage {
        guard !page.masks.isEmpty else { return page.image }
        let size = page.image.size
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            page.image.draw(in: CGRect(origin: .zero, size: size))
            color.setFill()
            for mask in page.masks {
                let rect = CGRect(x: min(mask.first.x, mask.last.x) * size.width, y: min(mask.first.y, mask.last.y) * size.height,
                                  width: abs(mask.first.x - mask.last.x) * size.width, height: abs(mask.first.y - mask.last.y) * size.height)
                ctx.fill(rect)
            }
        }
    }
}

/// Android `ShareMessages`: pick messages of the conversation, preview them drawn as pictures, hide what should not be
/// seen, then share the pages or save them to the photo library.
struct ShareMessagesView: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.colorScheme) private var colorScheme
    let chat: Chat
    let item: TimelineItem
    private let choices: [TimelineItem]
    @State private var chosen: Set<String>
    @State private var theme = 0
    @State private var avatar = false
    @State private var project = false
    @State private var pages: [SharePage] = []
    @State private var current = 0
    @State private var busy = false
    @State private var notice = ""
    @State private var dragStart: CGPoint?
    @State private var dragBase: [ShareMask]?
    @State private var exported: [UIImage] = []
    @State private var sharing = false

    init(chat: Chat, item: TimelineItem, items: [TimelineItem], allSelected: Bool = false) {
        self.chat = chat; self.item = item
        let list = items.filter {
            ($0.kind == "userMessage" || $0.kind == "agentMessage") && ConversationPresentation.visible($0) && !$0.raw["_pocketOptimistic"].bool
        }
        choices = list
        _chosen = State(initialValue: allSelected ? Set(list.map(\.id)) : [item.id])
    }

    private var colors: ShareColors { ShareColors(theme: theme, dark: colorScheme == .dark) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if busy { ProgressView().progressViewStyle(.linear) }
            if !notice.isEmpty { Text(notice).pocketText(PType.bodySmall) }
            if pages.isEmpty { chooser } else { preview }
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
        .pocketNavigation(title: "分享为图片")
        .accessibilityIdentifier("share-messages-sheet")
        .sheet(isPresented: $sharing) {
            PocketImageShare(images: exported).ignoresSafeArea()
        }
    }

    @ViewBuilder private var chooser: some View {
        ShareSegmented(options: ["跟随主题", "浅色", "深色"], selection: $theme, enabled: !busy)
        HStack(spacing: 18) {
            ShareCheck(isOn: $avatar, title: "头像").disabled(busy)
            ShareCheck(isOn: $project, title: "项目名称").disabled(busy)
            Spacer(minLength: 0)
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(choices) { entry in
                    let checked = chosen.contains(entry.id)
                    Button {
                        if checked { chosen.remove(entry.id) } else { chosen.insert(entry.id) }
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            ShareCheckMark(on: checked)
                            Text(previewText(entry)).pocketText(PType.bodySmall).lineLimit(3).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }.padding(.vertical, 12).contentShape(Rectangle())
                    }.buttonStyle(PocketRowButtonStyle()).disabled(busy)
                        .accessibilityAddTraits(checked ? [.isSelected] : [])
                        .accessibilityIdentifier("share-message-choice:" + entry.id)
                }
            }
        }.frame(height: min(CGFloat(choices.count) * 64 + 8, 340))
        Button { generate() } label: { Text("预览").frame(maxWidth: .infinity) }
            .buttonStyle(PocketButtonStyle(kind: .primary))
            .disabled(busy || chosen.isEmpty).accessibilityIdentifier("share-messages-preview")
    }

    @ViewBuilder private var preview: some View {
        let page = pages[min(current, pages.count - 1)]
        HStack(spacing: 0) {
            Button("返回") { pages = [] }.buttonStyle(PocketButtonStyle(kind: .ghost)).disabled(busy)
                .accessibilityIdentifier("share-messages-back")
            Spacer(minLength: 0)
            Text("\(current + 1) / \(pages.count)").pocketText(PType.label)
            Spacer(minLength: 0)
            Button("上一页") { current = max(0, current - 1) }.buttonStyle(PocketButtonStyle(kind: .ghost)).disabled(current <= 0)
            Button("下一页") { current = min(pages.count - 1, current + 1) }.buttonStyle(PocketButtonStyle(kind: .ghost)).disabled(current >= pages.count - 1)
        }
        ZStack {
            Image(uiImage: page.image).resizable().scaledToFit().accessibilityLabel("预览")
            GeometryReader { geometry in
                let width = max(1, geometry.size.width), height = max(1, geometry.size.height)
                Canvas { context, size in
                    for mask in page.masks {
                        let rect = CGRect(x: min(mask.first.x, mask.last.x) * size.width, y: min(mask.first.y, mask.last.y) * size.height,
                                          width: abs(mask.first.x - mask.last.x) * size.width, height: abs(mask.first.y - mask.last.y) * size.height)
                        context.fill(Path(rect), with: .color(Color(uiColor: colors.ink)))
                    }
                }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    guard !busy else { return }
                    let point = CGPoint(x: min(1, max(0, value.location.x / width)), y: min(1, max(0, value.location.y / height)))
                    if dragStart == nil { dragStart = point; dragBase = page.masks }
                    guard let start = dragStart, current < pages.count else { return }
                    pages[current].masks = (dragBase ?? []) + [ShareMask(first: start, last: point)]
                }.onEnded { _ in dragStart = nil; dragBase = nil })
            }
        }
        .aspectRatio(page.image.size.width / max(1, page.image.size.height), contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("share-messages-page")
        HStack(spacing: 8) {
            Button("撤销遮挡") { if current < pages.count, !pages[current].masks.isEmpty { pages[current].masks.removeLast() } }
                .buttonStyle(PocketButtonStyle(kind: .ghost)).disabled(busy || page.masks.isEmpty)
            Button("保存相册") { publish(save: true) }.buttonStyle(PocketButtonStyle(kind: .ghost)).disabled(busy)
                .accessibilityIdentifier("share-messages-save")
            Spacer(minLength: 0)
            Button("分享") { publish(save: false) }.buttonStyle(PocketButtonStyle(kind: .primary)).disabled(busy)
                .accessibilityIdentifier("share-messages-share")
        }
    }

    private func owner(_ entry: TimelineItem) -> WidgetOwner {
        WidgetOwner(location: model.computer?.id ?? "", thread: chat.key, message: entry.id)
    }

    private func previewText(_ entry: TimelineItem) -> String {
        let text = shareBody(entry, owner: owner(entry))
        let cut = String(text.prefix(160))
        return cut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "图片" : cut
    }

    /// Android `shareBody`: the words that are shown, with links' targets and paths cleaned and every `pocket_ui`
    /// block replaced by what the widget currently says.
    private func shareBody(_ entry: TimelineItem, owner: WidgetOwner) -> String {
        if entry.kind == "userMessage" { return ShareClean.clean(UserMessageParsing.parse(entry.text).request) }
        return ShareClean.clean(ShareMessagesView.replaceWidgets(in: AnswerDirectives.parse(entry.text).text) { code, index in
            guard let spec = PocketWidget.parse(code) else { return "…" }
            return spec.caption(spec.values(stored: PocketWidgetStore.read(owner.key(index))))
        })
    }

    static let widgetPattern = try! NSRegularExpression(pattern: #"(?ms)^```pocket_ui[ \t]*\r?\n(.*?)^```[ \t]*\r?$"#)

    static func replaceWidgets(in text: String, _ replace: (String, Int) -> String) -> String {
        let source = text as NSString
        let matches = widgetPattern.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }
        var result = ""; var last = 0; var index = 0
        for match in matches {
            result += source.substring(with: NSRange(location: last, length: match.range.location - last))
            result += replace(source.substring(with: match.range(at: 1)), index)
            index += 1
            last = match.range.location + match.range.length
        }
        result += source.substring(from: last)
        return result
    }

    /// The series of every chart the reply carries, as currently chosen on its widget, drawn after the message.
    private func chartValues(_ entry: TimelineItem, owner: WidgetOwner) -> [[Float]] {
        let source = entry.text as NSString
        let matches = ShareMessagesView.widgetPattern.matches(in: entry.text, range: NSRange(location: 0, length: source.length))
        var charts: [[Float]] = []
        for (index, match) in matches.enumerated() {
            guard let spec = PocketWidget.parse(source.substring(with: match.range(at: 1))) else { continue }
            let values = spec.values(stored: PocketWidgetStore.read(owner.key(index)))
            if let series = spec.series.first(where: { $0.label == values["数据系列"] }) { charts.append(series.values) }
        }
        return charts
    }

    /// Image parts of a message that name a URL rather than a media reference, as Android `transcriptImageSources`.
    private func transcriptImageSources(_ entry: TimelineItem) -> [String] {
        guard ConversationPresentation.visible(entry) else { return [] }
        return entry.raw["content"].array.compactMap { block -> String? in
            let type = block["type"].string
            guard ["image", "input_image", "image_url"].contains(type), block["mediaId"].isNull, block["status"].isNull else { return nil }
            let url = block["url"].optionalString ?? block["imageUrl"].optionalString ?? block["image_url"].optionalString ?? block["image_url"]["url"].optionalString ?? ""
            return url.isEmpty ? nil : url
        }
    }

    private static func decodeDataImage(_ source: String) -> UIImage? {
        guard let comma = source.firstIndex(of: ","), let data = Data(base64Encoded: String(source[source.index(after: comma)...]), options: .ignoreUnknownCharacters) else { return nil }
        return UIImage(data: data)
    }

    private func generate() {
        busy = true; notice = ""
        let selection = choices.filter { chosen.contains($0.id) }
        let palette = colors
        let withAvatar = avatar
        let projectName = project ? ConversationShortcuts.projectName(chat.cwd) : ""
        let author = model.agentName(chat.agent)
        let chat = self.chat
        Task {
            var rendered: [UIImage] = []
            do {
                let writer = SharePageWriter(colors: palette, project: projectName, author: author)
                for entry in selection {
                    let widget = owner(entry)
                    writer.message(shareBody(entry, owner: widget), user: entry.kind == "userMessage", avatar: withAvatar)
                    if entry.kind == "agentMessage" { for values in chartValues(entry, owner: widget) { writer.chart(values) } }
                    let media = entry.kind == "userMessage" ? entry.media : []
                    for block in media {
                        if let data = try? await model.media(block, in: entry, chat: chat), let picture = UIImage(data: data) { writer.picture(picture) }
                        else { writer.message("图片不可用", user: true, avatar: false) }
                    }
                    for source in transcriptImageSources(entry) {
                        if source.hasPrefix("data:image/"), let picture = ShareMessagesView.decodeDataImage(source) { writer.picture(picture) }
                        else { writer.message("图片不可用", user: entry.kind == "userMessage", avatar: false) }
                    }
                }
                writer.finish()
                rendered = writer.pages
            } catch {
                notice = "图片处理失败"
            }
            if rendered.isEmpty && notice.isEmpty { notice = "图片处理失败" }
            if !rendered.isEmpty { pages = rendered.map { SharePage(image: $0) }; current = 0 }
            busy = false
        }
    }

    private func publish(save: Bool) {
        busy = true; notice = ""
        let images = pages.map { SharePageWriter.redacted($0, color: colors.ink) }
        if save {
            for image in images { UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil) }
            notice = "已保存到相册"
        } else {
            exported = images
            sharing = true
        }
        busy = false
    }
}

/// A square that is filled with a check when chosen; `title` makes the whole row a toggle.
private struct ShareCheck: View {
    @Binding var isOn: Bool
    let title: String?
    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 8) {
                ShareCheckMark(on: isOn)
                if let title { Text(title).pocketText(PType.bodySmall) }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(PocketRowButtonStyle()).accessibilityAddTraits(isOn ? [.isSelected] : [])
            .accessibilityLabel(title ?? "")
    }
}

private struct ShareCheckMark: View {
    let on: Bool
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? PColor.solid : Color.clear)
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(on ? PColor.solid : PColor.inkFaint, lineWidth: 1.5))
            if on { PocketGlyph(icon: "Check", size: 14).foregroundStyle(PColor.onSolid) }
        }.frame(width: 22, height: 22).accessibilityHidden(true)
    }
}

private struct ShareSegmented: View {
    let options: [String]
    @Binding var selection: Int
    var enabled = true
    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, title in
                Button { selection = index } label: {
                    Text(title).pocketText(PType.labelSmall)
                        .foregroundStyle(selection == index ? PColor.onAccentSoft : PColor.inkMuted)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(selection == index ? PColor.accentSoft : Color.clear, in: Capsule())
                }.buttonStyle(PocketRowButtonStyle()).disabled(!enabled)
                    .accessibilityAddTraits(selection == index ? [.isSelected] : [])
            }
        }.padding(4).background(PColor.fill, in: Capsule())
    }
}

/// Native share sheet for a list of page images.
struct PocketImageShare: UIViewControllerRepresentable {
    let images: [UIImage]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: images, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
