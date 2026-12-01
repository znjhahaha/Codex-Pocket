import Foundation
import PocketCore

struct ConversationPermissionReading {
    let permissions: ConversationPermissions
    let controlNotice: String?
    var canChoose: Bool { permissions.writable && controlNotice == nil }
}

extension PocketModel {
    func conversationPermissionContext() throws -> ConversationPermissionContext {
        guard let chat = selected, chat.key.computer == computer?.id, !chat.key.store.isEmpty,
              !chat.key.thread.isEmpty, !chat.runtimeID.isEmpty else { throw PocketError.staleConnection }
        return ConversationPermissionContext(chat: chat, generation: generation, selection: selection)
    }
    func checkConversationPermissionContext(_ context: ConversationPermissionContext) throws {
        guard context.matches(computer: computer?.id, chat: selected, generation: generation, selection: selection) else { throw PocketError.staleConnection }
    }
    func conversationPermissionRuntime(_ context: ConversationPermissionContext) throws -> Runtime {
        try checkConversationPermissionContext(context)
        guard online, let runtime = runtimes.first(where: { $0.id == context.runtime && $0.storeID == context.key.store && $0.online }) else {
            throw PocketError.unavailable("连接这段会话的运行端后可选择权限。")
        }
        return runtime
    }
    func loadConversationPermissions(context: ConversationPermissionContext) async throws -> ConversationPermissionReading {
        try checkConversationPermissionContext(context)
        guard online else { throw PocketError.unavailable("连接电脑后可读取会话权限。") }
        if context.runtime.hasPrefix("history:") {
            guard capabilities.contains("threads/settings/read") else { throw PocketError.unavailable("请在电脑上打开这段会话后查看权限。") }
            let reply = try await read("threads/settings/read", context.key.selector)
            try checkConversationPermissionContext(context)
            return ConversationPermissionReading(permissions: try ConversationPermissions.saved(reply, context: context), controlNotice: "请在电脑上打开这段会话后再修改权限。")
        }
        _ = try conversationPermissionRuntime(context)
        guard supports("thread/permissions/read") else { throw PocketError.unavailable("电脑尚未提供会话权限读取，请更新电脑助手。") }
        let reply = try await readConversationPermissionValue(context.readAction, context: context)
        let permissions = try ConversationPermissions(reply, context: context)
        var notice: String?
        do { notice = try await conversationPermissionControlNotice(context) }
        catch PocketError.staleConnection { throw PocketError.staleConnection }
        catch { notice = "暂时无法确认这段会话的控制权，请在电脑上查看后重新读取。" }
        try checkConversationPermissionContext(context)
        return ConversationPermissionReading(permissions: permissions, controlNotice: notice)
    }
    func conversationPermissionControlNotice(_ context: ConversationPermissionContext) async throws -> String? {
        _ = try conversationPermissionRuntime(context)
        guard selected?.subagent == false, selected?.conflict == false else { return "这段会话的权限需要在电脑上修改。" }
        guard supports("thread/permissions/update") else { return "当前运行端未提供权限更改，可在电脑上修改。" }
        if capabilities.contains("thread/access/read") {
            let proof = try await readConversationPermissionValue(WireAction("thread/access/read", context.readAction.params), context: context)
            return try conversationPermissionControlNotice(proof, context: context)
        }
        return nil
    }
    func conversationPermissionControlNotice(_ proof: JSON, context: ConversationPermissionContext) throws -> String? {
        let runtime = try conversationPermissionRuntime(context)
        guard proof["threadId"].string == context.key.thread else { throw PocketError.staleConnection }
        if proof["phase"].string != "ready" || proof["canSend"] != true {
            return "请在电脑上打开并确认这段会话，之后可在这里修改权限。"
        }
        guard proof["runtimeId"].string == context.runtime, proof["ownerRuntimeId"].string == context.runtime,
              proof["mode"].string == runtime.source else { throw PocketError.staleConnection }
        return nil
    }
    func updateConversationPermission(_ presetID: String, snapshot: ConversationPermissions, confirmedFullAccess: Bool) async throws -> ConversationPermissions {
        let context = snapshot.context, lock = "conversation-permissions:" + snapshot.context.key.encoded
        try checkConversationPermissionContext(context)
        guard !busy.contains(lock) else { throw PocketError.unavailable("正在保存会话权限。") }
        busy.insert(lock); defer { busy.remove(lock) }
        _ = try snapshot.updateAction(presetID: presetID, confirmedFullAccess: confirmedFullAccess)
        if let notice = try await conversationPermissionControlNotice(context) { throw PocketError.unavailable(notice) }
        guard let store else { throw PocketError.storage("permission_journal") }
        let client = connection
        #if DEBUG
        let fixture = conversationPermissionsFixture != nil
        #else
        let fixture = false
        #endif
        guard client != nil || fixture else { throw PocketError.unavailable("连接电脑后可修改权限。") }
        do {
            let result = try await ConversationPermissionMutation.perform(snapshot: snapshot, presetID: presetID, confirmedFullAccess: confirmedFullAccess, store: store, validate: {
                try Task.checkCancellation()
                _ = try self.conversationPermissionRuntime(context)
                guard self.connection === client, self.supports("thread/permissions/read"), self.supports("thread/permissions/update"),
                      self.selected?.subagent == false, self.selected?.conflict == false else { throw PocketError.staleConnection }
            }, write: { action, id in
                #if DEBUG
                if let reply = try self.writeConversationPermissionsFixture(action, commandID: id) { return reply }
                #endif
                guard let client else { throw PocketError.staleConnection }
                // PocketWire supplies commandId to the broker from this separate argument.
                return try await client.request(method: action.method, params: action.params, commandID: id, timeout: 20_000)
            }, read: { action in try await self.readConversationPermissionValue(action, context: context) })
            try await refreshOutbox()
            try checkConversationPermissionContext(context)
            return result
        } catch {
            try await refreshOutbox()
            throw error
        }
    }
    private func readConversationPermissionValue(_ action: WireAction, context: ConversationPermissionContext) async throws -> JSON {
        try checkConversationPermissionContext(context)
        let value: JSON
        #if DEBUG
        if let fixture = conversationPermissionsFixture {
            value = action.method == "thread/access/read" ? conversationPermissionsFixtureAccess : fixture
        } else { value = try await read(action.method, action.params) }
        #else
        value = try await read(action.method, action.params)
        #endif
        try checkConversationPermissionContext(context)
        _ = try conversationPermissionRuntime(context)
        return value
    }
}
