package dev.codexpocket.app.data

import kotlinx.serialization.json.*

enum class SessionMode(val wire: String, val label: String) {
    Desktop("desktop", "跟随桌面"), Cli("cli", "独立 CLI");
    companion object { fun from(value: String) = entries.firstOrNull { it.wire == value } }
}

enum class BrokerCapability(val method: String) {
    PreferencesRead("session/preferences/read"), PreferencesUpdate("session/preferences/update"),
    AccessRead("thread/access/read"), AccessUpdate("thread/access/update"), AccessCancel("thread/access/cancel"),
    EnsureRuntime("runtime/ensure");
}

enum class AccessPhase(val wire: String, val label: String) {
    Ready("ready", "已就绪"), StartingDesktop("starting_desktop", "正在启动桌面"),
    WaitingIdle("waiting_idle", "等待当前任务结束"), ReleasingCli("releasing_cli", "正在释放 CLI"),
    WaitingRelease("waiting_release", "等待原运行时释放"), AttachingDesktop("attaching_desktop", "正在连接桌面会话"),
    Blocked("blocked", "交接受阻"), Failed("failed", "交接失败"), Cancelled("cancelled", "交接已取消");
    val inProgress get() = this !in setOf(Ready, Blocked, Failed, Cancelled)
}

data class SessionPreferences(val defaultMode: SessionMode = SessionMode.Desktop, val revision: Int? = null) {
    companion object {
        fun from(raw: JsonObject): SessionPreferences {
            val mode = SessionMode.from(raw.string("defaultMode")) ?: throw PocketOperationException(PocketFailure.InvalidSnapshot)
            val revision = (raw["revision"] as? JsonPrimitive)?.intOrNull?.takeIf { it >= 0 }
                ?: throw PocketOperationException(PocketFailure.InvalidSnapshot)
            return SessionPreferences(mode, revision)
        }
    }
}

enum class OwnershipReason(val wire: String) {
    Uncertain("owner_uncertain"), Multiple("multiple_owners");
    companion object { fun from(value: String?) = entries.firstOrNull { it.wire == value } }
}

enum class OwnershipCheck { Checking, Recovered, Blocked, Failed }

data class ThreadAccess(val mode: SessionMode, val ownerRuntimeId: String?, val source: String,
    val phase: AccessPhase, val canSend: Boolean, val reason: String? = null, val operationId: String? = null,
    val ownershipReason: OwnershipReason? = null) {
    fun canSendFrom(runtimeId: String) = phase == AccessPhase.Ready && canSend && ownerRuntimeId == runtimeId
    companion object {
        fun from(raw: JsonObject): ThreadAccess {
            val mode = SessionMode.from(raw.string("mode")) ?: throw PocketOperationException(PocketFailure.InvalidSnapshot)
            val phase = AccessPhase.entries.firstOrNull { it.wire == raw.string("phase") }
                ?: throw PocketOperationException(PocketFailure.InvalidSnapshot)
            return ThreadAccess(mode, raw.string("ownerRuntimeId").takeIf { it.isNotBlank() && it != "null" },
                raw.string("source"), phase, raw.flag("canSend"), raw.string("reason").takeIf { it.isNotBlank() && it != "null" },
                raw.string("operationId").takeIf { it.isNotBlank() && it != "null" },
                OwnershipReason.from(raw.string("ownershipReason")) ?: OwnershipReason.from(raw.string("reason")))
        }
    }
}

data class ActionStatus(val loading: Boolean = false, val phase: String? = null, val error: String? = null)

enum class PocketFailure(val label: String) {
    Ownership("会话归属已变化，请刷新归属后继续"), Handoff("会话正在交接，请等待完成"),
    OwnerUncertain("尚未确认会话归属，发送已暂停。请在电脑上确认 Codex 已就绪，再重新核验"),
    MultipleOwners("多个运行端声明拥有这段对话，发送已暂停。请在电脑上确认会话归属，再重新核验"),
    Runtime("所选运行环境尚未就绪，请稍后重试"),
    /** The computer answers, but its Codex never joined: said as it is, not as a connection still being made. */
    DesktopNotJoined("电脑已连上，但电脑上的 Codex 还没接进来。在电脑上打开 Codex（已经开着就重开一次）后再试"),
    CliNotStarted("电脑已连上，但 Codex CLI 没有启动起来。请在电脑上确认 Codex CLI 可用后再试"),
    Unsupported("电脑助手尚未支持此功能，请更新后重试"),
    DesktopIntegration("此桌面连接尚未完整接入，请在电脑空闲后重启 Codex"),
    ProjectReadback("项目目录核验未通过，请刷新后重新选择目录"),
    ProjectAssociation("会话已创建，但项目关联尚未确认，请在首页重新打开"),
    ModelSpeed("当前模型未提供 Fast 速度档位"), RuntimeSpeed("当前运行时未提供 serviceTier 能力"),
    StaleRevision("默认模式已在其他设备更新，请刷新后重试"), InvalidSnapshot("电脑返回的状态不完整，请刷新后重试"),
    MediaOwner("图片所属会话或连接已变化，请重新打开图片"), MediaExpired("图片已过期"),
    MediaUnsupported("暂不支持这张图片"), MediaFailed("图片读取失败，请重试"),
    DeviceLimitReached("已达到 8 台配对设备上限，请在电脑上移除不再使用的设备后重试");
    companion object {
        fun fromCode(code: String): PocketFailure? = when (code) {
            "device_limit_reached" -> DeviceLimitReached
            "adapter_incomplete", "integration_required" -> DesktopIntegration
            "owner_uncertain" -> OwnerUncertain
            "multiple_owners" -> MultipleOwners
            "thread_owned_elsewhere", "ownership_conflict", "owner_conflict", "owner_mismatch", "runtime_mismatch", "thread_owner_changed", "not_owner", "read_only", "conflict", "thread_owner_conflict", "thread_owned_by_other_runtime" -> Ownership
            "operation_in_progress", "handoff_pending", "handoff_in_progress", "waiting_idle", "waiting_release", "thread_busy", "thread_handoff_pending", "handoff_blocked" -> Handoff
            "request_timeout", "runtime_unavailable", "runtime_not_ready", "runtime_offline", "desktop_unavailable", "desktop_not_ready", "desktop_start_failed", "desktop_starting", "source_unavailable", "no_runtime", "runtime_not_found" -> Runtime
            "unsupported", "unsupported_method", "method_not_found", "-32601", "unsupported_source", "source_unsupported", "capability_unavailable" -> Unsupported
            "service_tier_unsupported", "unsupported_service_tier", "fast_model_unsupported", "model_fast_unsupported" -> ModelSpeed
            "version_conflict", "revision_conflict", "stale_revision", "preferences_revision_conflict" -> StaleRevision
            "stale_media", "media_owner_mismatch", "media_connection_mismatch", "media_not_owned" -> MediaOwner
            "media_expired", "expired", "media_not_found" -> MediaExpired
            "media_unsupported" -> MediaUnsupported
            "media_failed" -> MediaFailed
            else -> null
        }
    }
}
class PocketOperationException(val failure: PocketFailure) : Exception(failure.label)

