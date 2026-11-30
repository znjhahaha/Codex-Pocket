package dev.codexpocket.app.ui

import dev.codexpocket.app.data.*
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AssistantPresenceTest {
    private val ready = AssistantUiState(AssistantSnapshot(enabled = true, ready = true, fresh = true), computerId = "pc")
    private fun presence(state: AssistantUiState, connected: Boolean = true, connecting: Boolean = false, lingering: Boolean = false) =
        assistantPresence(state, connected, connecting, lingering)

    @Test fun aReadyAssistantSaysNothingAboutItself() {
        assertEquals(AssistantPresence(AssistantMood.Ready), presence(ready))
        assertEquals("随时可以吩咐", presence(ready).description)
    }

    @Test fun gettingReadyIsNeverNamedStepByStep() {
        val steps = listOf(
            ready.copy(loading = true),
            AssistantUiState(computerId = "pc"),
            AssistantUiState(AssistantSnapshot(enabled = false), computerId = "pc"),
            AssistantUiState(AssistantSnapshot(enabled = true, ready = false, preparationStatus = "starting"), computerId = "pc"),
            AssistantUiState(AssistantSnapshot(enabled = true, ready = true, errorCode = "service_reconciliation_required"), computerId = "pc"),
            AssistantUiState(AssistantSnapshot(enabled = true, ready = true, startupStages = listOf(AssistantStartupStage("runtime", "ready"),
                AssistantStartupStage("account", "ready"), AssistantStartupStage("capabilities", "ready"), AssistantStartupStage("coordinator", "reconciling"))), computerId = "pc"),
            ready.copy(readError = ASSISTANT_STALE_READ, snapshot = ready.snapshot!!.copy(fresh = false)),
            ready.copy(readError = "读取超时"),
        )
        for (state in steps) {
            val quiet = presence(state)
            assertEquals(state.toString(), AssistantMood.Arriving, quiet.mood)
            assertNull("nothing is said while it may still pass by itself", quiet.line)
            assertNull("and nothing stands above the composer", quiet.note)
            val later = presence(state, lingering = true)
            assertEquals("稍等一下", later.line)
            assertNull(later.note)
        }
    }

    @Test fun aWaitThatDoesNotEndIsSaidAsItIsWithWhatItMeansForAMessage() {
        // What the computer reports while one of its own records keeps it from starting work: ready to be reached, never ready to answer.
        val stuck = AssistantUiState(AssistantSnapshot(enabled = true, ready = false, fresh = true, preparationStatus = "ready", protocolVersion = 2,
            acceptingMessages = true, errorCode = "service_reconciliation_required", startupStages = listOf(AssistantStartupStage("runtime", "ready"),
                AssistantStartupStage("account", "ready"), AssistantStartupStage("capabilities", "ready"), AssistantStartupStage("coordinator", "reconciling"))), computerId = "pc")
        assertNull(presence(stuck).line)
        assertEquals("稍等一下", presence(stuck, lingering = true).line)
        val said = assistantPresence(stuck, connected = true, connecting = false, lingering = true, stalled = true)
        assertEquals("电脑上的助理暂时没有响应", said.line)
        assertEquals("消息先留在手机上，助理恢复后自动送达", said.note)
        // A ready assistant is not affected by how long the page has been open.
        assertEquals(AssistantPresence(AssistantMood.Ready), assistantPresence(ready, true, false, lingering = true, stalled = true))
    }

    @Test fun aLostConnectionIsExpectedBackBeforeItIsCalledAway() {
        val coming = presence(ready, connected = false, connecting = true)
        assertEquals(AssistantMood.Arriving, coming.mood)
        assertNull(coming.line); assertNull(coming.note)
        assertEquals("正在连接", presence(ready, connected = false, connecting = true, lingering = true).line)
        val away = presence(ready, connected = false, connecting = false)
        assertEquals(AssistantMood.Away, away.mood)
        assertEquals("暂时联系不上电脑", away.line)
        // What matters to someone about to send: the message is kept and goes by itself.
        assertEquals("消息先留在手机上，连上电脑后自动送达", away.note)
    }

    @Test fun onlyWhatTheUserMustDoIsRaised() {
        val blocked = presence(AssistantUiState(AssistantSnapshot(enabled = true, errorCode = "assistant_needs_login"), computerId = "pc"))
        assertEquals(AssistantMood.Blocked, blocked.mood)
        assertEquals("需要你看一下", blocked.line)
        val paused = presence(ready.copy(snapshot = ready.snapshot!!.copy(paused = true)))
        assertEquals(AssistantMood.Paused, paused.mood)
        assertNotNull(paused.note)
    }

    @Test fun workIsSaidInPlainWords() {
        val working = ready.copy(snapshot = ready.snapshot!!.copy(operations = listOf(
            AssistantOperation("op", "Coordinator", null, AssistantOperationPhase.Running, false, null, null, null))))
        assertEquals(AssistantPresence(AssistantMood.Working, "正在处理"), presence(working))
    }

    @Test fun noStateSpeaksOfVerifyingOrOfBeingDisconnected() {
        val every = listOf(ready, ready.copy(loading = true), AssistantUiState(computerId = "pc"), ready.copy(readError = ASSISTANT_STALE_READ))
        for (state in every) for (connected in listOf(true, false)) for (connecting in listOf(true, false)) for (lingering in listOf(true, false)) {
            val said = presence(state, connected, connecting, lingering).let { listOfNotNull(it.line, it.note, it.description) }.joinToString()
            for (word in listOf("核对", "未连接", "离线", "运行状态", "重试", "未更新")) assertFalse("$word in $said", word in said)
        }
    }

    @Test fun messagesTheAppIsAlreadyPuttingRightAreNotErrors() {
        assertTrue(assistantPassing(ASSISTANT_STALE_READ))
        assertTrue(assistantPassing("连接电脑后可继续使用助理"))
        assertTrue(assistantPassing("暂时无法连接电脑，会继续自动重连；已有内容都保留着。"))
        assertFalse(assistantPassing("电脑助手尚不支持此功能，请更新 Windows 端"))
        assertFalse(assistantPassing(null))
    }
}
