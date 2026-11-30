package dev.codexpocket.app.data

import dev.codexpocket.wire.WireException
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import org.junit.Assert.*
import org.junit.Test

class ConnectionGraceTest {
    private val chat = ChatEntity(ThreadKey("pc", "store", "chat"), "runtime", "desktop", "Saved chat", "", "", 1, "active", false)
    private val offline = PocketState(paired = true, computerId = "pc", selected = chat, connectionPhase = "recovering")
    private val pending = ConnectionGraceWindow("pc", 0, fault = true)

    @Test fun exactGraceBoundarySurvivesRetriesAndOnlyRecoveryResetsIt() {
        val failedRead = offline.copy(online = true, connectionPhase = "ready", directoryError = "会话列表更新超时，已保留缓存，可重试")
        val first = ConnectionGraceWindow().observe(failedRead, 100)
        assertFalse(first.at(8_099).expired)
        assertTrue(first.at(8_100).expired)
        val retry = failedRead.copy(directoryError = null, directoryRefreshing = true)
        val duringRetry = first.observe(retry, 2_900)
        assertEquals(first.startedAt, duringRetry.startedAt)
        assertTrue(duringRetry.at(8_100).expired)
        assertEquals(first.startedAt, duringRetry.observe(failedRead, 3_200).startedAt)
        val recovered = duringRetry.observe(retry.copy(directoryRefreshing = false), 3_300)
        assertFalse(recovered.fault)
        val again = recovered.observe(failedRead, 3_400)
        assertFalse(again.at(11_399).expired)
        assertTrue(again.at(11_400).expired)
    }

    @Test fun newConnectionClearsOnlyTransportReadFailuresAndKeepsAuthoritativeFailures() {
        val previous = offline.copy(directoryError = "会话列表更新超时，已保留缓存，可重试",
            connectionReadFailures = setOf("image:one"), usage = UsageScreenState(phase = UsagePhase.Offline),
            assistant = AssistantUiState(readError = "暂时无法连接电脑。"),
            permissions = PermissionState(error = "访问被拒绝"),
            actionStatus = mapOf("send:one" to ActionStatus(error = "暂时无法连接电脑。")))
        val connected = previous.afterConnectionRecovery().copy(online = true, connectionPhase = "ready", mediaConnectionEpoch = 1)
        val shown = connected.withConnectionGrace(pending)
        assertFalse(shown.connectionLoading)
        assertNull(shown.directoryError)
        assertNull(shown.assistant.readError)
        assertEquals("访问被拒绝", shown.permissions.error)
        assertEquals(previous.actionStatus, shown.actionStatus)
        assertTrue(shown.connectionReadFailures.isEmpty())
    }

    @Test fun aFailedSendStaysFailedEvenWhenItsErrorIsAConnectionError() {
        val error = "暂时无法连接电脑。"
        val status = ActionStatus(error = error)
        val state = offline.copy(error = error, actionStatus = mapOf("send:one" to status))
        val shown = state.withConnectionGrace(pending)
        assertEquals(error, shown.error)
        assertEquals(status, shown.actionStatus["send:one"])
        assertFalse(shown.actionStatus.getValue("send:one").loading)
    }

    @Test fun permissionFailureIsNotReplacedByLoadingDuringConnectionLoss() {
        val denied = offline.copy(conversationLoadState = ConversationLoadState.Failed,
            conversationLoadError = "没有读取权限，请在电脑上授权", assistant = AssistantUiState(readError = "没有读取权限，请在电脑上授权"))
        val shown = denied.withConnectionGrace(pending)
        assertEquals(ConversationLoadState.Failed, shown.conversationLoadState)
        assertEquals(denied.conversationLoadError, shown.conversationLoadError)
        assertFalse(shown.assistant.loading)
        assertEquals(denied.assistant.readError, shown.assistant.readError)
    }

