import SwiftUI
import PocketCore

struct ConversationPermissionsView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var reading: ConversationPermissionReading?
    @State private var loading = false
    @State private var savingContext: ConversationPermissionContext?
    @State private var readTicket = UUID()
    @State private var feedback: String?
    @State private var fullAccess: ConversationPermissions?

    private var context: ConversationPermissionContext? { try? model.conversationPermissionContext() }
    private var current: ConversationPermissionReading? { reading?.permissions.context == context ? reading : nil }
    private var saving: Bool { savingContext != nil && savingContext == context }
    private var unresolved: Bool {
        guard let context else { return false }
        return model.outbox.contains { $0.computer == context.key.computer && $0.state.unresolved && ($0.scope == context.key.encoded || $0.scope == "global") }
    }
    private var canChoose: Bool {
        guard let context, !loading, !saving, !unresolved, current?.canChoose == true,
              model.supports("thread/permissions/read"), model.supports("thread/permissions/update"),
              model.selected?.conflict == false, model.selected?.subagent == false else { return false }
        return (try? model.conversationPermissionRuntime(context)) != nil
    }
    private var identity: String { "\(context?.key.encoded ?? ""):\(context?.runtime ?? ""):\(context?.selection ?? 0):\(context?.generation ?? 0):\(model.online)" }

    var body: some View {
        PocketForm {
            PSection {
              VStack(alignment: .leading, spacing: 10) {
                LabeledContent("当前权限", value: current?.permissions.label ?? "尚未读取")
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(current?.permissions.label ?? "尚未读取")
                    .accessibilityIdentifier("permission-current")
                if saving { ProgressView("等待电脑确认").accessibilityIdentifier("permission-updating") }
                else if loading { ProgressView("正在读取会话权限") }
                if let notice = current?.permissions.notice { Text(notice).foregroundStyle(PColor.muted).accessibilityIdentifier("permission-status") }
                if let notice = current?.controlNotice, notice != current?.permissions.notice {
                    Text(notice).foregroundStyle(PColor.muted).accessibilityIdentifier("permission-needs-desktop")
                }
                if !model.online { Text("连接电脑后可读取和选择权限。").foregroundStyle(PColor.muted) }
                if unresolved { Text("上次更改的结果尚未确认，正在等待电脑；可以重新读取当前权限。").foregroundStyle(PColor.muted).accessibilityIdentifier("permission-uncertain") }
                if let feedback { Text(feedback).foregroundStyle(PColor.muted).accessibilityIdentifier("permission-feedback") }
              }.padding(12)
            }
            if let snapshot = current?.permissions, !snapshot.presets.isEmpty {
                PSection("会话权限") {
                    VStack(alignment: .leading, spacing: 0) {
                        // An unlisted custom state remains visible without inventing a selectable preset.
                        if !snapshot.presets.contains(where: { $0.id == snapshot.currentPresetID }) {
                            PRow(title: snapshot.label, chevron: false).foregroundStyle(PColor.muted)
                        }
                        ForEach(snapshot.presets) { preset in
                            Button { choose(preset.id, snapshot: snapshot) } label: {
                                PRow(title: preset.label,
                                     subtitle: preset.enabled ? preset.description : [preset.description, preset.reason ?? "当前运行端不允许此权限"].filter { !$0.isEmpty }.joined(separator: "\n"),
                                     icon: preset.id == snapshot.currentPresetID ? "checkmark.circle" : "circle", chevron: false)
                            }.accessibilityAddTraits(preset.id == snapshot.currentPresetID ? [.isSelected] : [])
                            .disabled(!preset.enabled)
                            .accessibilityIdentifier("permission-preset:" + preset.id)
                        }
                    }
                    .disabled(!canChoose)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("permission-picker")
                    Text(model.timeline.activeTurn == nil ? "仅影响当前会话。" : "后续回合生效，当前审批保持不变。")
                        .font(PFont.bodySmall).foregroundStyle(PColor.muted).padding(12)
                }
            }
            PSection {
                Button { Task { await reload() } } label: { PocketLabel("重新读取", icon: "Refresh") }
                    .disabled(loading || saving || !model.online || context == nil)
                    .accessibilityIdentifier("permission-refresh")
            }
        }
        .pocketNavigation(title: "会话权限")
        .accessibilityIdentifier("conversation-permissions")
        .pocketDialog("授予完全访问权限？", isPresented: Binding(get: { fullAccess != nil }, set: { if !$0 { fullAccess = nil } }),
                      confirm: "授予完全访问权限", message: "此会话后续回合将不受工作区和网络沙箱限制，并且不再请求批准。",
                      destructive: true, enabled: canChoose, onConfirm: { [snapshot = fullAccess] in
            if let snapshot { submit("full", snapshot: snapshot, confirmed: true) }
        })
        .task(id: identity) {
            #if DEBUG
            model.installConversationPermissionsFixtureIfRequested()
            #endif
            readTicket = UUID(); reading = nil; fullAccess = nil; feedback = nil
            await reload()
        }
        .task(id: current?.permissions.status) {
            guard current?.permissions.status == "initializing" else { return }
            while !Task.isCancelled, current?.permissions.status == "initializing", model.online {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if !loading && !saving { await reload() }
            }
        }
        .onDisappear { readTicket = UUID(); fullAccess = nil }
    }

    @MainActor private func reload(keepingFeedback: Bool = false) async {
        guard let context, !saving else { return }
        let ticket = UUID(); readTicket = ticket; loading = true
        if !keepingFeedback { feedback = nil }
        defer { if readTicket == ticket { loading = false } }
        do {
            let result = try await model.loadConversationPermissions(context: context)
            guard readTicket == ticket, self.context == context, !Task.isCancelled else { return }
            reading = result
        } catch {
            guard readTicket == ticket, self.context == context, !Task.isCancelled else { return }
            // A failed refresh cannot leave the last successful read writable.
            reading = nil
            if !keepingFeedback { feedback = permissionMessage(error) }
        }
    }
    @MainActor private func choose(_ id: String, snapshot: ConversationPermissions) {
        guard canChoose, snapshot.context == context, id != snapshot.currentPresetID,
              snapshot.presets.contains(where: { $0.id == id && $0.enabled }) else { return }
        if id == "full" { fullAccess = snapshot }
        else { submit(id, snapshot: snapshot, confirmed: false) }
    }
    @MainActor private func submit(_ id: String, snapshot: ConversationPermissions, confirmed: Bool) {
        guard canChoose, snapshot.context == context, snapshot == current?.permissions else { return }
        let context = snapshot.context, ticket = UUID()
        readTicket = ticket; savingContext = context; feedback = nil
        Task { @MainActor in
            defer { if savingContext == context { savingContext = nil } }
            do {
                let verified = try await model.updateConversationPermission(id, snapshot: snapshot, confirmedFullAccess: confirmed)
                guard self.context == context, readTicket == ticket else { return }
                reading = ConversationPermissionReading(permissions: verified, controlNotice: nil)
            } catch {
                if self.context == context, readTicket == ticket { feedback = permissionMessage(error) }
            }
            if savingContext == context { savingContext = nil }
            // On uncertainty or rejection this is a read, never a second permission update.
            if self.context == context, readTicket == ticket, feedback != nil { await reload(keepingFeedback: true) }
        }
    }
    private func permissionMessage(_ error: Error) -> String {
        if let error = error as? PocketError {
            switch error {
            case .uncertain: return "权限更改的结果尚未确认，可以重新读取电脑上的当前权限。"
            default: return error.localizedDescription
            }
        }
        if error is DefiniteRejection { return "电脑没有接受这次权限更改，请重新读取后再选择。" }
        return "暂时无法读取会话权限，请稍后重新读取。"
    }
}
