package dev.codexpocket.app.data

import dev.codexpocket.wire.WireException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*

/** Three attempts fit in this: the first, and the retries after one and two seconds. Nothing is called a failure sooner. */
internal const val CONNECTION_GRACE_MILLIS = 8_000L

/** Presentation only: this never marks a transport ready or changes a command receipt. */
data class ConnectionGraceWindow(val computerId: String = "", val epoch: Long = -1, val fault: Boolean = false,
    val expired: Boolean = false, val startedAt: Long = 0, val foregroundEpoch: Long = 0) {
    internal fun at(now: Long) = copy(expired = fault && now - startedAt >= CONNECTION_GRACE_MILLIS)
}

internal fun connectionFailure(error: Exception): Boolean = when (error) {
    is WireException -> error.code in setOf("offline", "disconnected", "routes_unavailable", "network_changed", "request_timeout", "timeout",
        "runtime_offline", "runtime_unavailable", "runtime_not_ready", "desktop_unavailable", "io", "connection_closed", "sync_timeout")
    is PocketOperationException -> error.failure == PocketFailure.Runtime
    is TimeoutCancellationException, is SocketException, is SocketTimeoutException, is UnknownHostException -> true
    else -> false
}

/** Exact app-authored connection messages, not every failure mentioning a computer. */
fun connectionFailureMessage(message: String?): Boolean = message != null && (
    message == PocketFailure.Runtime.label || message == "连接电脑后可继续使用助理" || message == "电脑已离线" ||
    message.startsWith("暂时无法连接电脑") || message.startsWith("网络已变化，正在重新选择连接路线") ||
    message.startsWith("电脑的会话读取连接已断开") || message.startsWith("电脑读取超时") ||
    message.startsWith("会话列表更新超时"))

/** An action refused for want of a runtime while the computer answers is a result, not a connection being made. */
private fun PocketState.actionLinkFailure(message: String?): Boolean =
    connectionFailureMessage(message) && !(online && message == PocketFailure.Runtime.label)

private fun PocketState.readConnectionFailure(): Boolean =
    listOf(directoryError, conversationLoadError, modelCatalogError, assistant.readError, assistant.modelError,
        advanced.referencesError, advanced.projectFilesError, agentReader?.error, extensions.error, usage.requestError,
        permissions.error, contextSnapshot.error, assistant.error)
        .any(::connectionFailureMessage) || connectionFailureMessage(error) ||
        actionStatus.any { (key, value) -> !key.startsWith("send:") && actionLinkFailure(value.error) } ||
        usage.failureCode == "connection_unavailable" || quota.status == "connection_unavailable" || connectionReadFailures.isNotEmpty() ||
        usage.phase == UsagePhase.Offline || extensions.phase == ExtensionPhase.Offline || modelCatalogState == ModelCatalogState.RuntimeUnavailable

internal fun PocketState.connectionFault(): Boolean = connectionPhase != "authorization_required" && (
    (paired && !online) ||
        pairingPhase in setOf(PairingPhase.Connecting, PairingPhase.Authenticating, PairingPhase.Synchronizing) ||
        (pairingPhase == PairingPhase.Failed && connectionFailureMessage(error)) ||
        (paired && readConnectionFailure()))

private fun PocketState.connectionReadInProgress() = directoryRefreshing || historyLoading || conversationLoadState == ConversationLoadState.Loading ||
    assistant.loading || advanced.projectFilesLoading || advanced.referencesLoading || agentReader?.loading == true ||
    extensions.refreshing || usage.refreshing || usage.requestLoading || permissions.loading || contextSnapshot.loading ||
    modelCatalogState == ModelCatalogState.Loading || actionStatus.values.any { it.loading }

internal fun ConnectionGraceWindow.observe(state: PocketState, now: Long): ConnectionGraceWindow {
    val same = computerId == state.computerId && epoch == state.mediaConnectionEpoch && foregroundEpoch == state.connectionForegroundEpoch
    val failed = state.connectionFault() || (same && fault && state.connectionPhase != "authorization_required" && state.connectionReadInProgress())
    return ConnectionGraceWindow(state.computerId, state.mediaConnectionEpoch, failed,
        startedAt = if (same && fault && failed) startedAt else now, foregroundEpoch = state.connectionForegroundEpoch)
}

