import Foundation
import PocketCore

struct ReferenceContext: Identifiable {
    let scope: ReferenceScope
    let generation: UInt64
    let selection: UInt64
    let connection: WireConnection?
    let draftRevision: UInt64?
    var id: UInt64 { selection }
}
struct ReferenceCatalogReading {
    let context: ReferenceContext
    let path: String?
    let query: String
    let catalog: ReferenceCatalog
}

struct ReferenceDirectory: Identifiable {
    let name: String
    let path: String
    var id: Data { Data(path.utf8) }
}

extension PocketModel {
    func referenceContext(draftRevision: UInt64? = nil) throws -> ReferenceContext {
        guard let chat = selected, chat.key.computer == computer?.id else { throw PocketError.staleConnection }
        let context = ReferenceContext(scope: ReferenceScope(chat: chat), generation: generation, selection: selection, connection: connection, draftRevision: draftRevision)
        try checkReferenceContext(context)
        return context
    }
    func checkReferenceContext(_ context: ReferenceContext) throws {
        try Task.checkCancellation()
        guard online, generation == context.generation, selection == context.selection,
              connection === context.connection, let chat = selected, ReferenceScope(chat: chat) == context.scope,
              computer?.id == context.scope.key.computer else { throw PocketError.staleConnection }
        if let revision = context.draftRevision, revision != draftRevision {
            throw PocketError.unavailable("草稿已修改，请重新发送。")
        }
        guard !chat.conflict, runtimes.contains(where: { $0.id == context.scope.runtime && $0.storeID == context.scope.key.store && $0.online }),
              supports("references/list") else { throw PocketError.unavailable("这段会话暂未提供引用目录，请在电脑上打开后再试。") }
        #if DEBUG
        if testFixture, referenceFixture != nil { return }
        #endif
        guard context.connection != nil else { throw PocketError.staleConnection }
    }
    func loadReferenceCatalog(context: ReferenceContext, path: String? = nil, query: String = "") async throws -> ReferenceCatalogReading {
        try checkReferenceContext(context)
        let query = ReferenceCatalog.query(query)
        var params: JSON = ["runtimeId": .string(context.scope.runtime), "threadId": .string(context.scope.key.thread), "query": .string(query)]
        if let path { params["path"] = .string(path) }
        let reply: JSON
        #if DEBUG
        if testFixture, let referenceFixture { reply = try await referenceFixture.read(params) }
        else { reply = try await read("references/list", params) }
        #else
        reply = try await read("references/list", params)
        #endif
        try checkReferenceContext(context)
        return ReferenceCatalogReading(context: context, path: path, query: query, catalog: try ReferenceCatalog(reply))
    }
    func insertReference(_ reference: CatalogReference, from reading: ReferenceCatalogReading) throws {
        try checkReferenceContext(reading.context)
        guard let selected = reading.catalog.entries.first(where: { $0.wireID == reference.wireID }) else { throw PocketError.unavailable("请从当前目录选择引用。") }
        let value = try ReferenceDraft(text: draft, spans: draftReferences).inserting(selected, scope: reading.context.scope, catalogPath: reading.path)
        keepReferenceDraft(value)
    }
    func loadReferenceDirectories(context: ReferenceContext, path: String?) async throws -> [ReferenceDirectory] {
        try checkReferenceContext(context)
        guard supports("workspace/list") else { return [] }
        var params: JSON = ["runtimeId": .string(context.scope.runtime), "threadId": .string(context.scope.key.thread)]
        if let path { params["path"] = .string(path) }
        let reply: JSON
        #if DEBUG
        if testFixture, let fixture = referenceFixture { reply = fixture.directories(path: path) }
        else { reply = try await read("workspace/list", params) }
        #else
        reply = try await read("workspace/list", params)
        #endif
        try checkReferenceContext(context)
        return reply["entries"].array.compactMap { row in
            guard row["kind"] == "directory", let path = row["path"].optionalString, !path.isEmpty else { return nil }
            return ReferenceDirectory(name: row["name"].optionalString ?? URL(fileURLWithPath: path).lastPathComponent, path: path)
        }
    }
    /// UIKit supplies a real replacement range. Unreported edits revoke all identities;
    /// this includes undo, rich paste and composition changes that bypass the delegate.
    func updateReferenceText(_ text: String, edit: ReferenceTextEdit?) {
        let before = ReferenceDraft(text: draft, spans: draftReferences)
        keepReferenceDraft(edit == nil ? ReferenceDraft(text: text) : before.editing(text, edit: edit))
    }
    func prepareReferences(_ draft: ReferenceDraft, context: ReferenceContext) async throws -> PreparedReferences {
        try checkReferenceContext(context)
        let value = try await draft.revalidated(scope: context.scope) { path, query in
            try await self.loadReferenceCatalog(context: context, path: path, query: query).catalog
        }
        try checkReferenceContext(context)
        return value
    }
}
