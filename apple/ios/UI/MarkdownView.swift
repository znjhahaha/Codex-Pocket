import SwiftUI
import UIKit
import PocketCore

struct MarkdownView: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(MarkdownDocument.parse(text).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    @ViewBuilder private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .paragraph(let value): inline(value).font(.body)
        case .heading(let level, let value):
            inline(value).font(level == 1 ? .title2.weight(.semibold) : level == 2 ? .title3.weight(.semibold) : .headline)
                .accessibilityAddTraits(.isHeader)
        case .quote(let value):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2).fill(PColor.accent).frame(width: 3)
                MarkdownView(text: value).foregroundStyle(PColor.muted)
            }.fixedSize(horizontal: false, vertical: true)
        case .code(let language, let value): CodeBlock(text: value, language: language)
        case .list(let marker, let value, let depth, let checked):
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                if let checked {
                    Image(pocket: checked ? "checkmark.circle" : "circle").foregroundStyle(checked ? PColor.positive : PColor.muted)
                        .accessibilityLabel(checked ? "已完成" : "未完成")
                } else { Text(["-", "*", "+"].contains(marker) ? "•" : marker).foregroundStyle(PColor.muted).accessibilityHidden(true) }
                inline(value)
            }.padding(.leading, CGFloat(min(depth, 10)) * 16)
        case .table(let headers, let rows, let alignment):
            MarkdownTable(headers: headers, rows: rows, alignment: alignment)
        case .image(let label, let url): MarkdownImage(label: label, source: url)
        case .rule: Divider().padding(.vertical, 5)
        }
    }
    private func inline(_ value: String) -> some View {
        Text((try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(value)).lineSpacing(5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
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
                        }
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(PColor.line, lineWidth: 0.6))
        }.accessibilityIdentifier("markdown-table")
    }
    private func cell(_ value: String, column: Int) -> some View {
        Text((try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(value))
            .font(.subheadline).textSelection(.enabled).padding(.horizontal, 12).padding(.vertical, 10)
            .frame(minWidth: 80, maxWidth: 260, alignment: alignment[column] > 0 ? .trailing : alignment[column] == 0 ? .center : .leading)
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
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { Text(language == "code" ? "代码" : language).font(.caption.weight(.medium)); Spacer(); Button { UIPasteboard.general.string = text; copied = true } label: { PocketLabel(copied ? "已复制" : "复制", icon: copied ? "checkmark" : "doc.on.doc").font(.caption) }.frame(minHeight: 44) }.foregroundStyle(PColor.muted).padding(.horizontal, 12)
            Divider()
            ScrollView(.horizontal) {
                if language == "diff" || language == "patch" {
                    VStack(alignment: .leading, spacing: 2) { ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in Text(line.isEmpty ? " " : line).foregroundStyle(line.hasPrefix("+") ? PColor.positive : line.hasPrefix("-") ? PColor.danger : PColor.ink) } }.font(.system(.footnote, design: .monospaced)).padding(12).textSelection(.enabled)
                } else { highlighted.font(.system(.footnote, design: .monospaced)).padding(12).textSelection(.enabled) }
            }
        }.background(PColor.sunken, in: RoundedRectangle(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).stroke(PColor.line, lineWidth: 0.6))
            .onChange(of: text) { _, _ in copied = false }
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

struct RemoteMediaView: View {
    @EnvironmentObject private var model: PocketModel
    let media: JSON
    let item: TimelineItem
    var chat: Chat? = nil
    @State private var image: UIImage?
    @State private var failure: String?
    @State private var attempt = 0
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12)).accessibilityLabel("对话图片") }
            else if let failure { Button { attempt += 1 } label: { Label(failure, systemImage: "photo") }.frame(minHeight: 44) }
            else { ProgressView().frame(height: 140) }
        }.task(id: attempt) {
            do {
                failure = nil
                let data = try await model.media(media, in: item, chat: chat)
                try Task.checkCancellation()
                guard let decoded = UIImage(data: data) else { throw PocketError.protocolFailure("image_decode") }; image = decoded
            }
            catch is CancellationError { }
            catch { if !Task.isCancelled { failure = "图片暂不可用，轻点重试" } }
        }
    }
}
