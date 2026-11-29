package dev.codexpocket.app

import android.os.SystemClock
import androidx.compose.ui.test.*
import androidx.test.platform.app.InstrumentationRegistry
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.extractAssistantReferences
import dev.codexpocket.app.ui.projectName
import dev.codexpocket.wire.PocketConnection
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.commonmark.parser.Parser

private const val ReferenceProject = "D:/codex2"
private const val ReferencePrompt = "帮我看看 D:/codex2 最近一条会话在忙什么，你先读一下再跟我讲讲，留个原对话入口就行。只读，不改文件。"

private data class SessionReference(val messageId: String, val title: String, val target: ThreadDeepLink) {
    val tag get() = "assistant-reference:${target.nativeId}"
    val matcher get() = hasTestTag(tag) and hasAnyAncestor(hasTestTag("assistant-message:$messageId"))
    fun json() = buildJsonObject {
        put("id", target.nativeId); put("messageId", messageId); put("title", title); put("target", target.url)
    }
}

/** One durable read-only send, followed by a physical card tap and the real root Back action. */
internal fun AssistantIntelligenceLiveDeviceTest.sessionReference() {
    val context = InstrumentationRegistry.getInstrumentation().targetContext
    if (record["sendAttempted"] != JsonPrimitive(true)) {
        val binding = snapshot.composerBinding(repository.state.value.assistant.computerId)
        val preferences = context.getSharedPreferences("assistant-drafts-v2", 0)
        assertNull("The new conversation must have no selected UI project", preferences.getString("project:main:${binding.scopeKey}", null))
        assertNull("The new conversation must have no task target", preferences.getString("target:main:${binding.scopeKey}", null))
        compose.onNodeWithTag("assistant-workspace-project").assertDoesNotExist()
        rememberIds("priorJobs", snapshot.jobs.map { it.taskId })
        record["project"] = JsonPrimitive(ReferenceProject)
        record["projectSelection"] = JsonPrimitive("none; explicit path in message only")
        save()
    }
    val command = sendOnce(ReferencePrompt)
    if (!hasRecordedReferenceCompletion(command)) {
        completedReply(command, checkState = { assertReferenceReadOnly(command) })
        recordReferenceRequests(command)
    } else await("Previously completed reply must still match the saved operation and text", 30_000) {
        val state = repository.state.value.assistant
        record.getValue("replies").jsonArray.all { raw ->
            val saved = raw.jsonObject
            state.messages.any { it.id == saved.string("id") && it.text == saved.string("text") && it.operationId == saved.string("operationId") } &&
                snapshot.operations.any { it.id == saved.string("operationId") && it.phase == AssistantOperationPhase.Completed }
        }
    }
    assertReferenceReadOnly(command)

    val replies = record.getValue("replies").jsonArray.map { it.jsonObject }
    val markdown = Parser.builder().build()
    val references = replies.flatMap { message ->
        val text = ReplySuggestions.strip(message.getValue("text").jsonPrimitive.content)
        extractAssistantReferences(markdown.parse(text)).mapNotNull { link ->
            // Bare UUIDs and code examples cannot satisfy the native-title Markdown contract.
            val title = link.title.takeIf(String::isNotBlank) ?: return@mapNotNull null
            val target = ThreadDeepLink.parse(link.url) ?: return@mapNotNull null
            SessionReference(message.getValue("id").jsonPrimitive.content, title, target)
        }
    }
    record["references"] = JsonArray(references.map { it.json() }); save()
    assertTrue("The completed reply must include a titled codex://threads/<UUID> Markdown reference", references.isNotEmpty())
    val previous = record["reference"] as? JsonObject
    val reference = if (previous == null) references.first() else checkNotNull(references.firstOrNull {
        it.target.url == previous.string("target") && it.messageId == previous.string("messageId") && it.title == previous.string("title")
    }) { "The saved reference must retain its native ID, title and message on resume" }
    val body = replies.single { it.string("id") == reference.messageId }.string("text")
    val introduction = threadTextLinks(body).sortedByDescending { it.start }.fold(body) { text, link -> text.removeRange(link.start, link.end) }
    record["introduction"] = JsonPrimitive(introduction)
    record["reference"] = reference.json()
    record["coordinatorThreadId"] = JsonPrimitive(snapshot.coordinatorThreadId)
    save()

    val card = ui.reveal("assistant-chat-list", reference.matcher, key = "message:${reference.messageId}",
        checkState = { assertReferenceReadOnly(command) })
    card.assertHasClickAction()
    val origin = repository.state.value
    val store = checkNotNull(origin.runtimes.singleOrNull { it.id == snapshot.runtimeId }?.configStoreId) {
        "The assistant's originating profile must be known before following a bare native URI"
    }
    val cached = (origin.chats + origin.agentChats).filter {
        it.key.computerId == origin.computerId && it.key.configStoreId == store && it.key.nativeId == reference.target.nativeId
    }.distinctBy { it.key }.singleOrNull()
    val displayTitle = cached?.title?.ifBlank { "未命名对话" }
        ?: reference.title.takeUnless { it == reference.target.nativeId } ?: "未命名对话"
    card.assertTextContains(displayTitle)
    val project = cached?.cwd?.takeIf(String::isNotBlank)?.let(::projectName)
    project?.let { card.assertTextContains(it) }
    val cardBounds = card.fetchSemanticsNode().boundsInRoot
    val heightDp = cardBounds.height / compose.density.density
    record["card"] = buildJsonObject {
        put("tag", reference.tag); put("title", displayTitle); put("linkLabel", reference.title); put("heightDp", heightDp)
        put("projectLabel", project); put("cachedCwd", cached?.cwd); put("cachedKey", cached?.key?.encoded)
        put("widthDp", cardBounds.width / compose.density.density)
        put("displayed", true); put("hasClickAction", true)
    }
    save()
    assertTrue("The reference must be a compact card, not a full message panel ($heightDp dp)", heightDp in 1f..88f)
    capture("reference-card")

    if (record["backRestored"] != JsonPrimitive(true)) {
        record["clickOpened"] = JsonPrimitive(false); record["backRestored"] = JsonPrimitive(false)
        record["clickAttemptCount"] = JsonPrimitive((record["clickAttemptCount"]?.jsonPrimitive?.intOrNull ?: 0) + 1)
        record["clickTarget"] = reference.json()
        save()
        val clickedAt = SystemClock.elapsedRealtime()
        card.performTouchInput { click() } // One physical tap; no semantic click or retry loop.
        await("One reference tap must open the root conversation before waiting for its history", 30_000) {
            val state = repository.state.value
            val opened = !ui.exists("assistant-workspace") && ui.exists("conversation-header") &&
                (ui.exists("composer-input") || ui.exists("chat-transcript"))
            if (opened) {
                assertEquals("The card must select its native thread", reference.target.nativeId, state.selected?.key?.nativeId)
                assertEquals("Opening a bare URI must retain the paired computer", origin.computerId, state.selected?.key?.computerId)
                assertEquals("Opening a bare URI must retain the assistant profile", store, state.selected?.key?.configStoreId)
                record["nativeNavigation"] = buildJsonObject {
                    put("id", state.selected?.key?.nativeId); put("title", state.selected?.title); put("target", reference.target.url)
                    put("selectedKey", state.selected?.key?.encoded); put("runtimeId", state.selected?.runtimeId)
                    put("cwd", state.selected?.cwd); put("loadStateAtOpen", state.conversationLoadState.name)
                    put("readSourceAtOpen", state.conversationReadSource); put("loadErrorAtOpen", state.conversationLoadError)
                    put("elapsedMs", SystemClock.elapsedRealtime() - clickedAt)
                    put("composerVisible", ui.exists("composer-input")); put("transcriptVisible", ui.exists("chat-transcript"))
                }
                record["clickOpened"] = JsonPrimitive(true); save()
            }
            opened
        }
        ui.settled("conversation-header")
        capture("target-conversation")
        val selected = checkNotNull(repository.state.value.selected)
        assertEquals("The card must use the native title or the explicit unnamed label", selected.title.ifBlank { "未命名对话" }, displayTitle)
        assertEquals("The referenced conversation must belong to the requested real project", nativeProjectPathKey(ReferenceProject), nativeProjectPathKey(selected.cwd))
        compose.onNodeWithTag("conversation-title", useUnmergedTree = true).assertTextEquals(selected.title.ifBlank { "未命名对话" })
        ui.settled(hasContentDescription(context.getString(R.string.open_chats))).performTouchInput { click() }
        ui.settled("assistant-workspace-draft")
    }
    await("Back must restore the same assistant conversation and exact reply identities/text", 30_000) {
        val state = repository.state.value.assistant
        state.selectedConversationId == conversation && state.snapshot?.conversationId == conversation &&
            replies.all { raw -> state.messages.count { it.id == raw.string("id") && it.text == raw.string("text") } == 1 }
    }
    ui.reveal("assistant-chat-list", reference.matcher, key = "message:${reference.messageId}").assertTextContains(displayTitle)
    assertReferenceReadOnly(command)
    record["backRestored"] = JsonPrimitive(true)
    record["restoredMessageIds"] = JsonArray(replies.map { it.getValue("id") })
    record["newJobCount"] = JsonPrimitive(snapshot.jobs.count { it.taskId !in strings("priorJobs") })
    record["noAuthorizationRequest"] = JsonPrimitive(true)
    record["semanticReview"] = JsonPrimitive("人工核对完整 replies：是否先读了目标会话、中文介绍是否准确自然，像聊天而非工作报告；不按固定句数、字数、条数或精确文案打分")
    save(); capture("back-restored")
}

