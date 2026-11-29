package dev.codexpocket.app

import android.content.Context
import android.os.SystemClock
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.ComposeTestRule
import androidx.test.platform.app.InstrumentationRegistry
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.busy
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.*
import org.junit.Assert.*
import java.io.File

/** Shared live-test gate: never infer through an inherited/default model or resume unverified work. */
internal fun requireLunaLivePreconditions(context: Context, resultFile: String, allowedCommandIds: Set<String> = emptySet()): String {
    val model = InstrumentationRegistry.getArguments().getString("pocketLiveModel").orEmpty()
    try {
        assertTrue("Requires -e pocketLiveModel <exact configured Luna model ID>; no default fallback",
            model.isNotBlank() && model == model.trim() && model.contains("luna", ignoreCase = true))
        assertLiveQueuesIdle(context, allowedCommandIds)
    } catch (failure: Throwable) {
        // Replace any older success report even when the gate fails before the app/service is initialized.
        File(checkNotNull(context.getExternalFilesDir(null)), resultFile).writeText(buildJsonObject {
            put("status", "failed"); put("phase", "Luna preflight"); put("requestedModel", model)
            put("failure", failure.message.orEmpty())
        }.toString())
        throw failure
    }
    return model
}

/** Read before opening MainActivity or initializing StashService, which can drain its persisted queue. */
private fun assertLiveQueuesIdle(context: Context, allowedCommandIds: Set<String>) {
    val queue = File(context.filesDir, "Stash/.ai-queue.json")
    if (queue.exists()) {
        val jobs = try { pocketJson.parseToJsonElement(queue.readText()).jsonArray }
        catch (failure: Exception) { throw AssertionError("Cannot verify the existing Stash AI queue; live test stopped", failure) }
        // Jobs do not pin a model. Even changing the global selection could redirect a user's pending work.
        assertTrue("Existing Stash AI jobs may run with a non-Luna/default model; resolve them outside this test. No jobs were removed",
            jobs.isEmpty())
    }
    val preferences = context.getSharedPreferences("assistant-drafts-v2", Context.MODE_PRIVATE)
    val pending = AssistantOutbox(preferences).all().filter { it.status !in setOf("accepted", "rejected") && it.commandId !in allowedCommandIds }
    assertTrue("Existing assistant outbox work has no verified Luna selection; live test stopped without replaying or removing it: " +
        pending.joinToString { "${it.commandId}:${it.status}" }, pending.isEmpty())
    assertFalse("An existing legacy assistant send still needs reconciliation; live test will not resume it",
        preferences.all.keys.any { it.startsWith("attachment-pending:") })
}

/** Real-application UI operations shared by opt-in assistant device tests. */
internal class AssistantLiveUi(private val compose: ComposeTestRule) {
    var modelControlsObservation = buildJsonObject {}
    var modelCatalogObservation = buildJsonObject {}
    var beforeFrame: (() -> Unit)? = null
    var step: String = "idle"
        private set

    fun checkpoint(label: String) { step = label; beforeFrame?.invoke() }

    fun frames(count: Int = 1) {
        repeat(count) {
            beforeFrame?.invoke(); compose.mainClock.advanceTimeByFrame()
            try {
                runBlocking { withTimeout(15_000) { compose.awaitIdle() } }
            } catch (failure: TimeoutCancellationException) {
                throw AssertionError("Compose awaitIdle timed out after 15 seconds at: $step", failure)
            }
        }
    }

    fun await(label: String, timeout: Long = 30_000, check: () -> Boolean) {
        val end = SystemClock.elapsedRealtime() + timeout
        checkpoint(label)
        while (SystemClock.elapsedRealtime() < end) {
            if (check()) return
            frames()
            Thread.sleep(40)
        }
        assertTrue(label, check())
    }

