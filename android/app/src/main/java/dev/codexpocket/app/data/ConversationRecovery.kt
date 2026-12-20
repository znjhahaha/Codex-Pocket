package dev.codexpocket.app.data

import dev.codexpocket.wire.WireException
import kotlinx.serialization.json.JsonObject

data class ConversationRecovery(val phase: String, val reason: String? = null, val operationId: String? = null) {
    val pending get() = phase in setOf("queued", "waiting_idle", "waiting_release", "attaching")
    val uncertain get() = reason in setOf("resume_result_unknown", "request_result_unknown")
    val connecting get() = phase in setOf("queued", "attaching") && !uncertain
    /** Retrying cannot help until something changes on the computer; say so instead of spinning. */
    val terminal get() = phase == "blocked" && reason in terminalReasons
    val title get() = when {
        uncertain -> "等待确认"
        reason == "thread_busy" || phase == "waiting_idle" -> "等待本轮结束"
        reason == "external_runtime_active" -> "等待会话释放"
        reason in setOf("native_start_unconfirmed", "runtime_unavailable") -> "等待执行服务"
        reason == "native_takeover_unsupported" -> "暂无法接入"
        reason == "rollout_unavailable" -> "会话记录缺失"
        reason == "saved_settings_unavailable" -> "会话设置缺失"
        reason == "device_revoked" -> "设备已移除"
        reason == "runtime_restarted" -> "执行服务已重启"
        reason == "runtime_disconnected" || phase == "disconnected" -> "连接已中断"
        phase == "queued" -> "正在准备连接"
        phase == "attaching" -> "正在连接会话"
        phase == "blocked" -> "连接未完成"
        else -> "会话连接"
    }
    val message get() = when {
        uncertain -> "上次恢复的结果尚未确认。检查状态后继续，避免重复启动。"
        reason == "thread_busy" || phase == "waiting_idle" -> "电脑仍在执行这一轮，结束后会自动恢复控制。"
        reason == "external_runtime_active" -> "原 Codex 仍占用这条会话，释放后会自动连接。"
        reason in setOf("thread_owned_elsewhere", "owner_uncertain") -> "正在确认这条会话由哪个运行端执行，历史仍可阅读。"
        reason == "saved_settings_unavailable" -> "尚未读到原会话的模型或权限设置，请在电脑打开一次这条会话后重试。"
        reason in setOf("native_start_unconfirmed", "runtime_unavailable") -> "Codex 启动尚未确认，稍后会自动检查。"
        reason == "native_takeover_unsupported" -> "当前接入缺少恢复能力，请更新电脑端后检查连接。"
        reason == "rollout_unavailable" -> "电脑上找不到这条会话的记录文件，无法继续执行。"
        reason == "device_revoked" -> "这台手机在电脑上的授权已移除，请重新配对。"
        reason == "runtime_restarted" -> "重新连接后可在原会话继续。"
        reason == "runtime_disconnected" -> "正在核对原执行端，已有消息仍可阅读。"
        phase == "queued" -> "恢复请求已接收，正在检查原会话。"
        phase == "attaching" -> "正在恢复原会话，模型、权限和目录保持不变。"
        phase == "blocked" -> "这次恢复未完成，已有正文和草稿已保留。可重新检查连接。"
        else -> "历史可阅读，执行端尚未连接。"
    }
    val action get() = when {
        uncertain -> "检查结果"
        phase == "disconnected" || phase == "blocked" -> "重新连接"
        pending -> "检查连接"
        else -> "恢复控制"
    }
    companion object {
        private val terminalReasons = setOf("rollout_unavailable", "saved_settings_unavailable",
            "native_takeover_unsupported", "device_revoked")
        fun from(raw: JsonObject) = ConversationRecovery(raw.string("phase"), raw.string("reason").takeIf(String::isNotBlank),
            raw.string("operationId").takeIf(String::isNotBlank))
    }
}

/** Only an active operation animates. Waiting, failed and unfamiliar states stay still. */
fun connectionLabelIsSettled(label: String) = label !in setOf("连接中", "正在启动本机 Codex",
    "正在恢复会话", "正在检查会话", "正在读取会话", "正在准备连接", "正在连接会话",
    "正在启动桌面", "正在释放 CLI", "正在连接桌面会话", "更新中", "同步中", "加载历史中")