    @Test fun transportRecoveryAndASecondLossHaveIndependentGracePeriods() = runBlocking {
        val owner = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val states = MutableStateFlow(offline)
            val grace = connectionGraceWindows(states, owner)
            assertTrue(states.value.withConnectionGrace(grace.value).connectionLoading)
            states.value = offline.copy(online = true, connectionPhase = "ready", mediaConnectionEpoch = 1)
            assertFalse(states.value.withConnectionGrace(grace.value).connectionLoading)
            assertFalse(grace.value.fault)
            states.value = states.value.copy(online = false, connectionPhase = "recovering")
            assertTrue(grace.value.fault)
            assertFalse(grace.value.expired)
            assertTrue(states.value.withConnectionGrace(grace.value).connectionLoading)
        } finally { owner.cancel() }
    }

    @Test fun pollingAndANewPageCollectorDoNotRestartTheOwnerDeadline() = runBlocking {
        val owner = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val states = MutableStateFlow(offline)
            val grace = connectionGraceWindows(states, owner)
            delay(CONNECTION_GRACE_MILLIS - 1_000)
            // A new collector represents leaving chat for management. Repeated state reads do not own time.
            val management = launch { grace.collect() }
            repeat(5) { states.value = states.value.copy(lastSyncAt = it.toLong(), directoryRefreshing = it % 2 == 0) }
            assertTrue(states.value.withConnectionGrace(grace.value).connectionLoading)
            withTimeout(1_500) { grace.first { it.expired } }
            assertFalse(states.value.withConnectionGrace(grace.value).connectionLoading)
            assertTrue(states.value.withConnectionGrace(grace.value).connectionGraceExpired)
            management.cancel()
        } finally { owner.cancel() }
    }

    @Test fun cachedContentAndExplicitSendFailuresAreNeverRewritten() {
        val failed = CommandEntity("send", "pc", chat.key, "turn/start", "failed", 1)
        val timeline = NativeTimeline(items = mapOf("reply" to TimelineItem("turn", "reply", "agentMessage", "Saved reply")))
        val state = offline.copy(timeline = timeline, chats = listOf(chat), commands = listOf(failed),
            conversationCached = true, conversationLoadError = "电脑的会话读取连接已断开，请重新连接。")
        val shown = state.withConnectionGrace(pending)
        assertSame(timeline, shown.timeline)
        assertEquals(state.chats, shown.chats)
        assertEquals(listOf(failed), shown.commands)
        assertFalse(shown.online)
        assertEquals(ConversationLoadState.Loading, shown.conversationLoadState)
        assertNull(shown.conversationLoadError)
        val expired = state.withConnectionGrace(pending.copy(expired = true))
        assertEquals(state.conversationLoadError, expired.conversationLoadError)
    }

    @Test fun authenticationAndProtocolFailuresRemainImmediate() {
        for (code in listOf("unauthorized", "permission_denied", "invalid_params", "rejected", "result_unknown"))
            assertFalse(code, connectionFailure(WireException(code, code)))
        for (code in listOf("offline", "disconnected", "request_timeout", "runtime_offline"))
            assertTrue(code, connectionFailure(WireException(code, code)))
        assertFalse(connectionFailure(java.io.FileNotFoundException("local file missing")))
        assertFalse(connectionFailureMessage("助理状态暂未更新，显示上次读取结果"))
        val auth = offline.copy(connectionPhase = "authorization_required", error = "设备授权已撤销")
        val shown = auth.withConnectionGrace(pending)
        assertFalse(shown.connectionLoading)
        assertEquals(auth.error, shown.error)
    }

    @Test fun usageQuotaAndMediaReadsShareGraceWithoutHidingRejectedOrInvalidData() {
        val offlineReading = offline.copy(online = true, connectionPhase = "ready",
            connectionReadFailures = setOf("image:one"), usage = UsageScreenState(phase = UsagePhase.Failed, failureCode = "connection_unavailable"),
            quota = QuotaState(status = "connection_unavailable"))
        val shown = offlineReading.withConnectionGrace(pending)
        assertEquals(UsagePhase.Loading, shown.usage.phase)
        assertTrue(shown.quota.loading)
        assertTrue(shown.connectionLoading)
        val rejected = offlineReading.copy(usage = UsageScreenState(phase = UsagePhase.Rejected, failureCode = "invalid_path"), quota = QuotaState(status = "script_error"))
            .withConnectionGrace(pending)
        assertEquals(UsagePhase.Rejected, rejected.usage.phase)
        assertEquals("script_error", rejected.quota.status)
        assertFalse(rejected.quota.loading)
        assertEquals(UsagePhase.Failed, offlineReading.withConnectionGrace(pending.copy(expired = true)).usage.phase)
    }

    @Test fun assistantModelReadFailureShowsLoadingAndThenItsOriginalRetryError() {
        val raw = offline.copy(online = true, connectionPhase = "ready", assistant = AssistantUiState(modelError = "暂时无法连接电脑。"))
        val loading = raw.withConnectionGrace(pending)
        assertTrue(loading.assistant.loading)
        assertNull(loading.assistant.modelError)
        val expired = raw.withConnectionGrace(pending.copy(expired = true))
        assertEquals(raw.assistant.modelError, expired.assistant.modelError)
        assertFalse(expired.assistant.loading)
    }
}
