import SwiftUI
import Foundation
import PocketCore

/// CodeCommentCards.kt: review comments a desktop agent writes beside its answer, as cards that open one at a time,
/// and the same cards inside tool output, where the prose around them is not Markdown.

/// How many comments a group shows before it offers the rest.
private let visibleComments = 3

/// A group of review comments: how many there are, the first three, and a way to show the rest. A row's file opens the
/// source only where the caller can read the workspace; a URI is never opened.
struct CodeCommentGroup: View {
    let comments: [CodeComment]
    let onOpenFile: ((String) -> Void)?
    @State private var showAll = false
    private var motion = PocketMotionPolicy()

    init(comments: [CodeComment], onOpenFile: ((String) -> Void)? = nil) {
        self.comments = comments
        self.onOpenFile = onOpenFile
    }

    private var remaining: Int { comments.count - visibleComments }

    var body: some View {
        let names = CodeComments.fileLabels(comments)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                PocketGlyph(icon: "ChatBubbleOutline", size: 16).foregroundStyle(PColor.inkMuted)
                Text("\(comments.count) 条评论").pocketText(PType.label)
            }.padding(.horizontal, 12).padding(.vertical, 9)
            ForEach(Array(comments.prefix(visibleComments).enumerated()), id: \.offset) { index, comment in
                CodeCommentDivider()
                CodeCommentRow(comment: comment, fileLabel: fileLabel(names, index), onOpenFile: onOpenFile)
            }
            if remaining > 0 {
                if showAll {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(comments.enumerated()).filter { $0.offset >= visibleComments }, id: \.offset) { index, comment in
                            CodeCommentDivider()
                            CodeCommentRow(comment: comment, fileLabel: fileLabel(names, index), onOpenFile: onOpenFile)
                        }
                    }.transition(.opacity.combined(with: .move(edge: .top)))
                }
                CodeCommentDivider()
                Button {
                    withAnimation(motion.animation(PocketMotion.unfold)) { showAll.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text(showAll ? "收起评论" : "再显示 \(remaining) 条评论").pocketText(PType.labelSmall)
                        PocketGlyph(icon: "ExpandMore", size: 16).rotationEffect(.degrees(showAll ? 180 : 0))
                    }.foregroundStyle(PColor.solid)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .frame(minHeight: PSpace.touch)
                        .contentShape(Rectangle())
                }.buttonStyle(PocketRowButtonStyle())
                    .padding(.horizontal, 4)
                    .accessibilityValue(showAll ? "已展开" : "已收起")
                    .accessibilityIdentifier("code-comment-more")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .background(PColor.surface, in: RoundedRectangle(cornerRadius: PRadii.card, style: .circular))
            .overlay(RoundedRectangle(cornerRadius: PRadii.card, style: .circular)
                .strokeBorder(PColor.line, lineWidth: 1).allowsHitTesting(false))
            .clipShape(RoundedRectangle(cornerRadius: PRadii.card, style: .circular))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("code-comment-group")
    }

    private func fileLabel(_ names: [String], _ index: Int) -> String {
        names.indices.contains(index) ? names[index] : comments[index].file
    }
}

/// One comment: its priority and title open it, its file opens the source where the app can read it, and its body is
/// selectable prose, never another comment parser.
private struct CodeCommentRow: View {
    let comment: CodeComment
    let fileLabel: String
    let onOpenFile: ((String) -> Void)?
    @State private var expanded = false
    private var motion = PocketMotionPolicy()

    init(comment: CodeComment, fileLabel: String, onOpenFile: ((String) -> Void)?) {
        self.comment = comment
        self.fileLabel = fileLabel
        self.onOpenFile = onOpenFile
    }

    private var open: ((String) -> Void)? {
        guard let onOpenFile, !comment.file.contains("://") else { return nil }
        return onOpenFile
    }

    private var baseName: String {
        guard let slash = fileLabel.lastIndex(of: "/") else { return fileLabel }
        return String(fileLabel[fileLabel.index(after: slash)...])
    }

    private var folder: String? {
        guard let slash = fileLabel.lastIndex(of: "/") else { return nil }
        let value = String(fileLabel[..<slash])
        return value.isEmpty ? nil : value
    }