/** Conversation chrome owns the small connection indicator; it never blocks the transcript. */
fun PocketState.automaticConnectionLabel(local: Boolean = false): String? {
    val chat=selected ?: return null
    if (chat.archived || chat.isSubagent) return null
    if (!online && connectionGraceExpired) return if (local) "本机运行时未启动" else "离线"
    if (!online) return if (local) {
        if (connectionPhase in setOf("offline", "authorization_required")) "本机运行时未启动" else "正在启动本机 Codex"
    } else if (connectionPhase in setOf("offline","authorization_required")) "离线" else "连接中"
    val recovery=conversationRecovery[chat.key]
    // A real unresolved write remains gated even after control returns. A retained
    // recovery snapshot, however, cannot override a freshly verified owner.
    if (uncertainSend) return "确认结果中"
    val controlReady = !chat.conflict && (ownershipVerifiedFor(chat) ||
        !supports(BrokerCapability.AccessRead) && activeRuntime?.online == true &&
        activeRuntime?.configStoreId == chat.key.configStoreId)
    if (!controlReady) {
        if (recovery?.uncertain == true) return "确认结果中"
        if (recovery?.terminal == true) return recovery.title
        val access = accessFor(chat)?.takeIf { chat.key in accessFresh }
        when (access?.phase) {
            AccessPhase.WaitingIdle -> return "等待本轮结束"
            AccessPhase.WaitingRelease -> return if (local) "等待本机会话释放" else "等待会话释放"
            AccessPhase.StartingDesktop, AccessPhase.ReleasingCli, AccessPhase.AttachingDesktop,
            AccessPhase.Blocked, AccessPhase.Failed, AccessPhase.Cancelled -> return access.phase.label
            AccessPhase.Ready, null -> Unit
        }
        if (recovery?.phase == "waiting_idle" || recovery?.reason == "thread_busy") return "等待本轮结束"
        if (recovery?.reason in setOf("native_start_unconfirmed", "runtime_unavailable")) return "等待执行服务"
        if (recovery?.phase == "waiting_release" || recovery?.reason == "external_runtime_active")
            return if (local) "等待本机会话释放" else "等待会话释放"
        if (recovery?.connecting == true) return "正在恢复会话"
        if (ownershipChecks[chat.key] == OwnershipCheck.Checking || actionStatus["access:${chat.key.encoded}"]?.loading == true)
            return "正在检查会话"
    }
    // Transcript reads and control recovery are separate operations from transport.
    if (conversationLoadState == ConversationLoadState.Loading) return "正在读取会话"
    if (conversationLoadState == ConversationLoadState.Failed) return "会话读取失败"
    if (controlReady) return null
    if (chat.key in accessFresh && accessFor(chat)?.phase == AccessPhase.Ready && !accessAllowsSending(chat))
        return "会话待恢复"
    if (local) return when {
        activeRuntime?.online == false -> "本机运行时未启动"
        recovery?.phase in setOf("blocked", "disconnected") || chat.conflict -> "会话待恢复"
        conversationLoadState == ConversationLoadState.Ready -> null
        else -> "会话待恢复"
    }
    if (recovery?.phase == "disconnected") return recovery.title
    if (chat.runtimeId.startsWith("history:") && !chat.conflict && recovery?.pending != true &&
        conversationLoadState == ConversationLoadState.Ready && conversationReadSource == "persisted") return "历史会话"
    if (recovery?.phase == "blocked") return recovery.title
    // Reading and sending have separate readiness. Once native history/events
    // are visible, a control-ownership probe is not a transport connection.
    if (!chat.conflict && activeRuntime?.online == true && conversationLoadState == ConversationLoadState.Ready &&
        conversationReadSource == "native" && recovery?.pending != true) return null
    if (chat.conflict || chat.runtimeId.startsWith("history:") || activeRuntime?.online!=true ||
        supports(BrokerCapability.AccessRead)&&!accessAllowsSending(chat)) return "会话待恢复"
    return null
}

/** Recovery must not depend on whether the connection label is shown. */
fun PocketState.needsConversationControlRefresh(): Boolean {
    val chat=selected ?: return false
    // Another agent's conversation is only ever looked for again in its agent's own runtime.
    if (!chat.isCodex) return online && !chat.archived && !chat.isSubagent && (uncertainSend || !ownershipVerifiedFor(chat))
    return online && !chat.archived && !chat.isSubagent && (uncertainSend || chat.conflict ||
        chat.runtimeId.startsWith("history:") || activeRuntime?.online != true ||
        supports(BrokerCapability.AccessRead) && !ownershipVerifiedFor(chat) || conversationRecovery[chat.key]?.pending == true)
}

internal fun automaticConnectionFailure(failure: Exception): Boolean =
    ((failure as? PocketOperationException)?.failure ?: (failure as? WireException)?.code?.let(PocketFailure::fromCode)) in
        setOf(PocketFailure.Ownership,PocketFailure.OwnerUncertain,PocketFailure.MultipleOwners,PocketFailure.Handoff,PocketFailure.Runtime)

fun automaticConnectionMessage(message: String): Boolean = message in setOf(PocketFailure.Ownership.label,
    PocketFailure.OwnerUncertain.label,PocketFailure.MultipleOwners.label,PocketFailure.Handoff.label,PocketFailure.Runtime.label)

internal fun conversationReadFailure(failure: Exception, cached: Boolean): String {
    val reason = if (connectionFailure(failure)) "电脑的会话读取连接已断开，请重新连接。" else when ((failure as? WireException)?.code) {
        "offline", "disconnected", "runtime_offline", "runtime_unavailable" -> "电脑的会话读取连接已断开，请重新连接。"
        "request_timeout", "timeout" -> "电脑读取超时，可稍后重新读取。"
        "native_history_unavailable" -> "电脑暂时无法读取这条会话的历史，请恢复会话连接后重试。"
        "not_found" -> "电脑未找到这条会话，请刷新列表确认它是否已移动或归档。"
        "unsupported", "unsupported_method", "-32601" -> "电脑助手不支持此历史格式，请更新电脑助手。"
        "permission_denied", "forbidden", "access_denied", "unauthorized", "revoked" -> "访问被拒绝，请在电脑端核对目录与会话权限后重试。"
        else -> "最新消息同步失败，可重新读取或恢复会话连接。"
    }
    return reason + if (cached) " 已显示的正文与草稿已保留。" else " 草稿已保留。"
}