    fun exists(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()

    fun draftText() = compose.onAllNodesWithTag("assistant-workspace-draft").fetchSemanticsNodes().singleOrNull()
        ?.config?.getOrNull(SemanticsProperties.EditableText)?.text

    fun nodeEnabled(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().singleOrNull()
        ?.config?.contains(SemanticsProperties.Disabled) == false

    fun sendEnabled() = nodeEnabled("assistant-workspace-send")

    fun settled(tag: String) = settled(hasTestTag(tag))

    /** Repository readiness and node existence can precede PStage/overlay arrival. Touch only a
     * visible target whose bounds have stopped moving, after every leaving page has gone. */
    fun settled(matcher: SemanticsMatcher, checkState: () -> Unit = {}): SemanticsNodeInteraction {
        var previous: Rect? = null
        var stable = 0
        checkpoint("settle ${matcher.description}")
        frames(2) // Apply the navigation effect before observing its target.
        await("Navigation target must settle: ${matcher.description}", 15_000) {
            checkState()
            val nodes = compose.onAllNodes(matcher).fetchSemanticsNodes()
            check(nodes.size <= 1) { "Ambiguous navigation target: ${matcher.description}" }
            val node = nodes.singleOrNull()
            val bounds = node?.boundsInRoot
            val leaving = compose.onAllNodesWithTag("stage-page-leaving", useUnmergedTree=true).fetchSemanticsNodes().isNotEmpty()
            stable = if (!leaving && node != null && !node.config.contains(SemanticsProperties.Disabled) &&
                bounds != null && bounds.width > 0 && bounds.height > 0 && bounds == previous) stable + 1 else 0
            previous = bounds
            stable >= 3
        }
        return compose.onNode(matcher).assertIsDisplayed().assertIsEnabled()
    }

    fun navigate(fromTag: String, targetTag: String) {
        settled(fromTag).performClick()
        settled(targetTag)
    }

    fun createConversation(folder: String? = null) {
        navigate("assistant-new-conversation", "assistant-folder-sheet")
        if (folder == null) compose.onNodeWithTag("assistant-folder-default").assertIsSelected()
        else {
            navigate("assistant-folder-custom", "assistant-folder-path")
            compose.onNodeWithTag("assistant-folder-path").performTextReplacement(folder); frames(2)
            assertEquals(folder, compose.onNodeWithTag("assistant-folder-path").fetchSemanticsNode().config[SemanticsProperties.EditableText].text)
        }
        reveal("assistant-folder-sheet", hasTestTag("assistant-folder-confirm")).assertIsEnabled().performClick()
    }

    /** performScrollToNode loops without advancing a frozen clock. Jump by key when possible,
     * otherwise scroll one bounded step at a time and let Compose apply every frame. */
    fun reveal(listTag: String, matcher: SemanticsMatcher, key: Any? = null, timeout: Long = 12_000,
        checkState: () -> Unit = {}): SemanticsNodeInteraction {
        checkpoint("reveal $listTag / ${matcher.description}")
        checkState()
        val list = compose.onNodeWithTag(listTag)
        val end = SystemClock.elapsedRealtime() + timeout
        if (key != null) { list.performScrollToKey(key); frames(3) }
        else if (compose.onAllNodes(matcher).fetchSemanticsNodes().isEmpty()) {
            check(list.fetchSemanticsNode().config.contains(SemanticsActions.ScrollToIndex)) {
                "Target ${matcher.description} is absent from the fully composed $listTag"
            }
            list.performScrollToIndex(0); frames(3)
        }
        repeat(48) { attempt ->
            checkState()
            check(SystemClock.elapsedRealtime() < end) { "Scroll timed out: $step" }
            checkpoint("reveal $listTag step $attempt / ${matcher.description}")
            val container = list.fetchSemanticsNode()
            var top = container.positionInWindow.y + 10f
            var bottom = container.positionInWindow.y + container.size.height - 10f
            if (listTag == "assistant-chat-list") {
                compose.onAllNodesWithTag("assistant-top-bar").fetchSemanticsNodes().singleOrNull()?.let {
                    top = maxOf(top, it.positionInWindow.y + it.size.height + 10f)
                }
                compose.onAllNodesWithTag("assistant-bottom-dock").fetchSemanticsNodes().singleOrNull()?.let {
                    bottom = minOf(bottom, it.positionInWindow.y - 10f)
                }
            }
            check(bottom > top) { "No visible viewport in $listTag" }
            val nodes = compose.onAllNodes(matcher).fetchSemanticsNodes()
            check(nodes.size <= 1) { "Ambiguous live UI target: ${matcher.description}" }
            val node = nodes.singleOrNull()
            val center = node?.let { it.positionInWindow.y + it.size.height / 2f }
            if (center != null && center in top..bottom) return settled(matcher, checkState)
            val delta = if (center != null) center - (top + bottom) / 2f else (bottom - top) * .65f
            list.performSemanticsAction(SemanticsActions.ScrollBy) { assertTrue("List cannot scroll to ${matcher.description}", it(0f, delta)) }
            frames(20)
        }
        error("Scroll exhausted 48 steps: $step")
    }

    fun awaitModelControl(repository: PocketRepository, tag: String) {
        var stableFrames = 0
        try {
            await("A fresh assistant snapshot and enabled $tag must settle before model selection", 45_000) {
                val state = repository.state.value
                val assistant = state.assistant
                val snapshot = assistant.snapshot
                val scope = snapshot?.scopeId ?: snapshot?.runtimeId
                val enabled = nodeEnabled(tag)
                val blockers = buildList {
                    if (!state.online) add("offline")
                    if (scope.isNullOrBlank()) add("missing_scope")
                    if (snapshot?.fresh != true) add("snapshot_not_fresh")
                    if (assistant.loading) add("snapshot_loading")
                    if (assistant.readError != null) add("snapshot_read_error")
                    if (assistant.busy("assistant/settings/update")) add("settings_pending_or_unconfirmed")
                    if (assistant.busy("assistant/read")) add("read_pending_or_unconfirmed")
                    if (snapshot?.errorCode == "assistant_unavailable_on_device") add("unsupported_device")
                }
                modelControlsObservation = buildJsonObject {
                    put("tag", tag); put("atMs", SystemClock.elapsedRealtime()); put("uiEnabled", enabled)
                    put("online", state.online); put("fresh", snapshot?.fresh); put("loading", assistant.loading)
                    put("scopeId", scope); put("readError", assistant.readError); put("uiError", assistant.error)
                    put("errorCode", snapshot?.errorCode)
                    put("pendingActions", JsonArray(assistant.pendingActions.map(::JsonPrimitive)))
                    put("unconfirmedActions", JsonArray(assistant.unconfirmedActions.map(::JsonPrimitive)))
                    put("repositoryBlockers", JsonArray(blockers.map(::JsonPrimitive)))
                }
                // The repository can publish after a frame, before Compose has applied it to the button.
                // Require both evidence sources across frames; never click a disabled/stale control.
                stableFrames = if (blockers.isEmpty() && enabled) stableFrames + 1 else 0
                stableFrames >= 2
            }
        } catch (failure: AssertionError) {
            throw AssertionError("Model control did not become usable: $modelControlsObservation", failure)
        }
    }

    fun assertLunaModels(repository: PocketRepository, model: String) {
        val assistant = repository.state.value.assistant
        assertFalse("Model settings must finish saving and reconciliation before any send", assistant.busy("assistant/settings/update"))
        assertEquals("Coordinator must explicitly use pocketLiveModel", model, assistant.snapshot?.settings?.coordinatorModel)
        assertEquals("Work must explicitly use pocketLiveModel", model, assistant.snapshot?.settings?.model)
    }

    fun readModelCatalog(repository: PocketRepository, model: String): List<NativeModel> {
        // This is the same real catalog request used by the panel. Its Job joins loadAssistant,
        // including model/list; an absent generic read flag cannot prove that request ever ran.
        val request = repository.assistantAction(AssistantAction("assistant/read", buildJsonObject { put("models", true) }))
        fun observeCatalog() {
            val state = repository.state.value
            modelCatalogObservation = buildJsonObject {
                put("requestedModel", model); put("atMs", SystemClock.elapsedRealtime())
                put("requestCompleted", request.isCompleted); put("requestCancelled", request.isCancelled)
                put("fresh", state.assistant.snapshot?.fresh)
                put("readError", state.assistant.readError); put("modelError", state.assistant.modelError)
                // Only public model identifiers and names belong in live diagnostics.
                put("models", JsonArray(state.assistantModels.map { candidate -> buildJsonObject {
                    put("id", candidate.id); put("model", candidate.model); put("name", candidate.name)
                } }))
            }
        }
        try {
            await("The requested assistant model catalog must actually finish loading", 45_000) {
                observeCatalog()
                request.isCompleted
            }
            assertFalse("The assistant model catalog request was cancelled", request.isCancelled)
            val state = repository.state.value
            assertNull("The configured Luna catalog could not be read", state.assistant.modelError)
            assertNull("The configured Luna catalog read failed", state.assistant.readError)
            assertEquals("The catalog request must return a fresh snapshot", true, state.assistant.snapshot?.fresh)
            observeCatalog()
            return state.assistantModels
        } catch (failure: Throwable) {
            observeCatalog()
            throw AssertionError("Assistant catalog read failed: $modelCatalogObservation", failure)
        }
    }

    fun selectLunaModels(repository: PocketRepository, model: String) {
        val candidates = readModelCatalog(repository, model).filter { it.model == model }
        assertEquals("The completed live catalog must contain exactly one configured candidate for $model; " +
            "saved/default placeholders are not allowed. Actual catalog: $modelCatalogObservation",
            1, candidates.size)
        val candidate = candidates.single()
        val settings = repository.state.value.assistant.snapshot?.settings
        if (settings != null && settings.coordinatorModel == model && settings.model == model) {
            // Already explicitly selected through the app: verify the fresh server values, without reselecting.
            assertLunaModels(repository, model)
            if (exists("assistant-model-panel")) {
                compose.onNode(isDialog()).performSemanticsAction(SemanticsActions.Dismiss)
                frames(30)
            }
            return
        }
        awaitModelControl(repository, "assistant-model-open")
        compose.onNodeWithTag("assistant-model-open").assertIsEnabled().performClick()
        await("The real assistant model panel must open") { exists("assistant-model-panel") }
        for ((role, coordinator) in listOf("助理" to true, "工作" to false)) {
            val stored = repository.state.value.assistant.snapshot?.settings
            if ((if (coordinator) stored?.coordinatorModel else stored?.model) == model) continue
            awaitModelControl(repository, "assistant-model-retry")
            compose.onNode(hasText(role) and hasAnyAncestor(hasTestTag("assistant-model-role"))).performClick()
            frames(3)
            if (exists("assistant-model-choose")) compose.onNodeWithTag("assistant-model-choose").performClick()
            await("$role must expose the model catalog") { exists("model-search") }
            compose.onNodeWithTag("model-search").performTextReplacement(model)
            frames(3)
            val row = hasTestTag("model-row-${candidate.id}") and hasText(model)
            if (compose.onAllNodes(row).fetchSemanticsNodes().isEmpty()) {
                reveal("model-list", row)
            }
            compose.onNode(row).assertIsDisplayed().assertIsEnabled().performClick()
            frames(3)
            await("$role must persist the explicit Luna selection $model", 45_000) {
                val assistant = repository.state.value.assistant
                if (assistant.busy("assistant/settings/update") || assistant.loading || assistant.snapshot?.fresh != true) false else {
                    assertNull("Saving $role model failed", assistant.error)
                    assertNull("Reading back $role model failed", assistant.readError)
                    val saved = if (coordinator) assistant.snapshot?.settings?.coordinatorModel else assistant.snapshot?.settings?.model
                    saved == model
                }
            }
        }
        // A fresh server read verifies both explicit settings together, including a previously selected Luna.
        readModelCatalog(repository, model)
        assertLunaModels(repository, model)
        compose.onNode(isDialog()).performSemanticsAction(SemanticsActions.Dismiss)
        frames(30)
    }

}
