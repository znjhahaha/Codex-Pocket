import SwiftUI
import PocketCore

struct MarkdownView: View {
    let text: String
    struct Block: Identifiable { let id: Int; let kind: String; let text: String }
    private var blocks: [Block] {
        var result: [Block] = [], lines: [String] = [], fence: String?
        func flush(_ kind: String) { if !lines.isEmpty { result.append(Block(id: result.count, kind: kind, text: lines.joined(separator: "\n"))); lines = [] } }
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("```") {
                if let kind = fence { flush(kind); fence = nil } else { flush("text"); fence = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces).isEmpty ? "code" : String(line.dropFirst(3)) }
            } else if fence != nil { lines.append(line) }
            else if line.isEmpty { flush("text") }
            else { lines.append(line) }
        }
        flush(fence ?? "text"); return result
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(blocks) { block in
                if block.kind != "text" { CodeBlock(text: block.text, language: block.kind) }
                else if block.text.hasPrefix("# ") { Text(String(block.text.dropFirst(2))).font(.title2.weight(.semibold)).textSelection(.enabled) }
                else if block.text.hasPrefix("## ") { Text(String(block.text.dropFirst(3))).font(.title3.weight(.semibold)).textSelection(.enabled) }
                else if block.text.hasPrefix("### ") { Text(String(block.text.dropFirst(4))).font(.headline).textSelection(.enabled) }
                else if block.text.hasPrefix("> ") {
                    HStack(alignment: .top, spacing: 12) { RoundedRectangle(cornerRadius: 2).fill(PColor.accent).frame(width: 3); inline(block.text.replacingOccurrences(of: "(?m)^> ?", with: "", options: .regularExpression)).foregroundStyle(PColor.muted) }.fixedSize(horizontal: false, vertical: true)
                } else if block.text.contains("|---") || block.text.contains("| ---") { ScrollView(.horizontal) { Text(block.text).font(.system(.footnote, design: .monospaced)).textSelection(.enabled) } }
                else { inline(block.text) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func inline(_ value: String) -> some View {
        Text((try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(value)).font(.body).lineSpacing(5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}
struct CodeBlock: View {
    let text: String
    var language = "code"
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { Text(language == "code" ? "代码" : language).font(.caption.weight(.medium)); Spacer(); Button { UIPasteboard.general.string = text; copied = true } label: { Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc").font(.caption) }.frame(minHeight: 44) }.foregroundStyle(PColor.muted).padding(.horizontal, 12)
            Divider()
            ScrollView(.horizontal) {
                if language == "diff" || language == "patch" {
                    VStack(alignment: .leading, spacing: 2) { ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in Text(line.isEmpty ? " " : line).foregroundStyle(line.hasPrefix("+") ? PColor.positive : line.hasPrefix("-") ? PColor.danger : PColor.ink) } }.font(.system(.footnote, design: .monospaced)).padding(12).textSelection(.enabled)
                } else { Text(text).font(.system(.footnote, design: .monospaced)).padding(12).textSelection(.enabled) }
            }
        }.background(PColor.sunken, in: RoundedRectangle(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).stroke(PColor.line, lineWidth: 0.6))
    }
}

struct RemoteMediaView: View {
    @EnvironmentObject private var model: PocketModel
    let media: JSON
    @State private var image: UIImage?
    @State private var failure: String?
    @State private var attempt = 0
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12)).accessibilityLabel("对话图片") }
            else if let failure { Button { attempt += 1 } label: { Label(failure, systemImage: "photo") }.frame(minHeight: 44) }
            else { ProgressView().frame(height: 140) }
        }.task(id: attempt) {
            do { let data = try await model.media(media); guard let decoded = UIImage(data: data) else { throw PocketError.protocolFailure("image_decode") }; image = decoded }
            catch { failure = "图片暂不可用，轻点重试" }
        }
    }
}
