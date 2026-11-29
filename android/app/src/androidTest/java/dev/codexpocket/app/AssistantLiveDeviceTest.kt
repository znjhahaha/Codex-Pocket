package dev.codexpocket.app

import android.content.Intent
import android.os.SystemClock
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Explicit live QA: uses the paired computer and sends only read-only project queries. */
@RunWith(AndroidJUnit4::class)
class AssistantLiveDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val live by lazy { AssistantLiveUi(compose) }
    private val modelControlsObservation get() = live.modelControlsObservation
    private val modelCatalogObservation get() = live.modelCatalogObservation
    private fun frames(count: Int = 1) = live.frames(count)
    private fun await(label: String, timeout: Long = 30_000, check: () -> Boolean) = live.await(label, timeout, check)
    private fun exists(tag: String) = live.exists(tag)
    private fun draftText() = live.draftText()
    private fun nodeEnabled(tag: String) = live.nodeEnabled(tag)
    private fun sendEnabled() = live.sendEnabled()
    private fun selectLunaModels(repository: PocketRepository, model: String) = live.selectLunaModels(repository, model)
    private fun assertLunaModels(repository: PocketRepository, model: String) = live.assertLunaModels(repository, model)

    @Test fun automaticPreparationAndConsecutiveProjectQueries() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        assumeTrue(InstrumentationRegistry.getArguments().getString("pocketAssistantLive") == "true")
        val context = instrumentation.targetContext
        assumeTrue(context.packageName.startsWith("dev.codexpocket.app.qa"))
        val liveModel = requireLunaLivePreconditions(context, "assistant-live-result.json")
        val application = context.applicationContext as PocketApplication
        compose.mainClock.autoAdvance = false
        val preferences = context.getSharedPreferences("assistant-drafts-v2", 0)
        val outbox = AssistantOutbox(preferences)
        val evidence = mutableListOf<JsonObject>()
        val checkpoints = mutableListOf<JsonObject>()
        var observation = buildJsonObject {}
        var phase = "open assistant"
        var expectedPrompt: String? = null
        var diagnose: (() -> Unit)? = null
        val destination = File(checkNotNull(context.getExternalFilesDir(null)), "assistant-live-result.json")
        try {
            ActivityScenario.launch<MainActivity>(Intent(context, MainActivity::class.java)).use {
                try {
                await("Paired QA computer must connect", 45_000) {
                    application.locations.active.value?.state?.value?.online == true
                }
                val repository = application.repository
                fun observe() {
                    val state = repository.state.value
                    val assistant = state.assistant
                    val snapshot = assistant.snapshot
                    val binding = snapshot?.composerBinding(assistant.computerId)
                    val key = binding?.let { "main:${it.scopeKey}" }
                    val stored = key?.let { preferences.getString(it, null) }
                    val target = key?.let { preferences.getString("target:$it", null) }
                    val visible = draftText()
                    observation = buildJsonObject {
                        put("phase", phase); put("atMs", SystemClock.elapsedRealtime())
                        put("online", state.online); put("loading", assistant.loading)
                        put("readError", assistant.readError); put("uiError", assistant.error)
                        put("preparationFailure", assistant.preparationFailure)
                        put("requestedModel", liveModel)
                        put("coordinatorModel", snapshot?.settings?.coordinatorModel)
                        put("workModel", snapshot?.settings?.model)
                        put("modelError", assistant.modelError)
                        put("modelOpenEnabled", nodeEnabled("assistant-model-open"))
                        put("modelControls", modelControlsObservation)
                        put("modelCatalog", modelCatalogObservation)
                        put("pendingActions", JsonArray(assistant.pendingActions.map(::JsonPrimitive)))
                        put("unconfirmedActions", JsonArray(assistant.unconfirmedActions.map(::JsonPrimitive)))
                        put("selectedConversationId", assistant.selectedConversationId)
                        put("conversationId", snapshot?.conversationId); put("scopeId", snapshot?.scopeId)
                        put("runtimeId", snapshot?.runtimeId); put("fresh", snapshot?.fresh); put("paused", snapshot?.paused)
                        put("enabled", snapshot?.enabled); put("preparationStatus", snapshot?.preparationStatus); put("error", snapshot?.errorCode)
                        put("ready", snapshot?.ready); put("prepared", snapshot?.prepared)
                        put("acceptingMessages", snapshot?.acceptingMessages); put("sendEnabled", sendEnabled())
                        put("draftPresent", visible != null); put("draftLength", visible?.length)
                        put("draftMatchesPrompt", expectedPrompt != null && visible == expectedPrompt)
                        put("storedDraftLength", stored?.length)
                        put("storedDraftMatchesPrompt", expectedPrompt != null && stored == expectedPrompt)
                        put("legacyPending", key != null && preferences.getString("attachment-pending:$key", null) != null)
                        put("hasTaskTarget", target != null)
                        put("missingTaskTarget", target != null && snapshot?.tasks.orEmpty().none { it.id == target })
                    }
                }
                diagnose = ::observe
                fun conversationLoaded(id: String): Boolean {
                    val state = repository.state.value
                    val assistant = state.assistant
                    return state.online && !assistant.loading && assistant.readError == null && assistant.preparationFailure == null &&
                        assistant.selectedConversationId == id && assistant.snapshot?.conversationId == id &&
                        "assistant/v2/conversation/create" !in assistant.pendingActions
                }
                await("Assistant entry must be available") { exists("assistant-pocket-button") }
                compose.onNodeWithTag("assistant-pocket-button").performClick()
                await("Assistant must open") { exists("assistant-workspace-draft") }
                // Use a separate conversation so the user's existing draft and replies remain intact.
                await("Assistant must prepare automatically", 60_000) {
                    val snapshot = repository.state.value.assistant.snapshot
                    snapshot?.prepared == true && snapshot.acceptingMessages != false
                }
                phase = "select and verify Luna for coordinator and work"
                selectLunaModels(repository, liveModel)
                observe(); checkpoints += observation
                val previous = repository.state.value.assistant.snapshot?.conversationId
                phase = "create conversation"
                live.createConversation()
                await("New assistant conversation must be independent") {
                    repository.state.value.assistant.snapshot?.conversationId?.let { it != previous } == true
                }
                val conversation = checkNotNull(repository.state.value.assistant.snapshot?.conversationId)
                phase = "wait for new conversation read"
                var stableFrames = 0
                await("New conversation must finish reading before typing", 30_000) {
                    observe()
                    stableFrames = if (conversationLoaded(conversation) && draftText() != null) stableFrames + 1 else 0
                    stableFrames >= 2
                }
                checkpoints += observation
                assertEquals("The new conversation must start with its own empty draft", "", draftText())
                val prompts = listOf(
                    "帮我查看 D:/codex2 项目当前有哪些会话在运行。只读查询，列出会话名称和状态，不要启动任务或改动文件。",
                    "再看看刚才的 code2 项目，有失败或等待我回答的会话吗？只读核对后告诉我，不要启动任务或修改文件。",
                )
                for (prompt in prompts) {
                    expectedPrompt = prompt
                    phase = "wait before typing"
                    await("The selected conversation must be readable before typing", 30_000) {
                        observe(); conversationLoaded(conversation)
                    }
                    val binding = checkNotNull(repository.state.value.assistant.snapshot).composerBinding(repository.state.value.assistant.computerId)
                    val draftKey = "main:${binding.scopeKey}"
                    val priorReplies = repository.state.value.assistant.messages.map { it.id }.toSet()
                    val priorOperations = repository.state.value.assistant.snapshot?.operations.orEmpty().map { it.id }.toSet()
                    val priorTasks = repository.state.value.assistant.snapshot?.tasks.orEmpty().map { it.id }.toSet()
                    phase = "type prompt once"
                    compose.onNodeWithTag("assistant-workspace-draft").performTextReplacement(prompt)
                    frames()
                    observe(); checkpoints += observation
                    phase = "wait for bound draft and send eligibility"
                    await("Typed draft must remain visible, persist under its conversation, and enable Send", 15_000) {
                        observe()
                        assertEquals("Conversation changed after typing", conversation, repository.state.value.assistant.snapshot?.conversationId)
                        conversationLoaded(conversation) && draftText() == prompt && preferences.getString(draftKey, null) == prompt && sendEnabled()
                    }
                    checkpoints += observation
                    compose.onNodeWithTag("assistant-workspace-draft").assertTextEquals(prompt)
                    phase = "send prompt"
                    assertLunaModels(repository, liveModel)
                    compose.onNodeWithTag("assistant-workspace-send").assertIsEnabled().performClick()
                    var command: String? = null
                    await("Message is persisted immediately", 5_000) {
                        command = outbox.messages(binding).singleOrNull { it.text == prompt }?.commandId
                        command != null
                    }
                    val id = checkNotNull(command)
                    phase = "wait for accepted receipt and completed reply"
                    await("Read-only project reply must finish", 180_000) {
                        val message = outbox.all().single { it.commandId == id }
                        assertNotEquals("Preparation must not flash a failed message", "rejected", message.status)
                        assertFalse("Normal preparation must not add the old blocking card", exists("assistant-prepare"))
                        val current = repository.state.value.assistant
                        assertLunaModels(repository, liveModel)
                        val failedStart = current.snapshot?.operations.orEmpty().firstOrNull {
                            it.id !in priorOperations && (it.handoffRecovery != null || it.phase == AssistantOperationPhase.Failed)
                        }
                        assertNull("The native coordinator could not start: $failedStart", failedStart)
                        val replies = current.messages.filter { it.id !in priorReplies && it.role.equals("Assistant", true) && it.text.isNotBlank() }
                        assertTrue("A project query must not create execution tasks", current.snapshot?.tasks.orEmpty().all { it.id in priorTasks })
                        val completed = current.snapshot?.operations.orEmpty().any {
                            it.id !in priorOperations && it.role == "Coordinator" && it.phase == AssistantOperationPhase.Completed &&
                                replies.any { reply -> reply.operationId == it.id }
                        }
                        message.status == "accepted" && completed && current.snapshot?.activeCoordinatorOperationId == null
                    }
                    assertEquals(1, outbox.messages(binding).count { it.text == prompt })
                    val replies = repository.state.value.assistant.messages.filter {
                        it.id !in priorReplies && it.role.equals("Assistant", true)
                    }
                    evidence += buildJsonObject {
                        put("prompt", prompt)
                        put("model", liveModel)
                        put("commandId", id)
                        put("conversationId", repository.state.value.assistant.snapshot?.conversationId)
                        put("replies", JsonArray(replies.map { JsonPrimitive(it.text) }))
                        put("status", "completed")
                    }
                }
                phase = "completed"
                observe(); checkpoints += observation
                } catch (failure: Throwable) {
                    // Capture while the composition still exists; ActivityScenario.close removes its semantics.
                    diagnose?.invoke()
                    checkpoints += observation
                    throw failure
                }
            }
        } finally {
            val current = application.repository.state.value.assistant
            destination.writeText(buildJsonObject {
                put("results", JsonArray(evidence))
                put("phase", phase)
                put("requestedModel", liveModel)
                put("coordinatorModel", current.snapshot?.settings?.coordinatorModel)
                put("workModel", current.snapshot?.settings?.model)
                put("modelControls", modelControlsObservation)
                put("modelCatalog", modelCatalogObservation)
                put("composerObservation", observation)
                put("checkpoints", JsonArray(checkpoints))
                put("ready", current.snapshot?.ready)
                put("prepared", current.snapshot?.prepared)
                put("acceptingMessages", current.snapshot?.acceptingMessages)
                put("preparationStatus", current.snapshot?.preparationStatus)
                put("error", current.snapshot?.errorCode)
                put("activeCoordinatorOperationId", current.snapshot?.activeCoordinatorOperationId)
                put("stages", JsonArray(current.snapshot?.startupStages.orEmpty().map {
                    buildJsonObject { put("id", it.id); put("status", it.status) }
                }))
            }.toString())
        }
    }
}
