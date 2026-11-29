package dev.codexpocket.app

import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import org.junit.Assert.*

/** One independent UI send and one control window. No recovery or replay of the old background job. */
internal fun AssistantIntelligenceLiveDeviceTest.runControlsWindow() {
    if (record["conversationId"] == null) {
        check(record["sendAttempted"] != JsonPrimitive(true)) { "Missing original controls conversation; never create a replacement after sending" }
        val first = (record["firstConversation"] as? JsonObject).orEmpty().toMutableMap()
        createAndVerifyEmptyConversation(first, "firstConversation")
        val id = first.getValue("newConversationId").jsonPrimitive.content
        assertNotEquals("Controls need a separate empty conversation", run.getValue("conversationId").jsonPrimitive.content, id)
        first.remove("deletionCandidate")?.let { first["emptyAtCreation"] = it }
        record["firstConversation"] = JsonObject(first)
        setEvidence("conversationId", JsonPrimitive(id))
    } else selectConversation(conversation)
    await("The independent controls conversation must finish loading", 30_000) {
        val state = repository.state.value.assistant
        state.selectedConversationId == conversation && snapshot.conversationId == conversation &&
            snapshot.fresh == true && !state.loading && state.readError == null
    }
    ui.settled("assistant-workspace-draft")
    if (record["sendAttempted"] != JsonPrimitive(true)) {
        ui.selectLunaModels(repository, AssistantIntelligenceLiveDeviceTest.Model)
        chooseProject(writes = false)
        rememberIds("priorJobs", snapshot.jobs.map { it.taskId })
        rememberIds("untouchedUnknownOperations", snapshot.operations.filter { it.phase == AssistantOperationPhase.Unknown }.map { it.id })
        setEvidence("previousTaskOwners", JsonObject(snapshot.tasks.associate { it.id to (it.conversationId?.let(::JsonPrimitive) ?: JsonNull) }))
    }
    val nativeMarker = "IQA_CONTROLS_$runId"
    val command = sendOnce("""
        请在已选择的 D:/codex2 项目新委派一项独立纯只读观察任务，只用 gpt-6-luna，不分派子任务。
        这次只验收运行中任务的新对话与单项停止，不恢复、续写、停止或重放任何旧任务。
        只读检查 $outputPath/report.md：用 PowerShell 单引号 here-string 保存 JavaScript 原文，通过标准输入管道交给 node -，不要使用 node -e，不写临时脚本文件。
        Node 前台进程先输出独立一行 $nativeMarker，然后每 10 秒用异步定时器检查文件可读性，最多 300 秒后自行退出。
        保持此任务及前台进程运行，等我从手机 UI 停止；不要提前停止，不脱离终端，不重复启动。启动失败请报告并停下。
        不改写文件，不安装依赖，不提交、不合并，不创建记忆、定时任务或服务。协调回复只需说明已委派。
    """.trimIndent())
    val created = newJobForSend(command, "controlsJobId", record)
    assertTrue("A controls task cannot reuse any prior job", created.taskId !in strings("priorJobs"))
    assertFalse("The controls job must remain read-only", created.writes)
    assertEquals(nativeProjectPathKey("D:/codex2"), nativeProjectPathKey(created.directory.orEmpty()))
    if (record["stopAttempted"] != JsonPrimitive(true)) {
        await("The one controls task must really start", 180_000) {
            checkReceipt(command)
            val current = job(created.taskId); checkJob(current)
            val task = head(current)
            assertTrue("The controls window ended; never launch a replacement", task.status !in setOf(AssistantTaskStatus.Done, AssistantTaskStatus.Paused))
            current.status == "running" && task.status == AssistantTaskStatus.Running && current.threadId != null &&
                snapshot.operations.any { it.id == task.activeRunId && it.phase == AssistantOperationPhase.Running && !it.suspended }
        }
        val current = job(created.taskId)
        for ((key, value) in mapOf("controlsThreadId" to checkNotNull(current.threadId), "controlsTaskId" to head(current).id,
            "controlsOperationId" to checkNotNull(head(current).activeRunId))) {
            record[key]?.let { assertEquals("Keep the one controls attempt on resume", it.jsonPrimitive.content, value) }
            record[key] = JsonPrimitive(value)
        }
        save()
        inspectNativeExecution(current, nativeMarker, completed = false)
        setEvidence("nativeRunning", record.getValue("nativeExecution"))
        setEvidence("windowSeconds", JsonPrimitive(300))
        assertBackgroundRunning()
        // The shared create journal at the root now owns only the second, still-empty conversation.
        newConversationPreservesTask()
        setEvidence("newConversationWhileRunning", JsonPrimitive(true))
    } else {
        check(record["nativeRunning"] is JsonObject && record["newConversationWhileRunning"] == JsonPrimitive(true)) {
            "A recorded stop requires the original running and new-conversation evidence"
        }
    }
    stopOneTask()

    val stopped = job(created.taskId)
    openNativeExecution(stopped)
    val running = record.getValue("nativeRunning").jsonObject.getValue("commands").jsonArray.single().jsonObject
    val turnId = running.string("turnId")
    val itemId = running.string("itemId")
    await("The same native turn and Node process must confirm UI interruption", 45_000) {
        val state = repository.state.value
        assertEquals("Inspect only the controls thread", record.getValue("controlsThreadId").jsonPrimitive.content, state.selected?.key?.nativeId)
        state.conversationReadSource == "native" && state.conversationLoadState == ConversationLoadState.Ready &&
            state.online && state.activeRuntime?.online == true && intelligenceControlsStopped(state.timeline, turnId, itemId)
    }
    val timeline = repository.state.value.timeline
    val receipt = timeline.items.values.single { it.turnId == turnId && it.itemId == itemId }
    setEvidence("nativeStopped", buildJsonObject {
        put("threadId", stopped.threadId); put("operationId", record.getValue("controlsOperationId"))
        put("turnId", turnId); put("turnStatus", timeline.turns.getValue(turnId).status); put("itemId", itemId)
        put("commandStatus", receipt.status); put("exitCode", receipt.raw["exitCode"] ?: JsonNull)
        put("output", receipt.raw.string("aggregatedOutput"))
        put("events", JsonArray(snapshot.events.filter { it.operationId == record.getValue("controlsOperationId").jsonPrimitive.content }.map {
            buildJsonObject { put("id", it.id); put("sequence", it.sequence); put("kind", it.kind); put("detail", it.detail) }
        }))
    })
    capture("controls-native-stopped")
    returnFromNativeExecution()
    val owners = record.getValue("previousTaskOwners").jsonObject
    assertEquals("Controls must preserve existing task ownership", owners, JsonObject(snapshot.tasks.filter { it.id in owners }.associate {
        it.id to (it.conversationId?.let(::JsonPrimitive) ?: JsonNull) }))
    assertEquals("Only the one controls job may be added", strings("priorJobs") + created.taskId, snapshot.jobs.map { it.taskId }.toSet())
}

internal fun intelligenceControlsStopped(timeline: NativeTimeline, turnId: String, itemId: String): Boolean {
    val command = timeline.items.values.singleOrNull { it.turnId == turnId && it.itemId == itemId && it.type == "commandExecution" }
    return timeline.activeTurn == null && turnId in timeline.completedTurns && timeline.turns[turnId]?.status == "interrupted" &&
        command?.complete == true && ((command.raw["exitCode"] as? JsonPrimitive)?.intOrNull?.let { it != 0 } == true || command.status == "interrupted")
}