@OptIn(ExperimentalCoroutinesApi::class)
internal fun connectionGraceWindows(states: StateFlow<PocketState>, scope: CoroutineScope): StateFlow<ConnectionGraceWindow> = states
    .runningFold(ConnectionGraceWindow()) { previous, state -> previous.observe(state, System.nanoTime() / 1_000_000) }
    .distinctUntilChanged().transformLatest { window ->
        emit(window.at(System.nanoTime() / 1_000_000))
        if (window.fault) {
            // Owner-scoped wall time, independent of Compose frames, motion settings and page lifetime.
            delay((CONNECTION_GRACE_MILLIS - (System.nanoTime() / 1_000_000 - window.startedAt)).coerceAtLeast(0))
            emit(window.copy(expired = true))
        }
    }.stateIn(scope, SharingStarted.Eagerly, ConnectionGraceWindow())

/** A UI copy; all native permissions and outgoing/failed-message journals stay untouched. */
fun PocketState.withConnectionGrace(window: ConnectionGraceWindow): PocketState {
    val same = window.computerId == computerId && window.epoch == mediaConnectionEpoch && window.foregroundEpoch == connectionForegroundEpoch
    val fault = connectionFault() || (same && window.fault && connectionPhase != "authorization_required" && connectionReadInProgress())
    val loading = fault && !(same && window.fault && window.expired)
    if (!loading) {
        val expired = fault && same && window.expired
        val pairing = pairingPhase in setOf(PairingPhase.Connecting, PairingPhase.Authenticating, PairingPhase.Synchronizing)
        return if (expired && !online) copy(connectionGraceExpired = true, connection = "Offline",
            connectionDetail = connectionDetail.takeIf(::connectionFailureMessage) ?: "暂时无法连接电脑，会继续自动重连；已有内容都保留着。",
            pairingPhase = if (pairing) PairingPhase.Failed else pairingPhase,
            error = if (pairing) error ?: "暂时无法连接电脑，请检查连接后重试。" else error)
        else copy(connectionGraceExpired = expired)
    }
    fun hide(message: String?) = message?.takeUnless(::connectionFailureMessage)
    val offline = !online && connectionPhase != "authorization_required"
    fun reading(message: String?) = connectionFailureMessage(message) || (offline && message == null)
    val assistantReading = (reading(assistant.readError) || connectionFailureMessage(assistant.modelError) || connectionFailureMessage(assistant.error)) &&
        (assistant.readError == null || connectionFailureMessage(assistant.readError)) &&
        (assistant.error == null || connectionFailureMessage(assistant.error))
    val conversationReading = selected != null && reading(conversationLoadError)
    val extensionReading = (offline || extensions.phase == ExtensionPhase.Offline || connectionFailureMessage(extensions.error)) &&
        extensions.error.let { it == null || connectionFailureMessage(it) }
    val usageReading = usage.failureCode == "connection_unavailable" || usage.phase == UsagePhase.Offline ||
        (offline && usage.phase in setOf(UsagePhase.Ready, UsagePhase.Idle, UsagePhase.Loading, UsagePhase.NotConnected))
    return copy(connectionLoading = true, connectionGraceExpired = false,
        connection = if (offline) "Connecting" else connection, connectionPhase = if (offline) "connecting" else connectionPhase,
        connectionDetail = if (offline) "正在连接电脑，已保留现有内容" else connectionDetail,
        error = if (actionStatus.any { (key, value) -> key.startsWith("send:") && value.error == error }) error else hide(error), directoryError = hide(directoryError),
        directoryLoading = directoryLoading || reading(directoryError),
        conversationLoadState = if (conversationReading) ConversationLoadState.Loading else conversationLoadState,
        conversationLoadError = hide(conversationLoadError),
        modelCatalogError = hide(modelCatalogError),
        modelCatalogState = if (reading(modelCatalogError) && modelCatalogState != ModelCatalogState.Unsupported) ModelCatalogState.Loading else modelCatalogState,
        pairingPhase = if (pairingPhase == PairingPhase.Failed && connectionFailureMessage(error)) PairingPhase.Connecting else pairingPhase,
        assistant = assistant.copy(error = hide(assistant.error), readError = hide(assistant.readError), modelError = hide(assistant.modelError),
            loading = assistant.loading || assistantReading),
        advanced = advanced.copy(referencesError = hide(advanced.referencesError), projectFilesError = hide(advanced.projectFilesError),
            referencesLoading = advanced.referencesLoading || connectionFailureMessage(advanced.referencesError),
            projectFilesLoading = advanced.projectFilesLoading || connectionFailureMessage(advanced.projectFilesError)),
        agentReader = agentReader?.let { it.copy(error = hide(it.error), loading = it.loading || reading(it.error)) },
        contextSnapshot = contextSnapshot.copy(error = hide(contextSnapshot.error), loading = contextSnapshot.loading || reading(contextSnapshot.error)),
        permissions = permissions.copy(error = hide(permissions.error), loading = permissions.loading || reading(permissions.error)),
        quota = if (quota.status == "connection_unavailable" || offline && quota.status in setOf("idle", "ready", "ok", "offline")) quota.copy(loading = true, status = "loading") else quota,
        extensions = if (extensionReading) extensions.copy(error = hide(extensions.error), phase = ExtensionPhase.Loading, refreshing = true) else extensions,
        usage = usage.copy(phase = if (usageReading) UsagePhase.Loading else usage.phase, refreshing = usage.refreshing || usageReading,
            requestError = hide(usage.requestError), requestLoading = usage.requestLoading || connectionFailureMessage(usage.requestError)),
        actionStatus = actionStatus.mapValues { (key, value) -> if (!key.startsWith("send:") && actionLinkFailure(value.error)) value.copy(error = null, loading = true) else value })
}