private val ProjectAuthorizationPrompt = Regex(
    "authorizedDirectories|(?:请|需要你|必须你|你需要|你先)[^。！？\\n]{0,80}(?:选择|选中|关联|附加|添加|授权|绑定|挂载)[^。！？\\n]{0,30}(?:项目|目录)|" +
        "(?:请|需要你|必须你|你需要|你先)[^。！？\\n]{0,60}(?:项目|目录)[^。！？\\n]{0,30}(?:授权|选择|关联|附加|挂载)",
    RegexOption.IGNORE_CASE,
)

private fun AssistantIntelligenceLiveDeviceTest.assertReferenceReadOnly(command: String) {
    assertEquals("Reading an existing conversation must not create a job", 0, snapshot.jobs.count { it.taskId !in strings("priorJobs") })
    val saved = record["commandScope:$command"] as? JsonObject
    val operations = if (hasRecordedReferenceCompletion(command)) {
        val proven = saved!!.array("directOperationIds").map { it.jsonPrimitive.content }.toSet()
        snapshot.operations.filter { it.id in proven }.also {
            assertEquals(proven, it.map { op -> op.id }.toSet())
            assertTrue(it.all { op -> op.phase == AssistantOperationPhase.Completed })
        }
    } else commandScope(command).let { scope -> scope.requireNoFailure(); scope.operations }
    val ids = operations.map { it.id }.toSet()
    val state = repository.state.value.assistant
    val texts = state.messages.filter { it.role == "Assistant" && it.operationId in ids }.map { it.text } +
        operations.mapNotNull { it.question?.text } + operations.flatMap { it.heldInputs.map { held -> held.text } } +
        (if (state.streamingCoordinatorOpId in ids) state.streamingCoordinatorMessages.orEmpty().map { it.text } else emptyList())
    val requests = texts.filter { ProjectAuthorizationPrompt.containsMatchIn(it) }
    if (requests.isNotEmpty()) {
        record["authorizationPrompts"] = JsonArray(requests.map(::JsonPrimitive)); save()
    }
    assertTrue("A read-only conversation query must not ask for authorizedDirectories or UI project authorization: $requests", requests.isEmpty())
    assertTrue("The specified read-only query must not wait for a permission/project question", operations.none { it.question != null || it.heldInputs.isNotEmpty() })
}

