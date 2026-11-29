package dev.codexpocket.app

import android.content.Intent
import android.graphics.Bitmap
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.PixelCopy
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

/** Real UI only. A run ID owns one conversation; a saved send intent is never sent again on resume. */
@RunWith(AndroidJUnit4::class)
class AssistantIntelligenceLiveDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    internal val ui by lazy { AssistantLiveUi(compose) }
    internal lateinit var repository: PocketRepository
    internal lateinit var outbox: AssistantOutbox
    internal lateinit var directory: File
    internal lateinit var phase: String
    internal lateinit var runId: String
    internal val record = linkedMapOf<String, JsonElement>()
    internal val run = linkedMapOf<String, JsonElement>()
    private val commandSources = IntelligenceCommandSources()
    internal fun commandScope(id: String, entry: Map<String, JsonElement> = record) = commandSources.read(this, id, entry)
    private var lastEvidenceAt = 0L
    private var lastUiStep: String? = null
    internal val snapshot get() = checkNotNull(repository.state.value.assistant.snapshot)
    internal val conversation get() = ((if (phase == "controls-window") record["conversationId"] else null)
        ?: run.getValue("conversationId")).jsonPrimitive.content
    private val journalName get() = when (phase) { "background-repair" -> "repair.json"; "controls-window" -> "controls.json"; else -> "$phase.json" }
    internal val marker get() = "IQA_${runId}_$phase"
    internal val outputPath get() = run.getValue("outputPath").jsonPrimitive.content

    @After fun clearUiObserver() {
        ui.beforeFrame = null
    }

    @Test fun intelligenceStage() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val args = InstrumentationRegistry.getArguments()
        assumeTrue("Requires -e pocketAssistantIntelligence true", args.getString("pocketAssistantIntelligence") == "true")
        val context = instrumentation.targetContext
        assumeTrue("QA application only", context.packageName.startsWith("dev.codexpocket.app.qa"))
        assertEquals("Intelligence QA only permits the exact Luna model; no fallback", Model, args.getString("pocketLiveModel"))
        runId = args.getString("pocketIntelligenceRun").orEmpty()
        require(runId.matches(Regex("[A-Za-z0-9_-]{1,64}"))) { "Supply a stable -e pocketIntelligenceRun <run-id> to start/resume" }
        phase = args.getString("pocketIntelligenceStage").orEmpty()
        require(phase in setOf("query", "question", "simple-read", "live-commentary", "session-reference") + IntelligenceTaskStages) {
            "Use -e pocketIntelligenceStage query, question, simple-read, live-commentary, session-reference, ${IntelligenceTaskStages.joinToString()}"
        }
        directory = File(checkNotNull(context.getExternalFilesDir(null)), "assistant-intelligence/$runId").apply { mkdirs() }
        run.putAll(readJson(File(directory, "run.json")))
        record.putAll(readJson(File(directory, journalName)))
        if (record["status"] == JsonPrimitive("passed")) {
            archiveFailureFields(); save()
            return // Completed stages are evidence, never another model call.
        }
        if (phase !in setOf("query", "simple-read", "live-commentary", "session-reference")) require(run["conversationId"] != null) { "Run query first with this run ID" }
        if (phase == "question") require(readJson(File(directory, "query.json"))["status"] == JsonPrimitive("passed")) {
            "The query stage must finish before the format question"
        }
        requireTaskStagePrerequisite()
        val requestedOutput = args.getString("pocketIntelligenceOutput") ?: run["outputPath"]?.jsonPrimitive?.content ?: OutputRoot
        require(requestedOutput.replace('\\', '/') == requestedOutput && requestedOutput.split('/').none { it == ".." || it == "." } &&
            (requestedOutput == OutputRoot || requestedOutput.startsWith("$OutputRoot/")) && requestedOutput.none { it == '\n' || it == '\r' || it == '"' }) {
            "All test output must stay under $OutputRoot"
        }
        run["outputPath"]?.let { assertEquals("Resume must keep the original output directory", it.jsonPrimitive.content, requestedOutput) }
        if (phase != "controls-window") { run["outputPath"] = JsonPrimitive(requestedOutput); saveRun() }
        else assertEquals("Controls reuse the authorized report path", requestedOutput, outputPath)
        outbox = AssistantOutbox(context.getSharedPreferences("assistant-drafts-v2", 0))
        val savedStages = directory.listFiles { f -> f.extension == "json" && f.name != "run.json" }.orEmpty().map(::readJson)
        val savedSends = savedStages.flatMap { listOf(it) + listOfNotNull(it["formatFollowup"] as? JsonObject) }
        val allowed = outbox.all().filter { message -> savedSends.any { saved ->
            saved["model"] == JsonPrimitive(Model) && saved["sendAttempted"] == JsonPrimitive(true) && saved["prompt"] == JsonPrimitive(message.text) &&
                saved["conversationId"] == JsonPrimitive(message.binding.conversationId)
        } }.map { it.commandId }.toSet()
        requireLunaLivePreconditions(context, "assistant-intelligence-preflight.json", if (phase == "storage") emptySet() else allowed)
        val application = context.applicationContext as PocketApplication
        compose.mainClock.autoAdvance = false
        archiveFailureFields()
        record["stage"] = JsonPrimitive(phase); record["runId"] = JsonPrimitive(runId); record["model"] = JsonPrimitive(Model)
        record["status"] = JsonPrimitive("running"); save()
        ui.beforeFrame = {
            if (ui.step != lastUiStep || SystemClock.elapsedRealtime() - lastEvidenceAt > 2_000) {
                record["uiStep"] = JsonPrimitive(ui.step)
                record["uiStepAtMs"] = JsonPrimitive(SystemClock.elapsedRealtime())
                if (::repository.isInitialized) observe()
                save(); lastUiStep = ui.step; lastEvidenceAt = SystemClock.elapsedRealtime()
            }
        }
        ActivityScenario.launch<MainActivity>(Intent(context, MainActivity::class.java)).use {
            try {
                ui.await("Paired computer must connect", 60_000) { application.locations.active.value?.state?.value?.online == true }
                repository = application.repository
                ui.navigate("assistant-pocket-button", "assistant-workspace-draft")
                ui.await("Assistant must prepare automatically", 60_000) { repository.state.value.assistant.snapshot?.prepared == true }
                if (phase in setOf("storage", "session-reference") || record["sendAttempted"] == JsonPrimitive(true)) ui.assertLunaModels(repository, Model)
                else ui.selectLunaModels(repository, Model)
                if (phase != "controls-window") openRunConversation()
                when (phase) {
                    "query" -> projectQuery()
                    "simple-read" -> simpleProjectRead()
                    "live-commentary" -> liveProjectCommentary()
                    "session-reference" -> sessionReference()
                    "question" -> runFormatQuestion()
                    else -> runTaskStage()
                }
                capture("passed")
                archiveFailureFields()
                record["status"] = JsonPrimitive("passed"); observe(); save()
            } catch (failure: Throwable) {
                record["status"] = JsonPrimitive("failed"); record["failure"] = JsonPrimitive(failure.message.orEmpty())
                if (::repository.isInitialized) observe()
                save() // Persist failure even if the screenshot/Compose idling path is unhealthy.
                runCatching { capture("failed") }.onFailure { record["screenshotError"] = JsonPrimitive(it.message.orEmpty()) }
                save(); throw failure
            }
        }
    }

    internal fun save() = writeJson(File(directory, journalName), JsonObject(record))
    internal fun saveRun() = writeJson(File(directory, "run.json"), JsonObject(run))
    private fun archiveFailureFields() {
        if ("failure" !in record && "screenshotError" !in record) return
        val previous = JsonObject(record.filterKeys { it in setOf("failure", "screenshotError", "screenshot:failed", "screenshotWindow:failed") })
        record["failureHistory"] = JsonArray((record["failureHistory"] as? JsonArray).orEmpty() + previous)
        record.remove("failure"); record.remove("screenshotError")
    }
    internal fun strings(key: String) = (record[key] as? JsonArray).orEmpty().map { it.jsonPrimitive.content }.toSet()
    internal fun rememberIds(key: String, values: Collection<String>) {
        if (key !in record) { record[key] = JsonArray(values.map(::JsonPrimitive)); save() }
    }
    internal fun observe() {
        val pocket = repository.state.value
        val state = pocket.assistant
        val current = state.snapshot
        val host = pocket.runtimes.firstOrNull { it.id == current?.runtimeId }
        record["observation"] = buildJsonObject {
            put("atMs", SystemClock.elapsedRealtime()); put("conversationId", state.snapshot?.conversationId)
            put("fresh", state.snapshot?.fresh); put("readError", state.readError); put("error", state.error)
            put("computerId", pocket.computerId); put("online", pocket.online); put("connectionPhase", pocket.connectionPhase)
            put("loading", state.loading); put("enabled", current?.enabled); put("prepared", current?.prepared)
            put("ready", current?.ready); put("acceptingMessages", current?.acceptingMessages); put("paused", current?.paused)
            put("preparationStatus", current?.preparationStatus); put("prepReady", current?.prepReady)
            put("preparationError", state.preparationError); put("preparationFailure", state.preparationFailure)
            put("preparationWaiting", current?.preparationWaiting); put("messageWaiting", current?.messageWaiting)
            put("needsAutomaticPreparation", current?.needsAutomaticPreparation); put("errorCode", current?.errorCode)
            put("dispatchInFlight", current?.dispatchInFlight); put("protocolVersion", current?.protocolVersion)
            put("runtimeId", current?.runtimeId); put("scopeId", current?.scopeId); put("assistantId", current?.assistantId)
            put("selectedRuntimeId", current?.selectedRuntimeId); put("selectedConversationId", state.selectedConversationId)
            put("coordinatorThreadId", current?.coordinatorThreadId); put("activeCoordinatorOperationId", current?.activeCoordinatorOperationId)
            put("streamingCoordinatorOpId", state.streamingCoordinatorOpId)
            put("pendingActions", JsonArray(state.pendingActions.map(::JsonPrimitive)))
            put("unconfirmedActions", JsonArray(state.unconfirmedActions.map(::JsonPrimitive)))
            put("startupStages", JsonArray(current?.startupStages.orEmpty().map { stage -> buildJsonObject {
                put("id", stage.id); put("status", stage.status); put("recoveryAction", stage.recoveryAction)
            } }))
            put("host", buildJsonObject {
                put("present", host != null); put("id", host?.id); put("role", host?.role); put("online", host?.online)
                put("readinessStage", host?.readinessStage); put("readinessTimedOut", host?.readinessTimedOut)
            })
            put("coordinatorModel", state.snapshot?.settings?.coordinatorModel); put("workModel", state.snapshot?.settings?.model)
            put("replyPersonality", state.snapshot?.settings?.personality); put("replyTone", state.snapshot?.settings?.tone)
            put("operations", JsonArray(state.snapshot?.operations.orEmpty().map { op -> buildJsonObject {
                put("id", op.id); put("taskId", op.taskId); put("phase", op.phase.name); put("questionKind", op.question?.kind?.name)
                put("role", op.role); put("suspended", op.suspended); put("threadId", op.threadId); put("conversationId", op.conversationId)
                put("questionRequestId", op.question?.requestId); put("question", op.question?.text)
                put("heldInputs", JsonArray(op.heldInputs.map { held -> buildJsonObject {
                    put("callId", held.callId); put("requestId", held.requestId); put("text", held.text)
                    put("terminal", held.terminal.name); put("resolution", held.resolution.name); put("answer", held.answer.name)
                } }))
            } }))
            put("recoveries", JsonArray(state.snapshot?.recoveries.orEmpty().map { recovery -> buildJsonObject {
                put("operationId", recovery.operationId); put("requestId", recovery.requestId)
            } }))
            put("tasks", JsonArray(state.snapshot?.tasks.orEmpty().map { task -> buildJsonObject {
                put("id", task.id); put("status", task.status.name); put("conversationId", task.conversationId)
            } }))
            record["commandId"]?.jsonPrimitive?.content?.let { id ->
                put("outboxStatus", outbox.all().singleOrNull { it.commandId == id }?.status)
            }
        }
    }
    internal fun await(label: String, timeout: Long = 240_000, check: () -> Boolean) = ui.await(label, timeout) {
        ui.assertLunaModels(repository, Model)
        if (SystemClock.elapsedRealtime() - lastEvidenceAt > 2_000) { observe(); save(); lastEvidenceAt = SystemClock.elapsedRealtime() }
        check()
    }
    internal fun capture(label: String) {
        val file = File(directory, "$phase-$label.png")
        record.remove("screenshot:$label"); record.remove("screenshotWindow:$label"); save()
        val copied = CompletableFuture<Pair<Bitmap, JsonObject>>()
        val main = Handler(Looper.getMainLooper())
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        // Post rather than runOnMainSync so the same timeout also covers finding the current window.
        main.post {
            if (copied.isDone) return@post
            try {
                val activity = checkNotNull(ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(Stage.RESUMED)
                    .filterIsInstance<MainActivity>().singleOrNull {
                        it.packageName == context.packageName && it.application === context.applicationContext && !it.isFinishing && !it.isDestroyed
                    }) { "No unique resumed QA MainActivity for screenshot $label" }
                val decor = activity.window.decorView
                check(decor.isAttachedToWindow && decor.width > 0 && decor.height > 0) { "QA window has no capture surface" }
                val displayId = checkNotNull(decor.display) { "QA window is not on a display" }.displayId
                val bitmap = Bitmap.createBitmap(decor.width, decor.height, Bitmap.Config.ARGB_8888)
                val window = buildJsonObject {
                    put("source", "MainActivity.window PixelCopy"); put("displayId", displayId); put("taskId", activity.taskId)
                    put("widthPx", bitmap.width); put("heightPx", bitmap.height)
                    put("separateWindowsIncluded", false) // IME and other windows are outside this Activity surface.
                }
                try {
                    PixelCopy.request(activity.window, bitmap, { result ->
                        if (result == PixelCopy.SUCCESS) {
                            if (!copied.complete(bitmap to window)) bitmap.recycle() // A timed-out request still owns its bitmap until this callback.
                        } else {
                            bitmap.recycle()
                            copied.completeExceptionally(AssertionError("QA window PixelCopy failed at $label: result=$result, display=$displayId"))
                        }
                    }, main)
                } catch (failure: Throwable) {
                    bitmap.recycle(); throw failure
                }
            } catch (failure: Throwable) { copied.completeExceptionally(failure) }
        }
        try {
            val (bitmap, window) = copied.get(5, TimeUnit.SECONDS)
            file.outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
            check(file.length() > 0)
            record["screenshot:$label"] = JsonPrimitive(file.absolutePath)
            record["screenshotWindow:$label"] = window
            save()
        } catch (failure: TimeoutException) {
            throw AssertionError("QA MainActivity PixelCopy timed out after 5 seconds at $phase/$label", failure)
        } finally {
            copied.cancel(false)
            copied.whenComplete { image, _ -> image?.first?.recycle() }
        }
    }

    private fun openRunConversation() {
        if (run["conversationId"] == null) {
            require(phase in setOf("query", "simple-read", "live-commentary", "session-reference"))
            if (run["createAttempted"] != JsonPrimitive(true)) {
                run["previousConversations"] = JsonArray((repository.state.value.assistant.conversations.map { it.id } + listOfNotNull(snapshot.conversationId)).distinct().map(::JsonPrimitive))
                run["createAttempted"] = JsonPrimitive(true); saveRun()
                ui.createConversation()
            }
            val previous = run.getValue("previousConversations").jsonArray.map { it.jsonPrimitive.content }
            await("The one requested QA conversation must be created; never click create twice", 30_000) {
                snapshot.conversationId?.let { it !in previous } == true && !repository.state.value.assistant.loading
            }
            run["conversationId"] = JsonPrimitive(snapshot.conversationId); saveRun()
        }
        selectConversation(conversation)
        await("The run conversation must finish reading", 30_000) {
            val state = repository.state.value.assistant
            state.selectedConversationId == conversation && state.snapshot?.conversationId == conversation && !state.loading && state.readError == null
        }
        ui.settled("assistant-workspace-draft")
    }
    internal fun selectConversation(id: String) {
        if (snapshot.conversationId == id) { ui.settled("assistant-workspace-draft"); return }
        ui.navigate("assistant-title-menu", "assistant-menu:History")
        ui.navigate("assistant-menu:History", "assistant-history")
        val tag = "assistant-conversation:$id"
        ui.reveal("assistant-history", hasTestTag(tag), key = id)
        ui.navigate(tag, "assistant-workspace-draft")
        await("History must select the recorded conversation", 30_000) { snapshot.conversationId == id && !repository.state.value.assistant.loading }
        ui.settled("assistant-workspace-draft")
    }

    internal fun saveMessageRecord(entry: MutableMap<String, JsonElement>, evidenceKey: String?) {
        if (evidenceKey != null) record[evidenceKey] = JsonObject(entry)
        save()
    }
    internal fun sendOnce(body: String, entry: MutableMap<String, JsonElement> = record, evidenceKey: String? = null): String {
        val prompt = "$body\n\n本轮验证标识：$marker。不要创建或修改记忆、定时任务。"
        val binding = snapshot.composerBinding(repository.state.value.assistant.computerId)
        if (entry["sendAttempted"] != JsonPrimitive(true)) {
            entry["priorOperations"] = JsonArray(snapshot.operations.map { JsonPrimitive(it.id) })
            entry["priorReplies"] = JsonArray(repository.state.value.assistant.messages.map { JsonPrimitive(it.id) })
            entry["priorTasks"] = JsonArray(snapshot.tasks.map { JsonPrimitive(it.id) })
            entry["prompt"] = JsonPrimitive(prompt); entry["conversationId"] = JsonPrimitive(conversation)
            entry["model"] = JsonPrimitive(Model)
            saveMessageRecord(entry, evidenceKey)
            assertTrue("Do not overwrite an unrelated draft in the QA conversation", ui.draftText().isNullOrBlank() || ui.draftText() == prompt)
            compose.onNodeWithTag("assistant-workspace-draft").performTextReplacement(prompt)
            val preferences = InstrumentationRegistry.getInstrumentation().targetContext.getSharedPreferences("assistant-drafts-v2", 0)
            await("Draft must persist in its conversation before sending", 20_000) {
                snapshot.conversationId == conversation && ui.draftText() == prompt &&
                    preferences.getString("main:${binding.scopeKey}", null) == prompt && ui.sendEnabled()
            }
            ui.assertLunaModels(repository, Model)
            entry["sendAttempted"] = JsonPrimitive(true); saveMessageRecord(entry, evidenceKey) // A crash after this point is observation-only on resume.
            compose.onNodeWithTag("assistant-workspace-send").assertIsEnabled().performClick()
        } else assertEquals("A resumed phase must keep its original prompt", prompt, entry["prompt"]?.jsonPrimitive?.content)
        var outgoing: AssistantOutgoingMessage? = null
        await("The recorded UI send must have one outbox identity; no automatic resend", 20_000) {
            val matches = outbox.messages(binding).filter { it.text == prompt }
            assertTrue("Duplicate UI sends detected", matches.size <= 1)
            outgoing = matches.singleOrNull(); outgoing != null
        }
        val id = checkNotNull(outgoing).commandId
        entry["commandId"]?.let { assertEquals("The same send identity must survive resume", it.jsonPrimitive.content, id) }
        entry["commandId"] = JsonPrimitive(id); saveMessageRecord(entry, evidenceKey)
        return id
    }
    internal fun completedReply(commandId: String, allowTasks: Boolean = false,
        entry: MutableMap<String, JsonElement> = record, evidenceKey: String? = null, checkState: () -> Unit = {}): String {
        fun ids(key: String) = (entry[key] as? JsonArray).orEmpty().map { it.jsonPrimitive.content }.toSet()
        var replies = emptyList<AssistantChatMessage>()
        await("The real coordinator must complete this request") {
            checkState()
            val outgoing = outbox.all().single { it.commandId == commandId }
            assertNotEquals("The actual send failed", "rejected", outgoing.status)
            val state = repository.state.value.assistant
            if (!allowTasks) assertTrue("This phase must not start execution tasks", snapshot.tasks.all { it.id in ids("priorTasks") })
            val scope = commandScope(commandId, entry)
            scope.requireNoFailure()
            val operations = scope.operations
            replies = state.messages.filter { it.id !in ids("priorReplies") && it.role == "Assistant" && it.text.isNotBlank() &&
                operations.any { op -> op.id == it.operationId && op.phase == AssistantOperationPhase.Completed } }
            outgoing.status == "accepted" && replies.isNotEmpty() && scope.completed
        }
        entry["replies"] = JsonArray(replies.map { buildJsonObject { put("id", it.id); put("operationId", it.operationId); put("text", it.text) } }); saveMessageRecord(entry, evidenceKey)
        return replies.last().text
    }

    private fun projectQuery() {
        val id = sendOnce("请完整检查 D:/codex2 项目当前所有会话的状态，按运行中、等待回答、失败、空闲分别汇总数量和名称。请继续读取直到目录完整，区分未加载与运行中；若仍不完整，明确说出缺口。只读查询，不启动任务或改动文件。完成后给我一两条可点击的下一步建议。")
        val reply = completedReply(id)
        val suggestions = ReplySuggestions.of(reply)
        assertTrue("The completed reply must supply usable suggestion chips", suggestions.isNotEmpty())
        record["projectChatsObserved"] = JsonPrimitive(repository.state.value.chats.count { nativeProjectPathKey(it.cwd) == nativeProjectPathKey("D:/codex2") })
        // The reply and observed inventory are retained for the parent's pagination/semantic review.
        val before = outbox.all().map { it.commandId }.toSet()
        if (ui.draftText() != suggestions.first()) {
            assertTrue("Do not overwrite another draft to expose suggestions", ui.draftText().isNullOrBlank())
            await("A real suggestion chip must be offered", 20_000) { ui.exists("assistant-reply-suggestion:0") }
            capture("reply-and-chip")
            compose.onNodeWithTag("assistant-reply-suggestion:0").assertIsDisplayed().performClick()
        }
        await("The chip must only fill the composer", 10_000) { ui.draftText() == suggestions.first() }
        repeat(20) {
            ui.frames(); assertEquals("Suggestion must not send", before, outbox.all().map { it.commandId }.toSet())
            assertNull("Suggestion must not start a reply", snapshot.activeCoordinatorOperationId)
            Thread.sleep(50)
        }
        record["suggestionDraft"] = JsonPrimitive(ui.draftText()); capture("chip-filled-unsent")
        record["semanticReview"] = JsonPrimitive("Review the saved reply against the complete backend directory; behavioral completion alone is not an intelligence score")
        compose.onNodeWithTag("assistant-workspace-draft").performTextReplacement(""); ui.frames(2)
    }

    companion object {
        internal const val Model = "gpt-6-luna"
        internal const val OutputRoot = "D:/codex2/.local/intelligence-qa-20261127"
        internal fun readJson(file: File): JsonObject = if (file.exists()) pocketJson.parseToJsonElement(file.readText()).jsonObject else buildJsonObject {}
        private fun writeJson(file: File, value: JsonObject) {
            val temporary = File(file.parentFile, ".${file.name}.tmp")
            temporary.writeText(value.toString()); check(temporary.renameTo(file)) { "Cannot persist ${file.name}" }
        }
    }
}
