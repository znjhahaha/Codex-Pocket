import Foundation
import CSQLite

public struct DraftSnapshot: Equatable, Sendable {
    public var text: String
    public var revision: UInt64
    public var references: [ReferenceSpan]
    public init(text: String = "", revision: UInt64 = 0, references: [ReferenceSpan] = []) {
        self.text = text; self.revision = revision; self.references = ReferenceDraft(text: text, spans: references).spans
    }
}

public enum DeliveryState: String, Codable, Sendable { case waiting, submitted, accepted, rejected, unknown, cancelled
    public var unresolved: Bool { self == .submitted || self == .unknown }
}
public struct OutboxEntry: Codable, Identifiable, Sendable {
    public var id: String
    public var computer: String
    public var scope: String
    public var method: String
    public var params: JSON
    public var draft: String
    public var state: DeliveryState
    public var created: Date
    public var result: JSON?
    public var draftRevision: UInt64?
    public var attachmentIDs: Set<String>?
    public init(computer: String, scope: String, action: WireAction, draft: String = "", id: String = UUID().uuidString, draftRevision: UInt64? = nil, attachmentIDs: Set<String>? = nil) {
        self.id = id; self.computer = computer; self.scope = scope; method = action.method; params = action.params
        self.draft = draft; state = .waiting; created = Date(); self.draftRevision = draftRevision; self.attachmentIDs = attachmentIDs
    }
}