/** A verified new connection ends the previous transport episode. Cached reads stay cached. */
internal fun PocketState.afterConnectionRecovery(): PocketState {
    fun cleared(message: String?) = message?.takeUnless(::connectionFailureMessage)
    return copy(connectionReadFailures = emptySet(), directoryError = cleared(directoryError),
        conversationLoadError = cleared(conversationLoadError),
        conversationLoadState = if (connectionFailureMessage(conversationLoadError)) ConversationLoadState.Idle else conversationLoadState,
        modelCatalogError = cleared(modelCatalogError),
        modelCatalogState = if (modelCatalogState == ModelCatalogState.Offline || connectionFailureMessage(modelCatalogError)) ModelCatalogState.Idle else modelCatalogState,
        assistant = assistant.copy(readError = cleared(assistant.readError), modelError = cleared(assistant.modelError), error = cleared(assistant.error)),
        advanced = advanced.copy(referencesError = cleared(advanced.referencesError), projectFilesError = cleared(advanced.projectFilesError)),
        agentReader = agentReader?.let { it.copy(error = cleared(it.error)) },
        permissions = permissions.copy(error = cleared(permissions.error)), contextSnapshot = contextSnapshot.copy(error = cleared(contextSnapshot.error)),
        quota = if (quota.status in setOf("offline", "connection_unavailable")) quota.copy(status = "idle") else quota,
        extensions = if (extensions.phase == ExtensionPhase.Offline || connectionFailureMessage(extensions.error))
            extensions.copy(phase = ExtensionPhase.Idle, error = cleared(extensions.error)) else extensions,
        usage = if (usage.phase == UsagePhase.Offline || usage.failureCode == "connection_unavailable")
            usage.copy(phase = UsagePhase.Idle, failureCode = null, requestError = cleared(usage.requestError)) else usage.copy(requestError = cleared(usage.requestError)),
        actionStatus = actionStatus.filterNot { (key, value) -> !key.startsWith("send:") && connectionFailureMessage(value.error) })
}
