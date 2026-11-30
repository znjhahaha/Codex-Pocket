package dev.codexpocket.app.data

import org.junit.Assert.*
import org.junit.Test

class ConversationConnectionLabelTest {
    @Test fun aPendingRecoveryIsLookedAtOftenAtFirstAndThenLeftAlone() {
        assertEquals(300, conversationObserveDelay(first = true, pending = false, pendingChecks = 0))
        assertEquals(250, conversationObserveDelay(first = false, pending = true, pendingChecks = 1))
        assertEquals(250, conversationObserveDelay(first = false, pending = true, pendingChecks = 8))
        assertEquals(1_000, conversationObserveDelay(first = false, pending = true, pendingChecks = 9))
        assertEquals(2_000, conversationObserveDelay(first = false, pending = false, pendingChecks = 0))
    }
    private val chat=ChatEntity(ThreadKey("pc","store","chat"),"runtime","desktop","Chat","","",1,"active",false)
    private val runtime=RuntimeInfo("runtime","desktop","1","store",true,setOf("chat"),emptySet())
    @Test fun readingConnectionDoesNotWaitForSendAuthority() {
        val state=PocketState(online=true,selected=chat,runtimes=listOf(runtime),capabilities=setOf(BrokerCapability.AccessRead.method),
            conversationLoadState=ConversationLoadState.Ready,conversationReadSource="native",timeline=NativeTimeline(activeTurn="turn",status="active"))
        assertNull(state.automaticConnectionLabel())
        assertFalse(state.accessAllowsSending())
        assertTrue(state.needsConversationControlRefresh())
    }
    @Test fun actualConnectionLossAndUnknownWritesRemainVisible() {
        val state=PocketState(online=false,selected=chat,connectionPhase="recovering")
        assertEquals("连接中",state.automaticConnectionLabel())
        assertEquals("离线",state.copy(connectionPhase="offline").automaticConnectionLabel())
        val recovery=ConversationRecovery("attaching","resume_result_unknown")
        assertEquals("确认结果中",state.copy(online=true,conversationRecovery=mapOf(chat.key to recovery)).automaticConnectionLabel())
    }
    @Test fun localRuntimeStartupAndSessionRecoveryHaveSeparateLabels() {
        val state = PocketState(selected = chat, connectionPhase = "recovering")
        assertEquals("正在启动本机 Codex", state.automaticConnectionLabel(local = true))
        assertEquals("本机运行时未启动", state.copy(connectionPhase = "offline").automaticConnectionLabel(local = true))
        val reading = state.copy(online = true, conversationLoadState = ConversationLoadState.Ready,
            conversationReadSource = "persisted")
        assertNull(reading.automaticConnectionLabel(local = true))
        assertTrue(reading.needsConversationControlRefresh())
        assertEquals("正在恢复会话", reading.copy(conversationRecovery = mapOf(chat.key to
            ConversationRecovery("attaching"))).automaticConnectionLabel(local = true))
        assertEquals("会话待恢复", reading.copy(conversationRecovery = mapOf(chat.key to
            ConversationRecovery("blocked"))).automaticConnectionLabel(local = true))
    }
    @Test fun inFlightConnectionStepsAreNotAnUnconfirmedSend() {
        fun command(method: String, status: String) = CommandEntity("$method:$status","pc",chat.key,method,status,1)
        val state=PocketState(online=true,selected=chat,runtimes=listOf(runtime))
        for (method in listOf("threads/takeover", BrokerCapability.AccessUpdate.method)) {
            val opening=state.copy(commands=listOf(command(method,"submitted")))
            assertFalse(method,opening.uncertainSend)
            assertNotEquals(method,"确认结果中",opening.automaticConnectionLabel())
            // A lost reply still needs confirming before anything else is written.
            assertTrue(method,state.copy(commands=listOf(command(method,"unknown"))).uncertainSend)
        }
        assertTrue(state.copy(commands=listOf(command("turn/start","submitted"))).uncertainSend)
    }
    @Test fun recoveryThatCannotProceedNamesItsCauseWithoutSpinning() {
        val history=chat.copy(runtimeId="history:store")
        val state=PocketState(online=true,selected=history,conversationLoadState=ConversationLoadState.Ready,
            conversationReadSource="persisted",capabilities=setOf(BrokerCapability.AccessRead.method))
        val missing=state.copy(conversationRecovery=mapOf(history.key to ConversationRecovery("blocked","rollout_unavailable")))
        assertEquals("会话记录缺失",missing.automaticConnectionLabel())
        assertTrue(connectionLabelIsSettled("会话记录缺失"))
        // A transient block still retries quietly under the usual label.
        val transient=state.copy(conversationRecovery=mapOf(history.key to ConversationRecovery("blocked","unknown")))
        assertFalse(transient.conversationRecovery.getValue(history.key).terminal)
        assertEquals("历史会话",transient.automaticConnectionLabel())
        assertFalse(connectionLabelIsSettled("连接中"))
    }

