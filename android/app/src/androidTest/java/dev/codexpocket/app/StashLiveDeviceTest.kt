package dev.codexpocket.app

import android.content.Intent
import android.os.SystemClock
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.projectPathLabel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.UUID

/** Opt-in live QA: one AI title request and one empty chat; never taps the chat's Send button. */
@RunWith(AndroidJUnit4::class)
class StashLiveDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()

    private fun frames(count: Int = 1) {
        repeat(count) { compose.mainClock.advanceTimeByFrame(); compose.waitForIdle() }
    }

    private fun await(label: String, timeout: Long = 30_000, check: () -> Boolean) {
        val end = SystemClock.elapsedRealtime() + timeout
        while (SystemClock.elapsedRealtime() < end) {
            frames()
            if (check()) return
            Thread.sleep(40)
        }
        assertTrue(label, check())
    }

    private fun exists(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun text(tag: String) = compose.onNodeWithTag(tag).fetchSemanticsNode()
        .config[SemanticsProperties.EditableText].text

    private fun assertLunaModel(stash: StashService, model: String) {
        assertEquals("Stash must explicitly use pocketLiveModel before AI enqueue", model, stash.store.settings.value.model)
        val saved = pocketJson.parseToJsonElement(File(stash.store.root, ".stash.json").readText()).jsonObject
        assertEquals("The Stash Luna selection must be persisted on disk", model, saved["model"]?.jsonPrimitive?.contentOrNull)
    }

    private fun selectLunaModel(stash: StashService, model: String) {
        assertTrue("Existing Stash AI jobs must be resolved outside this test before changing their global model",
            stash.ai.state.value.jobs.isEmpty() && stash.ai.state.value.running == null)
        val opener = hasText(stash.store.settings.value.model ?: "默认模型") and hasClickAction() and
            hasAnyAncestor(hasTestTag("stash-editor"))
        compose.onNode(opener).performScrollTo().assertIsEnabled().performClick()
        frames(30)
        val menu = SemanticsMatcher.expectValue(SemanticsProperties.PaneTitle, "模型")
        val choice = hasText(model) and hasClickAction() and hasAnyAncestor(menu)
        await("The real Stash model menu must offer the exact configured Luna ID $model; no default fallback", 45_000) {
            val emptyCatalog = hasText("电脑没有提供模型列表") or hasText("连接电脑后可选择模型")
            assertTrue("The Stash model catalog is unavailable; cannot select $model",
                compose.onAllNodes(emptyCatalog and hasAnyAncestor(menu)).fetchSemanticsNodes().isEmpty())
            compose.onAllNodes(choice).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNode(choice).performScrollTo().assertIsEnabled().performClick()
        await("Stash must save the selected Luna model $model") { stash.store.settings.value.model == model }
        frames(30)
        assertLunaModel(stash, model)
        compose.onNode(hasText(model) and hasClickAction() and hasAnyAncestor(hasTestTag("stash-editor"))).assertExists()
    }

    @Test fun liveTitleReturnsToNoteAndImplementCreatesOnlyAnUnsentDraft() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        assumeTrue("Requires -e pocketStashLive true", InstrumentationRegistry.getArguments().getString("pocketStashLive") == "true")
        val context = instrumentation.targetContext
        assumeTrue("Only the QA application may run this live test", context.packageName.startsWith("dev.codexpocket.app.qa"))
        // Check persisted work before accessing the lazy StashService, which automatically drains on connection.
        val liveModel = requireLunaLivePreconditions(context, "stash-live-result.json")
        val application = context.applicationContext as PocketApplication
        val stash = application.stash
        runBlocking { withTimeout(10_000) { stash.store.loaded.first { it } } }
        val existingIds = stash.store.notes.value.map { it.id }.toSet()
        val protectedNotes = listOf(1, 2).associateWith { stash.store.note(it)?.let { note -> note.title to note.body } }
        compose.mainClock.autoAdvance = false
        val evidence = linkedMapOf<String, JsonElement>("status" to JsonPrimitive("started"), "requestedModel" to JsonPrimitive(liveModel))
        val destination = File(checkNotNull(context.getExternalFilesDir(null)), "stash-live-result.json")
        var ownedId: Int? = null
        var stage = "create fixture note"
        try {
            assertTrue("An existing Stash AI job appeared before the fixture was created; no user jobs will be removed",
                stash.ai.state.value.jobs.isEmpty() && stash.ai.state.value.running == null)
            val note = runBlocking {
                val draft = stash.store.draft()
                check(draft.id !in existingIds)
                ownedId = draft.id
                checkNotNull(stash.store.save(draft.copy(body = "QA_STASH_LIVE_${UUID.randomUUID()}\n\n" +
                    "想把每周读书的感想整理成一页笔记，记录书名、喜欢的段落和一个小收获。这是测试便签，只验证标题和草稿回填，不执行开发任务。")))
            }
            evidence["noteId"] = JsonPrimitive(note.id)
            val intent = Intent(context, MainActivity::class.java).putExtra(MainActivity.OPEN_STASH, note.id)
            ActivityScenario.launch<MainActivity>(intent).use {
                stage = "connect paired computer"
                await("The existing paired QA computer must connect", 60_000) {
                    application.locations.active.value?.state?.value?.online == true
                }
                val repository = application.repository
                assertTrue("Installed backend must advertise stash/ai", repository.stashAiAvailable)
                await("MainActivity must open the test note") { exists("stash-editor") }
                compose.onNodeWithText("#${note.id}").assertExists()
                compose.onNodeWithTag("stash-body").assertTextEquals(note.body)
                assertEquals("", text("stash-title"))

                stage = "select and persist Luna through the Stash model menu"
                selectLunaModel(stash, liveModel)
                evidence["selectedModel"] = JsonPrimitive(stash.store.settings.value.model)
                stage = "AI title through the paired computer"
                assertTrue("A user Stash AI job appeared before enqueue; live test stopped without removing it",
                    stash.ai.state.value.jobs.isEmpty() && stash.ai.state.value.running == null)
                assertLunaModel(stash, liveModel)
                compose.onNodeWithText("生成标题").performScrollTo().assertIsEnabled().performClick()
                await("The AI title must be applied to the stored note and its editor", 190_000) {
                    assertEquals("Stash model changed while the title request was pending", liveModel, stash.store.settings.value.model)
                    val failure = stash.ai.state.value.messages.lastOrNull { it.note == note.id }
                    assertNull("Live Stash AI failed: ${failure?.text}", failure)
                    val updated = stash.store.note(note.id)
                    updated != null && updated.title.isNotBlank() && updated.revision > note.revision &&
                        stash.ai.state.value.pending(note.id).isEmpty() && text("stash-title") == updated.title
                }
                val titled = checkNotNull(stash.store.note(note.id))
                assertEquals("Title generation must keep the original body", note.body, titled.body)
                assertEquals(titled.title, checkNotNull(StashFile.decode(File(stash.store.root, "${note.id}.md").readText(), note.id)).title)
                evidence["aiTitle"] = JsonPrimitive(titled.title)
                evidence["aiRevision"] = JsonPrimitive(titled.revision)

                stage = "implement and select D:/codex2"
                compose.onNodeWithTag("stash-implement").performClick()
                frames(30)
                compose.onNodeWithText("直接在项目里开发").performClick()
                await("Implement must open the ordinary project creation page") { exists("project-submit") }
                frames(30)
                val project = repository.state.value.chats.asSequence().filter { it.key.computerId == repository.state.value.computerId }
                    .map { it.cwd }.firstOrNull { nativeProjectPathKey(it) == nativeProjectPathKey("D:/codex2") }
                if (project != null) {
                    compose.onNodeWithTag("project-picker-open").performScrollTo().performClick()
                    await("Project picker must open") { exists("project-search") }
                    frames(30)
                    compose.onNodeWithTag("project-search").performTextReplacement("codex2")
                    frames(3)
                    val choice = hasText(projectPathLabel(project)) and hasAnyAncestor(hasTestTag("project-list"))
                    compose.onNodeWithTag("project-list").performScrollToNode(choice)
                    compose.onNode(choice).performClick()
                    frames(30)
                } else {
                    // The same creation UI supports a real directory absent from recent conversations.
                    if (!exists("project-path")) compose.onNodeWithTag("project-manual").performScrollTo().performClick()
                    frames(30)
                    compose.onNodeWithTag("project-path").performScrollTo().performTextReplacement("D:/codex2")
                    frames(3)
                    compose.onNodeWithTag("project-path").performImeAction()
                    frames(3)
                }
                val previous = repository.state.value.selected?.key
                compose.onNodeWithTag("project-submit").assertIsEnabled().performClick()
                stage = "empty conversation and draft backfill"
                await("Creation must return a new conversation with the Stash draft", 120_000) {
                    val state = repository.state.value
                    assertNull("Create failed: ${state.actionStatus["create"]?.error}", state.actionStatus["create"]?.error)
                    state.selected?.key?.let { it != previous } == true &&
                        state.conversationLoadState == ConversationLoadState.Ready && state.draft?.text?.contains(note.marker) == true &&
                        exists("composer-input") && !exists("project-submit")
                }
                val chat = checkNotNull(repository.state.value.selected)
                val expected = StashText.handoff(titled, false)
                assertEquals(nativeProjectPathKey("D:/codex2"), nativeProjectPathKey(chat.cwd))
                frames(30)
                compose.onNodeWithTag("composer-input").assertTextEquals(expected)
                assertTrue(expected.contains(note.marker))
                assertTrue(StashText.wire(expected) { titled }.contains(note.body))
                val observeUntil = SystemClock.elapsedRealtime() + 2_000
                do {
                    frames()
                    val state = repository.state.value
                    assertEquals(chat.key, state.selected?.key)
                    assertEquals("Draft must remain unsent", expected, state.draft?.text)
                    assertFalse("Implement must not dispatch a message", state.sendBusy)
                    assertNull("No native turn may start", state.timeline.activeTurn)
                    assertTrue("New conversation must contain no turns", state.timeline.turns.isEmpty())
                    assertTrue("No user message may be admitted", state.timeline.items.values.none { it.type == "userMessage" })
                    assertTrue(state.timeline.outgoingMessages.isEmpty())
                    assertTrue(state.nativeQueue.isEmpty())
                    assertTrue("The note must not be linked by a send", stash.store.note(note.id)!!.links.isEmpty())
                    assertEquals(StashStatus.Collect, stash.store.note(note.id)!!.status)
                    Thread.sleep(40)
                } while (SystemClock.elapsedRealtime() < observeUntil)
                evidence["conversation"] = JsonPrimitive(chat.key.encoded)
                evidence["project"] = JsonPrimitive(chat.cwd)
                evidence["draft"] = JsonPrimitive(expected)
                evidence["automaticSend"] = JsonPrimitive(false)
                evidence["status"] = JsonPrimitive("passed")
            }
        } catch (failure: Throwable) {
            evidence["status"] = JsonPrimitive("failed")
            evidence["stage"] = JsonPrimitive(stage)
            evidence["failure"] = JsonPrimitive(failure.message.orEmpty())
            throw failure
        } finally {
            try {
                evidence["persistedModel"] = JsonPrimitive(stash.store.settings.value.model)
                ownedId?.let { id ->
                    check(id !in existingIds)
                    stash.ai.state.value.pending(id).forEach { stash.ai.cancel(it.id) }
                    runBlocking { stash.store.discard(id) }
                    evidence["removedFixtureNote"] = JsonPrimitive(id)
                }
                protectedNotes.forEach { (id, original) ->
                    assertEquals("Existing Stash #$id text must be preserved", original, stash.store.note(id)?.let { it.title to it.body })
                }
            } finally { destination.writeText(JsonObject(evidence).toString()) }
        }
    }
}
