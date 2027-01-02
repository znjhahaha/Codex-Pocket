import SwiftUI
import UIKit
import PocketCore

/// AttachmentPreview.kt: the files a user message carries, as chips above its bubble. Up to two stay inline; more fold
/// into one expandable summary so the request stays readable.

private let transcriptImageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp"]
private let transcriptCodeExtensions: Set<String> = ["kt", "kts", "rs", "py", "js", "ts", "tsx", "java", "c", "cpp", "h", "json", "yaml", "toml", "xml", "sh", "ps1"]

/// The extension after the last dot, lowercased; empty when the name has none.
private func attachmentExtension(_ name: String) -> String {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
    return String(name[name.index(after: dot)...]).lowercased()
}

func attachmentBaseName(_ path: String) -> String {
    let slash = path.lastIndex(of: "/") ?? path.lastIndex(of: "\\")
    guard let slash else { return path }
    return String(path[path.index(after: slash)...])
}

func looksLikeImage(_ file: MentionedFile) -> Bool {
    let name = file.name.isEmpty ? file.path : file.name
    return file.image || transcriptImageExtensions.contains(attachmentExtension(name))
}

func attachmentTypeIcon(_ file: MentionedFile) -> String {
    if looksLikeImage(file) { return "Image" }
    let name = file.name.isEmpty ? file.path : file.name
    return transcriptCodeExtensions.contains(attachmentExtension(name)) ? "Code" : "Description"
}

/// Middle ellipsis that keeps the extension and the end of the stem, so report_v2.docx and report_v2.pdf stay
/// distinguishable. Wide (CJK) characters count double against a chip-sized budget. Measured in UTF-16 units, as Kotlin does.
func attachmentChipName(_ name: String, budget: Int = 30) -> String {
    let units = Array(name.utf16)
    func width(_ unit: UInt16) -> Int { unit >= 0x2E80 ? 2 : 1 }
    if units.reduce(0, { $0 + width($1) }) <= budget { return name }
    var dot = units.count
    if let last = units.lastIndex(of: 0x2E), last > 0, (2...8).contains(units.count - last) { dot = last }
    let ext = Array(units[dot...])
    let stem = Array(units[..<dot])
    var room = budget - ext.reduce(0) { $0 + width($1) } - 1
    let tailRoom = room / 3
    var tail: [UInt16] = []
    var tailWidth = 0
    for unit in stem.reversed() {
        if tailWidth + width(unit) > tailRoom { break }
        tail.insert(unit, at: 0)
        tailWidth += width(unit)
    }
    room -= tailWidth
    var head: [UInt16] = []
    var headWidth = 0
    for unit in stem {
        if headWidth + width(unit) > room { break }
        head.append(unit)
        headWidth += width(unit)
    }
    return String(decoding: head, as: UTF16.self) + "…" + String(decoding: tail, as: UTF16.self) + String(decoding: ext, as: UTF16.self)
}

struct AttachmentChips: View {
    let key: String
    let files: [MentionedFile]
    let alignEnd: Bool
    let onPreview: ((String) -> Void)?
    @State private var open = false
    @State private var detailsPath: String?
    private var motion = PocketMotionPolicy()

    init(key: String, files: [MentionedFile], alignEnd: Bool = false, onPreview: ((String) -> Void)? = nil) {
        self.key = key
        self.files = files
        self.alignEnd = alignEnd
        self.onPreview = onPreview
    }

    private var grouped: Bool { files.count > 2 }
    private var detailShown: Binding<Bool> {
        Binding(get: { detailsPath != nil }, set: { if !$0 { detailsPath = nil } })
    }

    var body: some View {
        VStack(alignment: alignEnd ? .trailing : .leading, spacing: 6) {
            if grouped {
                let images = files.allSatisfy(looksLikeImage)
                Button {
                    withAnimation(motion.animation(PocketMotion.unfold)) { open.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        PocketGlyph(icon: images ? "Image" : "Description", size: 15).foregroundStyle(PColor.inkMuted)
                        Text(images ? "\(files.count) 张图片" : "\(files.count) 个附件").pocketText(PType.labelSmall).lineLimit(1)
                        PocketGlyph(icon: "KeyboardArrowDown", size: 15)
                            .rotationEffect(.degrees(open ? 180 : 0)).foregroundStyle(PColor.inkMuted)
                    }.padding(.horizontal, 10).padding(.vertical, 7)
                        .background(PColor.fill, in: Capsule())
                        .frame(minHeight: 32)
                        .contentShape(Capsule())
                }.buttonStyle(.plain)
                    .accessibilityValue(open ? "已展开" : "已收起")
                    .accessibilityIdentifier("desktop-images-toggle")
            }
            if !grouped || open {
                AttachmentFlowLayout(spacing: 6, alignEnd: alignEnd) {
                    ForEach(Array(files.enumerated()), id: \.offset) { _, file in
                        chip(file)
                    }
                }.transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .pocketDialog(
            detailsPath.map { attachmentBaseName($0) } ?? "",
            isPresented: detailShown,
            confirm: "复制完整路径",
            message: detailsPath ?? "",
            dismissLabel: onPreview == nil ? nil : "只读预览",
            onConfirm: {
                if let path = detailsPath { UIPasteboard.general.string = path }
                detailsPath = nil
            }
        )
    }

    private func chip(_ file: MentionedFile) -> some View {
        let path = file.path.isEmpty ? file.name : file.path
        let name = file.name.isEmpty ? attachmentBaseName(file.path) : file.name
        let label = name.isEmpty ? "图片" : attachmentChipName(name)
        return Button {
            if let onPreview, !file.path.isEmpty { onPreview(file.path) } else { detailsPath = path }
        } label: {
            HStack(spacing: 6) {
                PocketGlyph(icon: attachmentTypeIcon(file), size: 15).foregroundStyle(PColor.inkMuted)
                Text(label).pocketText(PType.labelSmall).lineLimit(1).truncationMode(.tail)
            }
            .padding(.leading, 10).padding(.trailing, 12).padding(.vertical, 7)
            .frame(minHeight: 32)
            .background(PColor.fill.opacity(0.7), in: RoundedRectangle(cornerRadius: PRadii.chip, style: .circular))
            .frame(maxWidth: 240, alignment: .leading)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityIdentifier("attachment-chip:" + path)
            .contextMenu {
                Button {
                    UIPasteboard.general.string = path
                } label: { Label { Text("复制完整路径") } icon: { Image(pocket: "ContentCopy") } }
            }
    }
}

/// Wraps chips onto as many lines as they need; right-aligned rows for the reader's own messages.
private struct AttachmentFlowLayout: Layout {
    var spacing: CGFloat = 6
    var alignEnd = false

    private struct Row {
        var items: [(index: Int, width: CGFloat, height: CGFloat)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let limit = proposal.width ?? .infinity
        let rows = arrange(subviews, limit: limit)
        let height = rows.reduce(CGFloat.zero) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * spacing
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: limit.isFinite ? limit : width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews, limit: bounds.width)
        var y = bounds.minY
        for row in rows {
            var x = alignEnd ? bounds.maxX - row.width : bounds.minX
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: item.width, height: item.height))
                x += item.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(_ subviews: Subviews, limit: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let width = min(size.width, limit.isFinite ? limit : size.width)
            if !row.items.isEmpty && row.width + spacing + width > limit {
                rows.append(row)
                row = Row()
            }
            if !row.items.isEmpty { row.width += spacing }
            row.items.append((index: index, width: width, height: size.height))
            row.width += width
            row.height = max(row.height, size.height)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}