    private fun connected() = PocketState(online = true, paired = true, computerId = "pc",
        selected = chat, runtimes = listOf(runtime), connectionPhase = "ready",
        capabilities = setOf(BrokerCapability.AccessRead.method),
        conversationLoadState = ConversationLoadState.Ready, conversationReadSource = "native")

    private fun PocketState.withAccess(phase: AccessPhase, canSend: Boolean = false) = copy(
        accessFresh = setOf(chat.key), threadAccess = mapOf(chat.key to ThreadAccess(
            SessionMode.Desktop, runtime.id, "desktop", phase, canSend)))

    @Test fun connectedAccessProgressNamesTheControlStepInsteadOfTheNetwork() {
        val labels = mapOf(AccessPhase.StartingDesktop to "正在启动桌面",
            AccessPhase.ReleasingCli to "正在释放 CLI", AccessPhase.AttachingDesktop to "正在连接桌面会话",
            AccessPhase.WaitingIdle to "等待本轮结束", AccessPhase.WaitingRelease to "等待会话释放",
            AccessPhase.Blocked to "交接受阻", AccessPhase.Failed to "交接失败", AccessPhase.Cancelled to "交接已取消")
        for ((phase, label) in labels) {
            val state = connected().withAccess(phase)
            assertEquals(phase.name, label, state.automaticConnectionLabel())
            assertFalse(state.accessAllowsSending())
            assertEquals(phase.name, phase !in setOf(AccessPhase.StartingDesktop, AccessPhase.ReleasingCli,
                AccessPhase.AttachingDesktop), connectionLabelIsSettled(label))
        }
    }

    @Test fun cachedModelAndPermissionsDoNotTurnMissingControlIntoNetworkProgressOrSendAuthority() {
        val state = connected().copy(model = "cached-model", permissions = PermissionState(status = "saved"),
            conversationReadSource = "persisted")
        assertEquals("会话待恢复", state.automaticConnectionLabel())
        assertTrue(connectionLabelIsSettled(state.automaticConnectionLabel()!!))
        assertFalse(state.accessAllowsSending())
        assertTrue(state.needsConversationControlRefresh())
        val checking = state.copy(ownershipChecks = mapOf(chat.key to OwnershipCheck.Checking))
        assertEquals("正在检查会话", checking.automaticConnectionLabel())
        assertFalse(connectionLabelIsSettled(checking.automaticConnectionLabel()!!))
        assertEquals("会话待恢复", checking.copy(ownershipChecks = mapOf(chat.key to OwnershipCheck.Failed)).automaticConnectionLabel())
    }

    @Test fun aReadyAccessSnapshotWithoutSendAuthorityRemainsAControlWait() {
        val state = connected().withAccess(AccessPhase.Ready)
        for (local in listOf(false, true)) {
            assertEquals("会话待恢复", state.automaticConnectionLabel(local))
            assertTrue(connectionLabelIsSettled(state.automaticConnectionLabel(local)!!))
            assertFalse(state.accessAllowsSending())
        }
    }