/** Codex's own runtimes of a mode. Another agent's runtime also says "cli", and is never one of them. */
fun sessionRuntimes(runtimes: List<RuntimeInfo>, mode: SessionMode) = runtimes.filter { it.online && it.source == mode.wire && it.role != "managedHost" && it.isCodex }

/** Source is historical provenance; only the broker's owner snapshot grants control. */
fun PocketState.supports(capability: BrokerCapability) = capability.method in capabilities
/** A Linux host and this phone have no desktop Codex for a session to follow. */
val PocketState.sessionModes: List<SessionMode> get() =
    if ("runtime.desktop.unavailable" in capabilities) listOf(SessionMode.Cli) else SessionMode.entries
fun PocketState.canPrepareRuntime(mode: SessionMode): Boolean = supports(BrokerCapability.EnsureRuntime) && mode in sessionModes &&
    (mode == SessionMode.Desktop || "runtime.ensure.cli" in capabilities)
fun PocketState.creationRuntimes(mode: SessionMode) = sessionRuntimes(runtimes, mode).filter {
    supports("thread/start", it) && (mode != SessionMode.Cli || it.readinessStage == null || it.readinessStage == "ready")
}
fun PocketState.accessFor(chat: ChatEntity? = selected) = chat?.let { threadAccess[it.key] }
/** Reasons describe evidence, never grant permission. Legacy conflicts stay neutral. */
fun PocketState.ownershipReasonFor(chat: ChatEntity? = selected): OwnershipReason? = chat?.let {
    if (it.key in accessFresh) accessFor(it)?.ownershipReason else threadOwnershipReasons[it.key]
}
fun PocketState.ownershipVerifiedFor(chat: ChatEntity? = selected): Boolean = chat != null && online && if (!chat.isCodex) agentHolds(chat) else
    supports(BrokerCapability.AccessRead) && chat.key in accessFresh && accessFor(chat)?.canSendFrom(chat.runtimeId) == true &&
    runtimes.any { it.id == chat.runtimeId && it.online && it.isCodex && it.configStoreId == chat.key.configStoreId && it.source == accessFor(chat)?.mode?.wire }
fun PocketState.accessAllowsSending(chat: ChatEntity? = selected): Boolean = chat != null && if (!chat.isCodex) agentHolds(chat) else
    (!supports(BrokerCapability.AccessRead) || (chat.key in accessFresh && accessFor(chat)?.canSendFrom(chat.runtimeId) == true &&
        runtimes.firstOrNull { it.id == chat.runtimeId }?.source == accessFor(chat)?.mode?.wire))
/**
 * Another agent's conversation has one home, the runtime its agent runs in: there is no desktop to follow and no
 * hand-over, so whether it can be written to is only whether that runtime is the one it is on.
 */
private fun PocketState.agentHolds(chat: ChatEntity) = agentRuntime(chat)?.id == chat.runtimeId

/** The send button can request one prepare; generation remains gated on the confirmed owner. */
fun PocketState.accessAllowsSendPreparation(chat: ChatEntity? = selected): Boolean = chat != null && chat.isCodex &&
    supports(BrokerCapability.AccessRead) && supports(BrokerCapability.AccessUpdate) && chat.key in accessFresh &&
    accessFor(chat)?.phase == AccessPhase.Ready && actionStatus["access:${chat.key.encoded}"]?.loading != true

fun PocketState.fastCapabilityFailure(enabling: Boolean = !advanced.fastMode): PocketFailure? = when {
    enabling && currentModel?.supportsFast != true -> PocketFailure.ModelSpeed
    activeRuntime?.supportsServiceTier != true -> PocketFailure.RuntimeSpeed
    else -> null
}