    private var fileAccessibilityLabel: String {
        var label = "查看源文件：" + fileLabel
        if let lines = comment.lines { label += " \(lines)" }
        return label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(motion.animation(PocketMotion.unfold)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    if let priority = comment.priority { CodeCommentPriorityBadge(priority: priority) }
                    Text(comment.title).pocketText(PType.label)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    PocketGlyph(icon: "ExpandMore", size: 16).rotationEffect(.degrees(expanded ? 180 : 0))
                        .foregroundStyle(PColor.inkMuted.opacity(0.8))
                }.padding(.horizontal, 12).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, minHeight: PSpace.touch, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(PocketRowButtonStyle())
                .accessibilityValue(expanded ? "评论已展开" : "评论已收起")
                .accessibilityIdentifier("code-comment-toggle")
            fileRow
            if expanded {
                Text(comment.body).pocketText(PType.bodySmall)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12).padding(.trailing, 12).padding(.bottom, 12)
                    .accessibilityIdentifier("code-comment-body")
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    @ViewBuilder private var fileRow: some View {
        let open = self.open
        let ink: Color = open == nil ? PColor.inkMuted : PColor.solid
        let content = HStack(spacing: 6) {
            PocketGlyph(icon: "Description", size: 14).foregroundStyle(ink)
            VStack(alignment: .leading, spacing: 0) {
                // Spend the scarce width on the basename; the disambiguating parent gives way first.
                Text(baseName).pocketText(PType.labelSmall).foregroundStyle(ink)
                    .lineLimit(2).truncationMode(.tail)
                if let folder {
                    Text(folder).pocketText(PType.caption).foregroundStyle(PColor.inkMuted)
                        .lineLimit(1).truncationMode(.middle)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let lines = comment.lines {
                Text(lines).pocketText(PType.caption).foregroundStyle(PColor.inkMuted)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false).layoutPriority(1)
            }
        }
        if let open {
            Button { open(comment.file) } label: {
                content.padding(.horizontal, 12).padding(.bottom, 7)
                    .frame(maxWidth: .infinity, minHeight: PSpace.touch, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(PocketRowButtonStyle())
                .accessibilityLabel(fileAccessibilityLabel)
                .accessibilityIdentifier("code-comment-file")
        } else {
            content.padding(.leading, 12).padding(.trailing, 12).padding(.bottom, 7)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("code-comment-file")
        }
    }
}

/// PBadge: a priority as a small status label; 0 and 1 are danger, 2 warns, 3 is a plain fact.
private struct CodeCommentPriorityBadge: View {
    let priority: Int
    private var fill: Color {
        switch priority {
        case 0, 1: return PColor.dangerSoft
        case 2: return PColor.warningSoft
        default: return PColor.fillStrong
        }
    }
    private var ink: Color {
        switch priority {
        case 0, 1: return PColor.onDangerSoft
        case 2: return PColor.warning
        default: return PColor.inkMuted
        }
    }
    var body: some View {
        Text("P\(priority)").pocketText(PType.labelSmall).foregroundStyle(ink).lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(fill, in: RoundedRectangle(cornerRadius: PRadii.chip, style: .circular))
    }
}

private struct CodeCommentDivider: View {
    var body: some View {
        Rectangle().fill(PColor.line).frame(height: 1)
    }
}

/// The same comment cards in text that is not Markdown, such as tool output: prose is drawn by the caller, cards by
/// the group above. Text with no comment in it is handed to `prose` as it stands; prose between cards loses its
/// surrounding newlines.
struct CodeCommentPlainText<Prose: View>: View {
    let parts: [CodeCommentPart]
    let onOpenFile: ((String) -> Void)?
    let prose: (String) -> Prose
    private let trimsProse: Bool

    init(parts: [CodeCommentPart], onOpenFile: ((String) -> Void)? = nil, @ViewBuilder prose: @escaping (String) -> Prose) {
        self.parts = parts
        self.onOpenFile = onOpenFile
        self.prose = prose
        self.trimsProse = true
    }

    init(text: String, onOpenFile: ((String) -> Void)? = nil, @ViewBuilder prose: @escaping (String) -> Prose) {
        let split = CodeComments.split(text)
        self.parts = split ?? [CodeCommentPart.prose(text)]
        self.onOpenFile = onOpenFile
        self.prose = prose
        self.trimsProse = split != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                partView(part)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func partView(_ part: CodeCommentPart) -> some View {
        switch part {
        case .prose(let text):
            prose(trimsProse ? text.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n")) : text)
        case .group(let comments):
            CodeCommentGroup(comments: comments, onOpenFile: onOpenFile)
        }
    }
}
