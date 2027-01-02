import SwiftUI
import UIKit
import PocketCore

struct MarkdownView: View {
    let text: String
    /// Whose widget a `pocket_ui` block is drawn for; none where the text is not a reply in a conversation.
    var widget: WidgetOwner? = nil
    /// Whether the text is still being written, so a widget block not yet closed waits rather than showing as code.
    var writing = false
    var body: some View {
        let blocks = MarkdownDocument.parse(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { offset, block in
                blockView(block, index: widgetIndex(offset, in: blocks))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    /// The widget number of the block at `offset`: how many `pocket_ui` blocks came before it.
    private func widgetIndex(_ offset: Int, in blocks: [MarkdownBlock]) -> Int {
        var count = 0
        for block in blocks.prefix(offset) {
            if case .code(let language, _) = block, language == "pocket_ui" { count += 1 }
        }
        return count
    }
    /// Whether the fence around `code` is closed: an open fence runs to the end of the text.
    private func fenceClosed(_ code: String, in source: String) -> Bool {
        !source.replacingOccurrences(of: "\r\n", with: "\n").hasSuffix(code)
    }
    @ViewBuilder private func blockView(_ block: MarkdownBlock, index: Int) -> some View {
        switch block {
        case .paragraph(let value): inline(value).pocketText(PType.body)
        case .heading(let level, let value):
            MarkdownInlineText(value, fontSize: level == 1 ? PType.headline.size : level == 2 ? PType.titleLarge.size : PType.title.size).pocketText(level == 1 ? PType.headline : level == 2 ? PType.titleLarge : PType.title)
                .accessibilityAddTraits(.isHeader)
        case .quote(let value):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2).fill(PColor.accent).frame(width: 3)
                MarkdownView(text: value).foregroundStyle(PColor.muted)
            }.fixedSize(horizontal: false, vertical: true)
        case .code(let language, let value):
            if language == "pocket_ui", let widget {
                let spec = PocketWidget.parse(value)
                let closed = fenceClosed(value, in: text)
                if closed, let spec { PocketWidgetCard(owner: widget, index: index, spec: spec) }
                else if closed || !writing { CodeBlock(text: value, language: language) }
                else { WidgetSpinner() }
            } else { CodeBlock(text: value, language: language) }
        case .list(let marker, let value, let depth, let checked):
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                if let checked {
                    Image(pocket: checked ? "checkmark.circle" : "circle").foregroundStyle(checked ? PColor.positive : PColor.muted)
                        .accessibilityLabel(checked ? "已完成" : "未完成")
                } else { Text(["-", "*", "+"].contains(marker) ? "•" : marker).foregroundStyle(PColor.muted).accessibilityHidden(true) }
                inline(value).pocketText(PType.body)
            }.padding(.leading, CGFloat(min(depth, 10)) * 16)
        case .table(let headers, let rows, let alignment):
            MarkdownTable(headers: headers, rows: rows, alignment: alignment)
        case .image(let label, let url): MarkdownImage(label: label, source: url)
        case .math(let formula): MarkdownDisplayMath(formula: formula)
        case .rule: Divider().padding(.vertical, 5)
        }
    }
    private func inline(_ value: String) -> some View {
        MarkdownInlineText(value)
    }
}

private struct MarkdownTable: View {
    let headers: [String]
    let rows: [[String]]
    let alignment: [Int]
    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(headers.indices, id: \.self) { column in
                        cell(headers[column], column: column).fontWeight(.semibold)
                            .background(PColor.fill).accessibilityAddTraits(.isHeader)
                    }
                }
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(headers.indices, id: \.self) { column in
                            cell(rows[row][column], column: column)
                                .background(row.isMultiple(of: 2) ? PColor.surface : PColor.sunken)
                                .accessibilityIdentifier("markdown-cell-\(row)-\(column)")
                        }
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(PColor.line, lineWidth: 0.6))
        }.accessibilityIdentifier("markdown-table")
    }
    private func cell(_ value: String, column: Int) -> some View {
        MarkdownInlineText(value, fontSize: PType.bodySmall.size, alignment: alignment[column] > 0 ? .trailing : alignment[column] == 0 ? .center : .leading)
            .font(PFont.bodySmall).textSelection(.enabled).padding(.horizontal, 12).padding(.vertical, 10)
            .frame(minWidth: 80, maxWidth: 260, alignment: alignment[column] > 0 ? .trailing : alignment[column] == 0 ? .center : .leading)
            // Grid proposes the tallest cell's height to the whole row. Fill it
            // before drawing the background, including beside tall formulae.
            .frame(maxHeight: .infinity, alignment: .top)
            .gridColumnAlignment(alignment[column] > 0 ? .trailing : alignment[column] == 0 ? .center : .leading)
    }
}