/// One SQLite connection per process, serialized by this actor. WAL coordinates app and extensions.
public actor PocketStore {
    private var database: OpaquePointer?
    public let root: URL
    public init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        guard sqlite3_open_v2(root.appendingPathComponent("pocket.sqlite").path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if let handle { sqlite3_close(handle) }; throw PocketError.storage("open")
        }
        database = handle
        sqlite3_busy_timeout(handle, 5000)
        let schema = """
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=FULL;
        CREATE TABLE IF NOT EXISTS records(bucket TEXT NOT NULL, key TEXT NOT NULL, value BLOB NOT NULL, PRIMARY KEY(bucket,key));
        CREATE TABLE IF NOT EXISTS outbox(id TEXT PRIMARY KEY, computer TEXT NOT NULL, scope TEXT NOT NULL, state TEXT NOT NULL, value BLOB NOT NULL);
        CREATE INDEX IF NOT EXISTS outbox_scope ON outbox(computer,scope,state);
        CREATE TABLE IF NOT EXISTS notes(id INTEGER PRIMARY KEY AUTOINCREMENT, value BLOB NOT NULL);
        PRAGMA user_version=1;
        """
        guard sqlite3_exec(handle, schema, nil, nil, nil) == SQLITE_OK else { sqlite3_close(handle); database = nil; throw PocketError.storage("schema") }
    }
    deinit { if let database { sqlite3_close(database) } }
    // Tests close every owned connection before removing a fixture directory.
    // Unlinking a live WAL database violates SQLite's file-identity contract.
    func close() throws {
        guard let handle = database else { return }
        guard sqlite3_close(handle) == SQLITE_OK else { throw PocketError.storage("close") }
        database = nil
    }
    private func statement(_ sql: String, _ args: [String] = []) throws -> OpaquePointer {
        var result: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &result, nil) == SQLITE_OK, let result else { throw PocketError.storage("prepare") }
        for (index, value) in args.enumerated() {
            let status = value.withCString { sqlite3_bind_text(result, Int32(index + 1), $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            if status != SQLITE_OK { sqlite3_finalize(result); throw PocketError.storage("bind") }
        }
        return result
    }
    private func execute(_ sql: String, _ args: [String] = []) throws {
        let stmt = try statement(sql, args); defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw PocketError.storage("write") }
    }
    private func rows(_ sql: String, _ args: [String] = []) throws -> [Data] {
        let stmt = try statement(sql, args); defer { sqlite3_finalize(stmt) }
        var result: [Data] = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { return result }
            guard step == SQLITE_ROW, let ptr = sqlite3_column_blob(stmt, 0) else { throw PocketError.storage("read") }
            result.append(Data(bytes: ptr, count: Int(sqlite3_column_bytes(stmt, 0))))
        }
    }
    private func encode<T: Encodable>(_ value: T) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }
    public func put<T: Encodable & Sendable>(_ value: T, bucket: String, key: String) throws {
        try execute("INSERT INTO records(bucket,key,value) VALUES(?,?,?) ON CONFLICT(bucket,key) DO UPDATE SET value=excluded.value", [bucket, key, encode(value)])
    }
    public func get<T: Decodable & Sendable>(_ type: T.Type, bucket: String, key: String) throws -> T? {
        try rows("SELECT value FROM records WHERE bucket=? AND key=?", [bucket, key]).first.map { try JSONDecoder().decode(type, from: $0) }
    }
    public func remove(bucket: String, key: String) throws { try execute("DELETE FROM records WHERE bucket=? AND key=?", [bucket, key]) }
    /// History is a cache. Scope deletion to one computer, preserving drafts,
    /// pending commands, notes, attachments and every other computer's records.
    public func clearHistory(computer: String) throws {
        let prefix = try JSON.array([.string(computer)]).encoded().dropLast() + ","
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("DELETE FROM records WHERE bucket IN ('timeline','reading') AND substr(key,1,length(?))=?", [String(prefix),String(prefix)])
            try execute("DELETE FROM records WHERE bucket='chats' AND key=?", [computer])
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    private func attachmentDraft(scope: String) throws -> AttachmentDraft {
        var draft: AttachmentDraft
        if let saved = try get(AttachmentDraft.self, bucket: "attachmentDraft", key: scope) { draft = saved }
        else {
            let inputs = try get([JSON].self, bucket: "attachments", key: scope) ?? []
            let names = try get([String].self, bucket: "attachmentNames", key: scope) ?? []
            draft = AttachmentDraft(items: inputs.enumerated().map { index, input in
                DraftAttachment(input: input, name: names.indices.contains(index) ? names[index] : "附件")
            })
            try put(draft, bucket: "attachmentDraft", key: scope)
            try remove(bucket: "attachments", key: scope); try remove(bucket: "attachmentNames", key: scope)
        }
        // A crash may follow receipt persistence but precede composer cleanup.
        // Local accepted receipts suffice; reopening offline must also consume them.
        let accepted = try rows("SELECT value FROM outbox WHERE scope=? AND state='accepted'", [scope])
            .map { try JSONDecoder().decode(OutboxEntry.self, from: $0) }
        let ids = accepted.reduce(into: Set<String>()) { $0.formUnion($1.attachmentIDs ?? []) }
        if !ids.isSubset(of: draft.consumed) {
            draft.consume(ids); try put(draft, bucket: "attachmentDraft", key: scope)
        }
        return draft
    }
    public func readAttachmentDraft(scope: String) throws -> AttachmentDraft {
        try execute("BEGIN IMMEDIATE")
        do {
            let saved = try attachmentDraft(scope: scope)
            try execute("COMMIT"); return saved
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func saveAttachmentDraft(_ draft: AttachmentDraft, scope: String) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            let saved = try attachmentDraft(scope: scope)
            if draft.revision >= saved.revision {
                var admitted = draft
                admitted.consume(saved.consumed)
                try put(admitted, bucket: "attachmentDraft", key: scope)
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func consumeAttachments(scope: String, ids: Set<String>) throws {
        guard !ids.isEmpty else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            var saved = try attachmentDraft(scope: scope)
            saved.consume(ids)
            // Receipts do not advance the user's edit revision. A concurrent
            // new selection keeps its identity; late saves filter the sent IDs.
            try put(saved, bucket: "attachmentDraft", key: scope)
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func insertAttachment(_ item: DraftAttachment, scope: String) throws -> AttachmentDraft {
        try execute("BEGIN IMMEDIATE")
        do {
            var saved = try attachmentDraft(scope: scope)
            if !saved.consumed.contains(item.id), !saved.items.contains(where: { $0.id == item.id }) {
                saved.items.append(item); saved.revision &+= 1
                try put(saved, bucket: "attachmentDraft", key: scope)
            }
            try execute("COMMIT"); return saved
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func enqueue(_ entry: OutboxEntry) throws {
        try execute("INSERT INTO outbox(id,computer,scope,state,value) VALUES(?,?,?,?,?)", [entry.id, entry.computer, entry.scope, entry.state.rawValue, encode(entry)])
    }
    public func outbox(computer: String) throws -> [OutboxEntry] {
        try rows("SELECT value FROM outbox WHERE computer=? ORDER BY rowid", [computer]).map { try JSONDecoder().decode(OutboxEntry.self, from: $0) }
    }
    public func entry(_ id: String) throws -> OutboxEntry? {
        try rows("SELECT value FROM outbox WHERE id=?", [id]).first.map { try JSONDecoder().decode(OutboxEntry.self, from: $0) }
    }
    /// Claim commits before the transport sees any bytes. An app crash cannot restore it to waiting.
    public func claim(_ id: String) throws -> OutboxEntry? {
        try execute("BEGIN IMMEDIATE")
        do {
            guard var entry = try entry(id), entry.state == .waiting else { try execute("COMMIT"); return nil }
            let blocked = try outbox(computer: entry.computer).contains { $0.id != id && ($0.scope == entry.scope || $0.scope == "global") && $0.state.unresolved }
            if blocked { try execute("COMMIT"); return nil }
            entry.state = .submitted
            try execute("UPDATE outbox SET state=?,value=? WHERE id=? AND state='waiting'", [entry.state.rawValue, encode(entry), id])
            try execute("COMMIT"); return entry
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func settle(_ id: String, state: DeliveryState, result: JSON? = nil) throws {
        guard var entry = try entry(id) else { throw PocketError.storage("missing_command") }
        // A late failure must never undo a confirmed result.
        if entry.state == .accepted || entry.state == .rejected { return }
        entry.state = state; entry.result = result
        try execute("UPDATE outbox SET state=?,value=? WHERE id=?", [state.rawValue, encode(entry), id])
    }
    public func recoverInterrupted(computer: String) throws {
        for entry in try outbox(computer: computer) where entry.state == .submitted { try settle(entry.id, state: .unknown) }
    }
    public func cancelWaiting(_ id: String) throws {
        guard let entry = try entry(id), entry.state == .waiting else { throw PocketError.unavailable("这条消息已送出，不能从手机撤回。") }
        try settle(id, state: .cancelled)
    }
    public func readDraft(scope: String) throws -> DraftSnapshot {
        try execute("BEGIN IMMEDIATE")
        do {
            // A durable receipt can precede a crash during UI cleanup. Apply it offline too.
            let accepted = try rows("SELECT value FROM outbox WHERE scope=? AND state='accepted'", [scope])
                .map { try JSONDecoder().decode(OutboxEntry.self, from: $0) }
            for entry in accepted where !entry.draft.isEmpty && entry.draftRevision != nil {
                _ = try consumeDraftRecord(scope: scope, sent: entry.draft, revision: entry.draftRevision)
            }
            let archive: ReferenceArchive?
            do { archive = try get(ReferenceArchive.self, bucket: "draftReferences", key: scope) }
            catch is DecodingError { archive = nil }
            let value = DraftSnapshot(text: try get(String.self, bucket: "draft", key: scope) ?? "",
                                      revision: try get(UInt64.self, bucket: "draftRevision", key: scope) ?? 0,
                                      references: archive?.version == 1 ? archive?.spans ?? [] : [])
            try execute("COMMIT"); return value
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func saveDraft(_ text: String, scope: String, revision: UInt64, references: [ReferenceSpan] = []) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            let stored = try get(UInt64.self, bucket: "draftRevision", key: scope) ?? 0
            if revision >= stored {
                try put(text, bucket: "draft", key: scope)
                try put(revision, bucket: "draftRevision", key: scope)
                try put(ReferenceArchive(spans: ReferenceDraft(text: text, spans: references).spans), bucket: "draftReferences", key: scope)
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    @discardableResult
    public func consumeDraft(scope: String, sent: String, revision: UInt64? = nil) throws -> UInt64? {
        try execute("BEGIN IMMEDIATE")
        do {
            let clearedRevision = try consumeDraftRecord(scope: scope, sent: sent, revision: revision)
            try execute("COMMIT"); return clearedRevision
        } catch { try? execute("ROLLBACK"); throw error }
    }
    private func consumeDraftRecord(scope: String, sent: String, revision: UInt64?) throws -> UInt64? {
        let stored = try get(UInt64.self, bucket: "draftRevision", key: scope)
        guard (revision == nil || revision == (stored ?? 0)), try get(String.self, bucket: "draft", key: scope) == sent else { return nil }
        try remove(bucket: "draft", key: scope)
        try remove(bucket: "draftReferences", key: scope)
        let next = (stored ?? 0) &+ 1
        try put(next, bucket: "draftRevision", key: scope)
        return next
    }
    public func finishEdit(scope: String, token: String) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try put(true, bucket: "finishedEdit", key: token)
            if let current = try get(JSON.self, bucket: "edit", key: scope), current["preparation"]["editToken"].string == token { try remove(bucket: "edit", key: scope) }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func saveEdit(_ value: JSON, scope: String) throws {
        let token = value["preparation"]["editToken"].string
        guard !token.isEmpty else { throw PocketError.storage("edit_token") }
        try execute("BEGIN IMMEDIATE")
        do {
            if try get(Bool.self, bucket: "finishedEdit", key: token) != true {
                let current = try get(JSON.self, bucket: "edit", key: scope)
                if current == nil || current?["preparation"]["editToken"].string == token {
                    try put(value, bucket: "edit", key: scope)
                }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func createNote(body: String, now: Date = Date()) throws -> StashNote {
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("INSERT INTO notes(value) VALUES('{}')")
            let note = StashNote(id: Int(sqlite3_last_insert_rowid(database)), body: body, created: now, updated: now)
            try execute("UPDATE notes SET value=? WHERE id=?", [encode(note), String(note.id)])
            try execute("COMMIT"); return note
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func notes() throws -> [StashNote] { try rows("SELECT value FROM notes ORDER BY id DESC").map { try JSONDecoder().decode(StashNote.self, from: $0) } }
    public func saveNote(_ note: StashNote) throws { try execute("UPDATE notes SET value=? WHERE id=?", [encode(note), String(note.id)]) }
    /// Compare and write under SQLite's writer lock, including other app-group processes.
    public func saveNote(_ note: StashNote, ifCurrent expected: StashNote) throws -> Bool {
        guard note.id == expected.id else { return false }
        try execute("BEGIN IMMEDIATE")
        do {
            let saved = try rows("SELECT value FROM notes WHERE id=?", [String(note.id)]).first
            guard let saved, try JSONDecoder().decode(StashNote.self, from: saved) == expected else {
                try execute("COMMIT"); return false
            }
            try saveNote(note)
            try execute("COMMIT"); return true
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func deleteNote(_ id: Int) throws { try execute("DELETE FROM notes WHERE id=?", [String(id)]) }
    public func addAttachment(noteID: Int, name: String, data: Data, isImage: Bool) throws -> String {
        guard try notes().contains(where: { $0.id == noteID }), data.count <= 50 * 1024 * 1024 else { throw PocketError.storage("attachment") }
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let filename = UUID().uuidString.lowercased() + (ext.isEmpty ? "" : "." + String(ext.prefix(10)))
        let relative = "\(noteID)/\(filename)"
        let url = try assetURL(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        let label = name.replacingOccurrences(of: "]", with: "").replacingOccurrences(of: "\n", with: " ")
        return "\(isImage ? "!" : "")[\(label)](\(relative))"
    }
    public func assetURL(_ relative: String) throws -> URL {
        guard relative.range(of: "^[0-9]{1,9}/[A-Za-z0-9._-]{1,80}$", options: .regularExpression) != nil else { throw PocketError.storage("asset_path") }
        let base = root.appendingPathComponent("Stash", isDirectory: true).standardizedFileURL
        let url = base.appendingPathComponent(relative).standardizedFileURL
        guard url.path.hasPrefix(base.path + "/") else { throw PocketError.storage("asset_path") }
        return url
    }
}