/** Reuse the already checked immutable request scope when only verifying card navigation after an update. */
private fun AssistantIntelligenceLiveDeviceTest.hasRecordedReferenceCompletion(command: String): Boolean {
    val scope = record["commandScope:$command"] as? JsonObject ?: return false
    val requests = record["requests"] as? JsonArray ?: return false
    val replies = record["replies"] as? JsonArray ?: return false
    return scope["completeMetadata"] == JsonPrimitive(true) && scope.array("directOperationIds").isNotEmpty() &&
        requests.isNotEmpty() && requests.all { it.jsonObject.string("sourceEntryId") == "user:$command" && it.jsonObject["projectCount"] == JsonPrimitive(0) } &&
        replies.isNotEmpty() && (record["sendScope"] as? JsonObject)?.string("commandId") == command
}

/** Read the same authenticated assistant scope as IntelligenceCommandSources; retain only this send's metadata. */
private fun AssistantIntelligenceLiveDeviceTest.recordReferenceRequests(command: String) {
    val outgoing = outbox.all().single { it.commandId == command }
    val wire = checkNotNull(outgoing.wireParams) { "The original wire request must be retained" }
    val selectors = setOf("threadId", "sourceRuntimeId", "sourceConfigStoreId", "memberId", "taskId")
    record["sendScope"] = buildJsonObject {
        put("commandId", command); put("conversationId", outgoing.binding.conversationId)
        put("localSelectors", JsonObject(outgoing.params.filterKeys { it in selectors }))
        put("wireSelectors", JsonObject(wire.filterKeys { it in selectors }))
        put("attachmentCount", outgoing.attachments.size); put("wireAttachmentCount", wire.array("attachments").size)
    }
    save()
    assertTrue("The actual send must not attach a project or target", selectors.none { it in outgoing.params || it in wire })
    assertTrue("The actual send must have no file attachments", outgoing.attachments.isEmpty() && wire.array("attachments").isEmpty())
    val scope = commandScope(command)
    assertTrue("The completed command must have proven operation ownership", scope.completed)
    val computer = repository.state.value.computerId
    val field = PocketRepository::class.java.getDeclaredField("client").apply { isAccessible = true }
    val transport = checkNotNull(field.get(repository) as? PocketConnection) { "No authenticated PocketConnection" }
    val raw = runBlocking { withTimeout(10_000) {
        transport.request("assistant/read", buildJsonObject { put("conversationId", conversation) }, timeoutMillis = 8_000).jsonObject
    } }
    check(field.get(repository) === transport && repository.state.value.computerId == computer && raw.string("conversationId") == conversation) {
        "Request-scope evidence changed connection or conversation"
    }
    val operations = raw.array("operations").map { it.jsonObject }.filter { it.string("id") in scope.directIds }
    assertEquals("Every command operation must be present in the read scope", scope.directIds, operations.map { it.string("id") }.toSet())
    val requests = operations.flatMap { op ->
        val prompt = op.string("prompt")
        check(prompt.startsWith("User handoffs: ")) { "Original handoff metadata is missing" }
        val handoffs = pocketJson.parseToJsonElement(prompt.substringAfter("User handoffs: ").substringBefore('\n')).jsonArray
        handoffs.map { it.jsonObject }.filter { it.string("sourceEntryId") == "user:$command" }.map { handoff ->
            val projects = checkNotNull(handoff["authorizedDirectories"] as? JsonArray) { "Selected-project inventory is missing" }
            buildJsonObject {
                put("id", handoff.string("id")); put("sourceEntryId", handoff.string("sourceEntryId"))
                put("operationId", op.string("id")); put("projectCount", projects.size); put("authorizedDirectories", projects)
            }
        }
    }
    record["requests"] = JsonArray(requests)
    record["requestScopeSource"] = JsonPrimitive("assistant/read operations.prompt User handoffs")
    save()
    assertEquals("Each direct operation must retain this exact request", operations.size, requests.size)
    assertTrue("The completed request must have projectCount 0 in every original handoff", requests.isNotEmpty() && requests.all { it["projectCount"] == JsonPrimitive(0) })
}