private struct MarkdownImage: View {
    let label: String
    let source: String
    var body: some View {
        if let url = URL(string: source), ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
            AsyncImage(url: url) { phase in
                if let image = phase.image { image.resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12)).accessibilityLabel(label.isEmpty ? "图片" : label) }
                else if phase.error != nil { Link(destination: url) { PocketLabel(label.isEmpty ? "打开图片" : label, icon: "photo") }.foregroundStyle(PColor.muted) }
                else { ProgressView().frame(maxWidth: .infinity, minHeight: 100) }
            }
        } else { Text(label.isEmpty ? source : label).foregroundStyle(PColor.muted).textSelection(.enabled) }
    }
}
struct CodeBlock: View {
    let text: String
    var language = "code"
    @State private var copied = false
    @State private var wrap = true
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                codeHeader(compact: false)
                codeHeader(compact: true)
            }.padding(.leading, 14).padding(.trailing, 4)
            if wrap { code.padding(.horizontal, 14).padding(.bottom, 14) }
            else {
                ScrollView(.horizontal) { code.fixedSize(horizontal: true, vertical: false).padding(.horizontal, 14).padding(.bottom, 14) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .background(PColor.sunken, in: RoundedRectangle(cornerRadius: 12)).padding(.vertical, 8)
            .onChange(of: text) { _, _ in copied = false }
            .task(id: copied) {
                guard copied else { return }
                do { try await Task.sleep(for: .milliseconds(1800)); copied = false } catch { }
            }
    }
    private func codeHeader(compact: Bool) -> some View {
        HStack(spacing: 0) {
            Text(language == "code" || language.isEmpty ? "代码" : language).pocketText(PType.labelSmall).lineLimit(1)
            Spacer(minLength: 8)
            Button { wrap.toggle() } label: {
                HStack(spacing: 6) {
                    PocketGlyph(icon: "WrapText", size: 18)
                    if !compact { Text("自动换行").font(PFont.labelSmall) }
                }.padding(.horizontal, 10).frame(minHeight: 48)
                    .foregroundStyle(wrap ? PColor.ink : PColor.muted)
            }.buttonStyle(PocketRowButtonStyle()).accessibilityLabel("自动换行").accessibilityAddTraits(wrap ? [.isSelected] : [])
            Button { UIPasteboard.general.string = text; copied = true } label: {
                Group {
                    if compact { PocketGlyph(icon: copied ? "Check" : "ContentCopy", size: 24).frame(width: 48, height: 48) }
                    else { Text(copied ? "已复制" : "复制代码").font(PFont.labelSmall).padding(.horizontal, 12).frame(minHeight: 48) }
                }
            }.buttonStyle(PocketRowButtonStyle()).accessibilityLabel(copied ? "已复制" : "复制代码")
        }.foregroundStyle(PColor.muted)
    }
    private var code: some View {
        Group {
            if language == "diff" || language == "patch" {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                        Text(line.isEmpty ? " " : line).foregroundStyle(line.hasPrefix("+") ? PColor.positive : line.hasPrefix("-") ? PColor.danger : PColor.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else { highlighted.frame(maxWidth: .infinity, alignment: .leading) }
        }.font(PFont.mono).lineSpacing(max(0, PType.bodySmall.lineHeight - PType.bodySmall.size * 1.326))
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
    private var highlighted: Text {
        // Token boundaries, rather than repeated substitutions, keep comments
        // and quoted text from being recoloured as keywords while streaming.
        let hashComments = ["python", "py", "bash", "sh", "shell", "ruby", "yaml", "yml", "toml"].contains(language.lowercased())
        let comment = hashComments ? "#[^\\n]*" : #"//[^\n]*|/\*[\s\S]*?\*/"#
        let pattern = comment + #"|"(?:\\.|[^"\\])*"?|'(?:\\.|[^'\\])*'?|\b\d+(?:\.\d+)?\b|\b[A-Za-z_][A-Za-z_0-9]*\b"#
        guard text.utf16.count < 100_000, let expression = try? NSRegularExpression(pattern: pattern) else { return Text(text) }
        let keywords: Set<String> = ["let", "var", "const", "func", "fn", "function", "class", "struct", "enum", "protocol", "interface", "extension", "import", "from", "return", "throw", "throws", "try", "catch", "if", "else", "guard", "switch", "case", "default", "for", "while", "in", "of", "break", "continue", "async", "await", "public", "private", "static", "final", "new", "def", "self", "mut", "use", "pub", "impl", "match", "true", "false", "null", "nil", "None", "True", "False"]
        var output = Text(""), cursor = text.startIndex
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            output = output + Text(String(text[cursor..<range.lowerBound]))
            let token = String(text[range]); let color: Color
            if token.hasPrefix("//") || token.hasPrefix("/*") || (hashComments && token.hasPrefix("#")) { color = PColor.muted }
            else if token.hasPrefix("\"") || token.hasPrefix("'") { color = PColor.positive }
            else if token.first?.isNumber == true { color = PColor.warning }
            else { color = keywords.contains(token) ? PColor.accent : PColor.ink }
            output = output + Text(token).foregroundColor(color); cursor = range.upperBound
        }
        return output + Text(String(text[cursor...]))
    }
}