    @Test fun authoritativeSendReadinessEndsOldRecoveryButNeverHidesAnUnknownWrite() {
        val ready = connected().withAccess(AccessPhase.Ready, canSend = true)
        for (recovery in listOf(ConversationRecovery("attaching"), ConversationRecovery("waiting_release"),
            ConversationRecovery("blocked", "rollout_unavailable"),
            ConversationRecovery("attaching", "resume_result_unknown"))) {
            val state = ready.copy(conversationRecovery = mapOf(chat.key to recovery))
            assertTrue(state.ownershipVerifiedFor())
            assertNull(recovery.toString(), state.automaticConnectionLabel())
            assertNull(recovery.toString(), state.automaticConnectionLabel(local = true))
            val unknown = state.copy(commands = listOf(CommandEntity("write", "pc", chat.key, "turn/start", "unknown", 1)))
            assertEquals("确认结果中", unknown.automaticConnectionLabel())
        }
    }

    @Test fun messageReadProgressAndFailureAreNotTransportConnectionStates() {
        for (state in listOf(connected(), connected().withAccess(AccessPhase.Ready, canSend = true))) {
            for (local in listOf(false, true)) {
                assertEquals("正在读取会话", state.copy(conversationLoadState = ConversationLoadState.Loading)
                    .automaticConnectionLabel(local))
                assertEquals("会话读取失败", state.copy(conversationLoadState = ConversationLoadState.Failed)
                    .automaticConnectionLabel(local))
                assertNull(state.automaticConnectionLabel(local))
            }
        }
    }

    @Test fun recoveryWaitsAndReadOnlyHistoryStopWithoutAControlOperation() {
        val history = chat.copy(runtimeId = "history:store")
        val state = connected().copy(selected = history, runtimes = emptyList(), conversationReadSource = "persisted")
        assertEquals("历史会话", state.automaticConnectionLabel())
        for ((recovery, label) in listOf(ConversationRecovery("waiting_release") to "等待会话释放",
            ConversationRecovery("blocked", "native_start_unconfirmed") to "等待执行服务",
            ConversationRecovery("disconnected", "runtime_disconnected") to "连接已中断")) {
            val waiting = state.copy(conversationRecovery = mapOf(chat.key to recovery))
            assertEquals(label, waiting.automaticConnectionLabel())
            assertTrue(label, connectionLabelIsSettled(label))
        }
        assertEquals("正在恢复会话", state.copy(conversationRecovery = mapOf(chat.key to
            ConversationRecovery("attaching"))).automaticConnectionLabel())
    }

    @Test fun unavailableLocalRuntimeAndFailedReadingNeverAnimateAsStartup() {
        for (label in listOf("本机运行时未启动", "会话待恢复", "会话读取失败", "等待本机会话释放", "确认结果中"))
            assertTrue(label, connectionLabelIsSettled(label))
        val idle = connected().copy(conversationLoadState = ConversationLoadState.Idle, runtimes = emptyList())
        assertEquals("会话待恢复", idle.automaticConnectionLabel(local = true))
        assertEquals("本机运行时未启动", connected().copy(runtimes = listOf(runtime.copy(online = false)))
            .automaticConnectionLabel(local = true))
    }

    @Test fun reconnectingLabelKeepsTheGrace() {
        val raw = connected().copy(online = false, connectionPhase = "recovering")
        val window = ConnectionGraceWindow().observe(raw, 100)
        assertEquals("连接中", raw.withConnectionGrace(window.at(8_099)).automaticConnectionLabel())
        assertEquals("离线", raw.withConnectionGrace(window.at(8_100)).automaticConnectionLabel())
        assertEquals("正在启动本机 Codex", raw.withConnectionGrace(window.at(8_099)).automaticConnectionLabel(local = true))
        assertEquals("本机运行时未启动", raw.withConnectionGrace(window.at(8_100)).automaticConnectionLabel(local = true))
        assertNull(connected().automaticConnectionLabel())
    }
}
