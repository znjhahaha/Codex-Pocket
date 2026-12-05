import Foundation

/// Android AssistantAttachments.kt: content sniffing, four files, UTF-8 text or PNG/JPEG/WebP.
public enum AssistantAttachments {
    public static func captured(_ data: Data, name: String, id: String = UUID().uuidString) throws -> DraftAttachment {
        guard !data.isEmpty, data.count <= 8 * 1024 * 1024, UUID(uuidString: id) != nil else { throw PocketError.unavailable("图片需小于 8 MiB") }
        let bytes = [UInt8](data.prefix(12))
        let mime: String
        if bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) { mime = "image/png" }
        else if bytes.starts(with: [255, 216, 255]) { mime = "image/jpeg" }
        else if bytes.count >= 12, String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF", String(bytes: bytes[8..<12], encoding: .ascii) == "WEBP" { mime = "image/webp" }
        else { _ = try text(data); mime = "text/plain" }
        let safeName = String(name.unicodeScalars.map { Character($0.value < 32 ? " " : String($0)) }.prefix(128)).trimmingCharacters(in: .whitespacesAndNewlines)
        return DraftAttachment(id: id, input: ["type": "assistantLocal", "mime": .string(mime)], name: safeName.isEmpty ? "附件" : safeName)
    }
    public static func text(_ data: Data) throws -> String {
        guard (1...256 * 1024).contains(data.count), let text = String(data: data, encoding: .utf8),
              !text.unicodeScalars.contains(where: { $0.value == 0 || (1...8).contains($0.value) || (14...31).contains($0.value) }) else {
            throw PocketError.unavailable("文本附件需为 256 KiB 以内的 UTF-8 文件")
        }
        return text
    }
    public static func validate(_ items: [DraftAttachment]) throws {
        guard items.count <= 4, Set(items.map(\.id)).count == items.count else { throw PocketError.unavailable("每条消息最多 4 个不同附件") }
    }
    public static func file(root: URL, id: String) throws -> URL {
        guard UUID(uuidString: id) != nil else { throw PocketError.storage("assistant_attachment_id") }
        return root.appendingPathComponent("assistant-attachments", isDirectory: true).appendingPathComponent(id)
    }
}
