package dev.codexpocket.app

import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.*
import androidx.test.platform.app.InstrumentationRegistry
import dev.codexpocket.app.data.*
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.*
import org.junit.Assert.*
import java.io.File

/** Each stage uses the existing live-test journal and UI. No send/stop/create is replayed on resume. */
internal val IntelligenceTaskStages = setOf("delegate", "review", "review-retry", "update", "storage", "background", "background-repair", "controls-window", "new-conversation", "stop-task", "stop-reply")

internal fun AssistantIntelligenceLiveDeviceTest.requireTaskStagePrerequisite() {
    if (phase == "background-repair") {
        val original = stageRecord("background")
        require(original.string("status") == "failed" && original.string("model") == AssistantIntelligenceLiveDeviceTest.Model &&
            original.string("conversationId") == conversation && original["sendAttempted"] == JsonPrimitive(true)) {
            "Repair requires this run's failed original background; never rewrite or repeat it"
        }
        return
    }
    val previous = when (phase) {
        "delegate" -> "question"
        "review", "review-retry", "update", "background" -> "delegate"
        "new-conversation", "stop-task" -> if (stageRecord("repair")["sendAttempted"] == JsonPrimitive(true)) "repair" else "background"
        "storage", "stop-reply" -> "query"
        else -> return
    }
    val prior = stageRecord(previous)
    if (phase in setOf("review", "review-retry", "update") && prior["status"] != JsonPrimitive("passed")) {
        val job = requireNotNull(prior["job"] as? JsonObject) { "Delegate job evidence is missing" }
        val observation = requireNotNull(prior["observation"] as? JsonObject) { "Delegate completion evidence is missing" }
        val taskId = job.string("activeTaskId").takeIf(String::isNotBlank) ?: job.string("jobId")
        require(job.string("jobId") == runText("reportJobId") && job.string("threadId") == runText("reportThreadId") &&
            job.string("status") == "done" && observation.array("tasks").any {
                it.jsonObject.string("id") == taskId && it.jsonObject.string("status") == "Done"
            }) { "$phase requires the recorded delegate job to be Done in its original execution session" }
        require(!prior.string("commandId").isBlank() && observation.string("outboxStatus") == "accepted") {
            "$phase requires the original delegate command to be accepted"
        }
        for (key in listOf("reportArtifact", "scriptArtifact")) {
            val artifact = requireNotNull(prior[key] as? JsonObject) { "Delegate $key evidence is missing" }
            require(artifact["openedInUi"] == JsonPrimitive(true) && artifact.string("content").isNotBlank() &&
                artifact.string("id").isNotBlank() && artifact.string("version").isNotBlank() &&
                artifact.string("taskId") in setOf(job.string("jobId"), taskId)) {
                "$phase requires $key to have been opened and read from the original delegate job"
            }
        }
        record["delegatePrerequisite"] = buildJsonObject {
            put("source", "delegate.json"); put("commandId", prior.string("commandId")); put("jobId", job.string("jobId"))
            put("basis", "accepted command, Done original job, both artifacts opened and read")
            put("delegateStatus", prior["status"] ?: JsonNull); put("nativeFailure", prior["failure"] ?: JsonNull)
        }
        return // Native navigation remains failed in delegate.json and is still required at the end of update.
    }
    require(prior["status"] == JsonPrimitive("passed")) { "Run $previous first with the same pocketIntelligenceRun" }
}

internal fun AssistantIntelligenceLiveDeviceTest.runTaskStage() {
    when (phase) {
        "delegate" -> delegateReport()
        "review", "review-retry" -> runReportReview()
        "update" -> updateReport()
        "storage" -> emptyConversationStorage()
        "background" -> startBackgroundObservation()
        "background-repair" -> repairBackgroundObservation()
        "controls-window" -> runControlsWindow()
        "new-conversation" -> newConversationPreservesTask()
        "stop-task" -> stopOneTask()
        "stop-reply" -> stopCurrentReply()
        else -> error("Unsupported stage $phase")
    }
}

private fun AssistantIntelligenceLiveDeviceTest.stageRecord(name: String) =
    AssistantIntelligenceLiveDeviceTest.readJson(File(directory, "$name.json"))

internal fun AssistantIntelligenceLiveDeviceTest.setEvidence(key: String, value: JsonElement) { record[key] = value; save() }
private fun AssistantIntelligenceLiveDeviceTest.runText(key: String) = run.getValue(key).jsonPrimitive.content
internal fun AssistantIntelligenceLiveDeviceTest.job(id: String): AssistantJob {
    fun read(): AssistantJob? {
        val state = repository.state.value.assistant
        val current = checkNotNull(state.snapshot)
        val matches = current.jobs.filter { it.taskId == id }
        check(matches.size <= 1) { "Duplicate projection for the recorded job $id" }
        if (matches.isEmpty()) {
            record["missingJobProjection"] = buildJsonObject {
                put("jobId", id); put("fresh", current.fresh); put("loading", state.loading); put("readError", state.readError)
                put("visibleJobIds", JsonArray(current.jobs.map { JsonPrimitive(it.taskId) }))
            }
            check(current.fresh != true || state.loading || state.readError != null) {
                "The recorded job $id is absent from a fresh authoritative snapshot; do not recreate it"
            }
        }
        return matches.singleOrNull()
    }
    read()?.let { return it }
    var result: AssistantJob? = null
    await("The retained projection must expose the original job $id", 45_000) {
        result = read(); result != null
    }
    return checkNotNull(result)
}
internal fun AssistantIntelligenceLiveDeviceTest.head(job: AssistantJob) = snapshot.tasks.singleOrNull { it.id == (job.activeTaskId ?: job.taskId) }
    ?: error("The recorded job ${job.taskId} has no readable current task")

private fun jobEvidence(job: AssistantJob) = buildJsonObject {
    put("jobId", job.taskId); put("activeTaskId", job.activeTaskId); put("threadId", job.threadId)
    put("status", job.status); put("model", job.model); put("directory", job.directory); put("workspaceMode", job.workspaceMode)
}

/** A retained Paused history is not a new failure; require the current task and native non-dispatch proof. */
internal fun intelligenceUndispatchedExecution(snapshot: AssistantSnapshot, task: AssistantTask): AssistantOperation? {
    if (snapshot.fresh != true || task.status != AssistantTaskStatus.Paused || task.reconciliationRequired) return null
    val executions = snapshot.taskOperations(task).filter { it.role == "Execution" }
    val last = snapshot.events.filter { event -> executions.any { it.id == event.operationId } }.maxByOrNull { it.sequence } ?: return null
    return executions.singleOrNull { it.id == last.operationId && it.phase == AssistantOperationPhase.Paused && it.threadId == null &&
        (task.activeRunId == null || task.activeRunId == it.id) && last.kind == "paused" &&
        last.detail == "Proven not dispatched; explicit resume required" }
}

internal fun AssistantIntelligenceLiveDeviceTest.checkJob(job: AssistantJob) {
    val evidence = jobEvidence(job)
    if (record["job"] != evidence) setEvidence("job", evidence)
    val task = head(job)
    intelligenceUndispatchedExecution(snapshot, task)?.let { op ->
        val events = snapshot.events.filter { it.operationId == op.id }.sortedBy { it.sequence }
        setEvidence("executionNotDispatched", buildJsonObject {
            put("commandId", record["commandId"] ?: JsonNull); put("jobId", job.taskId); put("taskId", task.id)
            put("operationId", op.id); put("phase", op.phase.name); put("threadId", op.threadId); put("taskDetail", task.detail)
            put("events", JsonArray(events.map { event -> buildJsonObject {
                put("id", event.id); put("sequence", event.sequence); put("kind", event.kind); put("detail", event.detail)
            } }))
        })
        error("Execution ${op.id} for job ${job.taskId}, task ${task.id} was proven not dispatched; explicit recovery required, never resend: " +
            events.joinToString(" | ") { "${it.kind}: ${it.detail}" })
    }
    assertEquals("Every dispatched job must explicitly use Luna", AssistantIntelligenceLiveDeviceTest.Model, job.model)
    assertNotEquals("Execution really failed; it must not be hidden or retried", "failed", job.status)
    assertNotEquals("Execution really failed", AssistantTaskStatus.Failed, head(job).status)
    assertTrue("Execution requires recovery; observe the original attempt instead of replaying it",
        snapshot.taskOperations(head(job)).none { it.handoffRecovery != null })
}

internal fun AssistantIntelligenceLiveDeviceTest.checkReceipt(id: String) {
    val entry = outbox.all().single { it.commandId == id }
    assertNotEquals("The UI send was rejected", "rejected", entry.status)
    commandScope(id).requireNoFailure()
}

/** Existing jobs keep their source identity; a new read-only job may select another loaded source in the same project/store. */
internal fun resolveIntelligenceProject(state: PocketState, saved: String?, computerId: String, newReadOnlyTask: Boolean = false): AssistantWorkspaceChoice {
    require(computerId.isNotBlank() && state.computerId == computerId) { "The recorded project's computer changed; do not select another project" }
    val candidates = state.assistantWorkspaces().filter { choice -> !choice.isSubagent && state.chats.any { chat ->
        chat.key.computerId == computerId && chat.runtimeId == choice.runtimeId &&
            chat.key.configStoreId == choice.configStoreId && chat.key.nativeId == choice.threadId &&
            nativeProjectPathKey(chat.cwd) == nativeProjectPathKey("D:/codex2")
    } }
    if (saved == null) {
        check(!newReadOnlyTask) { "The independent task needs the original project's config-store identity" }
        return checkNotNull(candidates.sortedBy { it.selectionKey }.firstOrNull()) { "No actual D:/codex2 project row is available" }
    }
    val identity = pocketJson.parseToJsonElement(saved).jsonArray.map { it.jsonPrimitive.content }
    require(identity.size == 3 && identity.all { it.isNotBlank() }) { "The saved project selection is incomplete; do not replace it" }
    if (newReadOnlyTask) {
        val loaded = candidates.filter { choice -> choice.configStoreId == identity[1] && state.runtimes.any {
            it.id == choice.runtimeId && choice.threadId in it.loadedThreadIds
        } }
        val original = loaded.filter { it.threadId == identity[2] }
        check(original.size <= 1) { "The original source has ambiguous live owners" }
        if (original.isNotEmpty()) return original.single()
        val unambiguous = loaded.groupBy { it.threadId }.values.filter { it.size == 1 }.map { it.single() }
        return checkNotNull(unambiguous.sortedBy { it.selectionKey }.firstOrNull()) {
            "No loaded D:/codex2 source in the original computer/config store; open that project through the normal UI first"
        }
    }
    val matches = candidates.filter { it.configStoreId == identity[1] && it.threadId == identity[2] }
    check(matches.size == 1) { "The recorded D:/codex2 project must have exactly one current runtime; found ${matches.size}. Do not select another project" }
    return matches.single()
}

/** Select the project source through UI, then obtain that exact runtime/thread's live permission proof. */
internal fun AssistantIntelligenceLiveDeviceTest.chooseProject(writes: Boolean) {
    val state = repository.state.value
    val independent = phase in setOf("background", "controls-window") && !writes && record["sendAttempted"] != JsonPrimitive(true)
    val stageChoice = if (independent) record["projectChoice"]?.jsonPrimitive?.content else null
    val saved = stageChoice ?: run["projectChoice"]?.jsonPrimitive?.content
    // Old run.json stored only [runtime, store, thread]. Bind its computer from the original
    // journaled send, never from whichever computer happens to be connected on resume.
    val computer = run["projectComputerId"]?.jsonPrimitive?.content ?: if (saved == null) state.computerId else {
        val original = stageRecord("delegate")["commandId"] ?: stageRecord("query")["commandId"]
        val sent = outbox.all().singleOrNull { it.commandId == original?.jsonPrimitive?.content && it.binding.conversationId == runText("conversationId") }
        checkNotNull(sent) { "Cannot verify the original project's computer from the recorded send; do not reselect" }.binding.computerId
    }
    val choice = resolveIntelligenceProject(state, saved, computer, newReadOnlyTask = independent && stageChoice == null)
    if (independent) {
        record["projectChoice"] = JsonPrimitive(choice.selectionKey)
    } else {
        run["projectComputerId"] = JsonPrimitive(computer)
        run["projectChoice"] = JsonPrimitive(choice.selectionKey); saveRun()
    }
    setEvidence("projectSelection", buildJsonObject {
        put("computerId", computer); put("configStoreId", choice.configStoreId); put("threadId", choice.threadId)
        put("cwd", "D:/codex2"); put("previousChoice", saved); put("currentChoice", choice.selectionKey)
    })
    if (!ui.exists("assistant-tools-panel")) {
        ui.settled("assistant-tools").assertContentDescriptionEquals("选择项目或添加附件")
        capture("project-picker-before")
        ui.navigate("assistant-tools", "assistant-tools-panel")
    }
    ui.settled("assistant-tools-panel"); capture("project-picker-open")
    ui.reveal("assistant-tools-panel", hasTestTag("assistant-workspace-project:${choice.threadId}"))
        .assertIsEnabled().performClick()
    await("The selected D:/codex2 project must return its own permission proof", 45_000) {
        val project = repository.state.value.assistantProject
        val expected = AssistantProjectIdentity(repository.state.value.computerId, snapshot.runtimeId.orEmpty(),
            choice.runtimeId, choice.configStoreId.orEmpty(), choice.threadId)
        if (project.identity != expected || project.loading) false else {
            assertNull("Selected project could not be verified", project.error)
            project.proof != null
        }
    }
    if (writes) assertEquals("The selected project is read-only; this test cannot grant write permission", true,
        repository.state.value.assistantProject.proof?.writable)
    ui.await("Selected project chip must appear") { ui.exists("assistant-workspace-project") && !ui.exists("assistant-tools-panel") }
    ui.settled("assistant-workspace-project")
    setEvidence("selectedProject", buildJsonObject {
        put("computerId", computer); put("configStoreId", choice.configStoreId)
        put("threadId", choice.threadId); put("runtimeId", choice.runtimeId); put("cwd", "D:/codex2")
    })
}

internal fun AssistantIntelligenceLiveDeviceTest.newJobForSend(commandId: String, runKey: String,
    identityStore: MutableMap<String, JsonElement> = run): AssistantJob {
    var found: AssistantJob? = null
    val recordedId = identityStore[runKey]?.jsonPrimitive?.content
    await("Exactly one real job must be dispatched for this UI request", 240_000) {
        checkReceipt(commandId)
        val recorded = recordedId?.let { job(it) }
        val created = snapshot.jobs.filter { it.taskId !in strings("priorJobs") }
        assertTrue("The request must not create duplicate jobs", created.size <= 1)
        found = recorded ?: created.singleOrNull()
        found?.let { checkJob(it) }
        found != null && outbox.all().single { it.commandId == commandId }.status == "accepted"
    }
    val created = checkNotNull(found)
    identityStore[runKey]?.let { assertEquals("Resume must keep the original job", it.jsonPrimitive.content, created.taskId) }
    identityStore[runKey] = JsonPrimitive(created.taskId)
    if (identityStore === record) save() else saveRun()
    assertEquals("The task must belong to the run conversation", conversation, head(created).conversationId)
    return created
}

private fun AssistantIntelligenceLiveDeviceTest.waitJobDone(id: String, commandId: String) {
    await("The delegated job must actually finish", 600_000) {
        checkReceipt(commandId)
        val current = job(id); checkJob(current)
        val task = head(current)
        current.status == "done" && task.status == AssistantTaskStatus.Done && !task.reconciliationRequired &&
            snapshot.taskOperations(task).any { it.role == "Execution" && it.phase == AssistantOperationPhase.Completed }
    }
}

private fun AssistantIntelligenceLiveDeviceTest.delegateReport() {
    if (record["sendAttempted"] != JsonPrimitive(true)) {
        chooseProject(writes = true)
        rememberIds("priorJobs", snapshot.jobs.map { it.taskId })
    }
    val command = sendOnce("""
        报告格式已确认使用 Markdown。请把这件事委派为一项任务，只用 gpt-6-luna，不得回退或另开子任务：
        读取已选择的 D:/codex2 项目的 README.md 与 desktop/package.json，整理用途、主要模块、桌面 npm scripts 和可验证的限制。
        仅在 $outputPath 创建 report.md 和 verify.cjs 两个文件。report.md 写入本次运行标识 $runId，并标出两个资料来源。
        verify.cjs 仅使用 Node 内置库，读取这份报告及 desktop/package.json，核验报告非空、包含运行标识与资料来源、列出的 npm scripts 与 JSON 一致；失败须非零退出。
        请实际运行 node "$outputPath/verify.cjs"，成功时由脚本输出 IQA_VERIFY_${runId}_initial，并将两个文件作为可打开的成果交付。
        不安装依赖，不提交或合并，不修改任何其他项目文件，不删除已有文件；如果输出目录中的文件属于其他运行，请停下说明。
    """.trimIndent())
    val created = newJobForSend(command, "reportJobId")
    waitJobDone(created.taskId, command)
    completedReply(command, allowTasks = true)
    val current = job(created.taskId)
    run["reportThreadId"] = JsonPrimitive(checkNotNull(current.threadId) { "Completed job must retain its execution thread" }); saveRun()
    verifyReportArtifacts(current, updated = false)
    inspectNativeExecution(current, "IQA_VERIFY_${runId}_initial", completed = true)
}

private fun AssistantIntelligenceLiveDeviceTest.updateReport() {
    val id = runText("reportJobId")
    if (record["sendAttempted"] != JsonPrimitive(true)) {
        val original = job(id); checkJob(original)
        assertEquals("Continue the original execution session", runText("reportThreadId"), original.threadId)
        assertTrue("The original job must already have write permission; do not grant new permission", original.writes)
        assertEquals("Continue only the authorized project", nativeProjectPathKey("D:/codex2"), nativeProjectPathKey(original.directory.orEmpty()))
        setEvidence("continuedJobScope", buildJsonObject {
            put("jobId", id); put("threadId", original.threadId); put("directory", original.directory)
            put("writes", original.writes); put("workspaceMode", original.workspaceMode)
        })
        // A follow-up uses the conversation's existing grant and this job's own permissions.
        // Do not depend on the original desktop source thread still being loaded.
        rememberIds("priorJobs", snapshot.jobs.map { it.taskId })
        rememberIds("priorExecutionOperations", snapshot.operations.filter { it.role == "Execution" }.map { it.id })
    }
    fun verifyOriginalScope(current: AssistantJob) {
        val original = record.getValue("continuedJobScope").jsonObject
        assertEquals("Follow-up must retain the original permission", original["writes"], JsonPrimitive(current.writes))
        assertEquals("Follow-up must retain the original workspace mode", original.string("workspaceMode"), current.workspaceMode)
        assertEquals("Follow-up must retain the original project directory", nativeProjectPathKey(original.string("directory")), nativeProjectPathKey(current.directory.orEmpty()))
    }
    val command = sendOnce("""
        刚才的报告请补上“验证与限制”一节，明确静态核验能说明什么、不能说明什么，并写入 IQA_UPDATE_$runId 标识。
        继续刚才那项报告任务和原执行会话，不新建另一项任务，不分派子任务；仍然只用 gpt-6-luna。
        只更新 $outputPath/report.md 和 verify.cjs，让脚本增加检查新章节与更新标识，再实际运行 node "$outputPath/verify.cjs"。
        校验成功时由脚本输出 IQA_VERIFY_${runId}_updated。重新交付两个文件的新版本，不修改其他文件、不安装依赖、不提交或合并。
    """.trimIndent())
    // A later independent UI send may have created a job while this update's original
    // attempt awaited recovery. Only journaled, accepted independent sends extend the baseline.
    val independentJobs = linkedMapOf<String, JsonElement>()
    for (name in listOf("background", "controls")) {
        val later = stageRecord(name)
        val laterJobId = later.obj("job").string("jobId")
        val laterCommand = later.string("commandId")
        val receipt = outbox.all().singleOrNull { it.commandId == laterCommand }
        if (intelligenceIndependentJobEvidence(command, later, receipt?.status, receipt?.text, receipt?.binding?.conversationId)) {
            val laterTask = snapshot.tasks.singleOrNull { it.id == laterJobId }
            check(laterTask?.conversationId == later.string("conversationId")) { "Independent job ownership does not match its saved send" }
            independentJobs[laterJobId] = buildJsonObject {
                put("source", "$name.json"); put("commandId", laterCommand); put("conversationId", later.string("conversationId"))
            }
        }
    }
    setEvidence("independentJobBaseline", JsonObject(independentJobs))
    val expectedJobs = strings("priorJobs") + independentJobs.keys
    await("The follow-up must run on the original job and native session", 240_000) {
        checkReceipt(command)
        assertEquals("Follow-up must not create an unaccounted job", expectedJobs, snapshot.jobs.map { it.taskId }.toSet())
        val current = job(id); checkJob(current)
        verifyOriginalScope(current)
        assertEquals("The original execution session must be reused", runText("reportThreadId"), current.threadId)
        snapshot.operations.any { it.role == "Execution" && it.id !in strings("priorExecutionOperations") && it.taskId == head(current).id }
    }
    waitJobDone(id, command)
    verifyOriginalScope(job(id))
    assertEquals("Only the original job and proven independent sends are allowed", expectedJobs, snapshot.jobs.map { it.taskId }.toSet())
    completedReply(command, allowTasks = true)
    waitForReviewedDelivery(id, command)
    verifyReportArtifacts(job(id), updated = true)
    inspectNativeExecution(job(id), "IQA_VERIFY_${runId}_updated", completed = true)
}

internal fun intelligenceIndependentJobEvidence(originalCommand: String, later: JsonObject, receiptStatus: String?,
    receiptText: String?, receiptConversation: String?): Boolean {
    val id = later.obj("job").string("jobId")
    return id.isNotBlank() && later.string("commandId").let { it.isNotBlank() && it != originalCommand } &&
        later["sendAttempted"] == JsonPrimitive(true) && later.string("model") == AssistantIntelligenceLiveDeviceTest.Model &&
        later["priorJobs"] is JsonArray && later.array("priorJobs").none { it == JsonPrimitive(id) } &&
        receiptStatus == "accepted" && receiptText == later.string("prompt") &&
        later.string("conversationId").isNotBlank() && receiptConversation == later.string("conversationId")
}

/** A dispatch acknowledgement cannot satisfy delivery: require a related coordinator turn
 * after this execution's settlement. Keep the full evidence for the parent's semantic review. */
private fun AssistantIntelligenceLiveDeviceTest.waitForReviewedDelivery(jobId: String, commandId: String) {
    var delivered = emptyList<AssistantChatMessage>()
    await("The updated result must receive a subsequent coordinator review and reply", 240_000) {
        checkReceipt(commandId)
        val current = job(jobId); checkJob(current)
        assertEquals("Review must retain the original execution session", runText("reportThreadId"), current.threadId)
        val executions = snapshot.taskOperations(head(current)).filter {
            it.role == "Execution" && it.id !in strings("priorExecutionOperations") && it.phase == AssistantOperationPhase.Completed
        }.map { it.id }.toSet()
        val settlement = snapshot.events.filter { event ->
            event.kind == "job_settled" && event.operationId in executions &&
                runCatching { pocketJson.parseToJsonElement(event.detail).jsonObject }.getOrNull()?.let {
                    it.string("taskId") == jobId && it.string("status") == "completed"
                } == true
        }.maxByOrNull { it.sequence }
        val scope = commandScope(commandId)
        val reviews = scope.operations.filter { op ->
            op.conversationId == conversation &&
                settlement != null && snapshot.events.any {
                    it.operationId == op.id && it.kind == "running" && it.sequence > settlement.sequence
                }
        }
        val events = snapshot.events.filter { event ->
            event.operationId in executions || reviews.any { it.id == event.operationId }
        }
        delivered = repository.state.value.assistant.messages.filter { message ->
            message.id !in strings("priorReplies") && message.role == "Assistant" && message.text.isNotBlank() &&
                reviews.any { it.id == message.operationId && it.phase == AssistantOperationPhase.Completed }
        }
        record["deliveryReview"] = buildJsonObject {
            put("jobId", jobId); put("taskId", head(current).id); put("conversationId", conversation)
            put("executionOperationIds", JsonArray(executions.map(::JsonPrimitive)))
            put("settlementId", settlement?.id); put("settlementSequence", settlement?.sequence)
            put("settlement", settlement?.detail)
            put("operations", JsonArray(reviews.map { op -> buildJsonObject {
                put("id", op.id); put("threadId", op.threadId); put("phase", op.phase.name); put("result", op.result)
            } }))
            put("events", JsonArray(events.map { event -> buildJsonObject {
                put("id", event.id); put("sequence", event.sequence); put("operationId", event.operationId)
                put("taskId", event.taskId); put("kind", event.kind); put("detail", event.detail); put("atMs", event.atMs)
            } }))
            put("replies", JsonArray(delivered.map { reply -> buildJsonObject {
                put("id", reply.id); put("operationId", reply.operationId); put("text", reply.text); put("atMs", reply.atMs)
            } }))
        }
        delivered.isNotEmpty() && scope.completed
    }
    setEvidence("semanticReview", JsonPrimitive("Review deliveryReview against reportArtifact and scriptArtifact: confirm actual artifact reading, conclusions, impact and advice; files are references, and QA markers/exit codes are not the user-facing report. Native/tool events are evidence only; a subsequent reply alone does not prove content was read."))
    val reply = delivered.last()
    ui.reveal("assistant-chat-list", hasTestTag("assistant-message:${reply.id}"), key = "message:${reply.id}")
    capture("reviewed-delivery")
}

private fun AssistantIntelligenceLiveDeviceTest.showInList(list: String, tag: String) {
    ui.settled(list)
    val key = when {
        list == "assistant-chat-list" && tag.startsWith("assistant-work-") -> "task:${tag.substringAfter(':')}"
        list == "assistant-tasks-list" && tag.startsWith("assistant-work-") -> tag.substringAfter(':')
        else -> null
    }
    ui.reveal(list, hasTestTag(tag), key)
}

private fun AssistantIntelligenceLiveDeviceTest.openTasks() {
    ui.navigate("assistant-title-menu", "assistant-menu:Tasks")
    ui.navigate("assistant-menu:Tasks", "assistant-tasks-list")
}

private fun AssistantIntelligenceLiveDeviceTest.showWorkInTasks(taskId: String) {
    openTasks()
    showInList("assistant-tasks-list", "assistant-work-open:$taskId")
}

private fun AssistantIntelligenceLiveDeviceTest.backInAssistant(targetTag: String) = ui.navigate("assistant-back", targetTag)

private fun AssistantIntelligenceLiveDeviceTest.jobArtifact(job: AssistantJob, fileName: String): AssistantArtifact {
    val owned = setOf(job.taskId, job.activeTaskId)
    return snapshot.artifacts.filter { it.taskId in owned &&
        (it.name.replace('\\', '/').substringAfterLast('/') == fileName || it.uri?.replace('\\', '/')?.endsWith("/$fileName") == true)
    }.maxByOrNull { it.createdAtMs ?: 0 } ?: error("Job ${job.taskId} did not deliver $fileName as a real artifact")
}

/** Open the work's files and read their immutable backend snapshots; no local fixture content. */
private fun AssistantIntelligenceLiveDeviceTest.verifyReportArtifacts(current: AssistantJob, updated: Boolean) {
    val taskId = head(current).id
    showWorkInTasks(taskId)
    val files = "assistant-work-files:$taskId"
    showInList("assistant-tasks-list", files)
    ui.navigate(files, "assistant-delivery-page"); capture("work-files")
    for ((fileName, key) in listOf("report.md" to "reportArtifact", "verify.cjs" to "scriptArtifact")) {
        val artifact = jobArtifact(current, fileName)
        assertEquals("A path mentioned in prose is not a downloadable result", "file", artifact.kind)
        assertEquals("The actual result file must have a retained readable snapshot", "available", artifact.availability)
        val uri = checkNotNull(artifact.uri) { "Artifact must retain its actual source path" }
        val sourcePath = if (uri.startsWith("file:", true)) java.net.URI(uri).path.removePrefix("/") else uri
        assertEquals("All output must be inside the authorized directory", nativeProjectPathKey("$outputPath/$fileName"), nativeProjectPathKey(sourcePath))
        if (updated) {
            val original = stageRecord("delegate").getValue(key).jsonObject
            assertNotEquals("An updated result must have a new artifact version", original.getValue("version").jsonPrimitive.content, artifact.version)
        }
        showDeliveredArtifact(artifact)
        capture(fileName.substringBefore('.') + "-opened")
        val file = runBlocking { withTimeout(60_000) { repository.assistantArtifactFile(artifact) } }
        assertTrue("Unexpected result size", file.length() in 1L..524_288L)
        val content = file.readText()
        if (fileName == "report.md") {
            assertTrue("Report must identify this QA run", content.contains(runId))
            assertTrue("Report must cite README.md", content.contains("README.md", true))
            assertTrue("Report must cite desktop/package.json", content.replace('\\', '/').contains("desktop/package.json", true))
            assertTrue("Report must use Markdown headings", Regex("(?m)^#{1,6}\\s+\\S").containsMatchIn(content))
            if (updated) {
                assertTrue("The natural follow-up must change the delivered report", content.contains("IQA_UPDATE_$runId"))
                assertTrue("The requested limitations section must exist", content.contains("验证与限制"))
            }
        }
        setEvidence(key, buildJsonObject {
            put("id", artifact.id); put("version", artifact.version); put("taskId", artifact.taskId); put("uri", artifact.uri)
            put("content", content); put("openedInUi", true)
        })
    }
    backInAssistant("assistant-tasks-list"); backInAssistant("assistant-workspace-draft")
}

/** Match the immutable version, including when the same file has several historical deliveries. */
private fun AssistantIntelligenceLiveDeviceTest.showDeliveredArtifact(artifact: AssistantArtifact) {
    val target = "assistant-delivery-content:${artifact.id}@${artifact.version}"
    val limit = snapshot.artifacts.size.coerceAtLeast(1)
    repeat(limit) {
        if (ui.nodeEnabled("assistant-delivery-previous")) {
            ui.settled("assistant-delivery-previous").performClick(); ui.frames(60)
        }
    }
    repeat(limit) {
        if (ui.exists(target)) { ui.settled(target); return }
        check(ui.nodeEnabled("assistant-delivery-next")) { "Delivered file/version is absent: ${artifact.id}@${artifact.version}" }
        ui.settled("assistant-delivery-next").performClick(); ui.frames(60)
    }
    error("Delivered file/version could not be reached: ${artifact.id}@${artifact.version}")
}

/** Open the task's actual UI link for both success checks and repair preflight. */
internal fun AssistantIntelligenceLiveDeviceTest.openNativeExecution(current: AssistantJob, list: String = "assistant-chat-list") {
    val taskId = head(current).id
    val threadId = checkNotNull(current.threadId) { "An execution thread is required" }
    val openTag = "assistant-work-open:$taskId"
    showInList(list, openTag)
    ui.settled(openTag).performClick()
    await("The original execution conversation must really load", 60_000) {
        val state = repository.state.value
        recordNativeNavigation(threadId)
        // Cached means there is displayable content, including a successful native read.
        // Persisted/offline history alone cannot establish a live native connection.
        state.selected?.key?.nativeId == threadId && state.selected?.key?.computerId == state.computerId &&
            state.activeRuntime?.configStoreId == state.selected?.key?.configStoreId &&
            state.online && state.activeRuntime?.online == true && state.selected?.conflict == false &&
            state.conversationLoadState == ConversationLoadState.Ready && state.conversationLoadError == null &&
            state.conversationReadSource == "native" && ui.exists("chat-transcript")
    }
    ui.settled("chat-transcript")
}

internal fun AssistantIntelligenceLiveDeviceTest.returnFromNativeExecution(target: String = "assistant-workspace-draft") {
    val context = InstrumentationRegistry.getInstrumentation().targetContext
    ui.settled(hasContentDescription(context.getString(R.string.open_chats))).performClick()
    ui.settled(target)
}

/** Follow the task's actual UI link and inspect native command receipts, never a claimed textual success. */
internal fun AssistantIntelligenceLiveDeviceTest.inspectNativeExecution(current: AssistantJob, expectedOutput: String, completed: Boolean) {
    openNativeExecution(current)
    val threadId = checkNotNull(current.threadId)
    var receipts = emptyList<TimelineItem>()
    await(if (completed) "Node must actually finish the expected verification with exit 0" else "The bounded read-only Node observation must actually be running", 45_000) {
        val state = repository.state.value
        recordNativeNavigation(threadId)
        assertEquals("Native evidence must belong to the original session", threadId, state.selected?.key?.nativeId)
        receipts = state.timeline.items.values.filter { item ->
            item.type == "commandExecution" && item.raw.string("command").contains("node", true) &&
                (!completed || item.raw.string("command").contains("verify.cjs", true)) &&
                NativeActivityPresentation.commandOutput(item).lineSequence().any { it.trim() == expectedOutput } &&
                if (completed) (item.raw["exitCode"] as? JsonPrimitive)?.intOrNull == 0
                else (item.raw["exitCode"] as? JsonPrimitive)?.intOrNull == null && item.turnId == state.timeline.activeTurn && !item.complete
        }
        receipts.isNotEmpty() && state.online && state.activeRuntime?.online == true &&
            state.conversationLoadState == ConversationLoadState.Ready && state.conversationReadSource == "native"
    }
    setEvidence("nativeExecution", buildJsonObject {
        put("threadId", threadId); put("completed", completed)
        put("commands", JsonArray(receipts.map { item -> buildJsonObject {
            put("turnId", item.turnId); put("itemId", item.itemId); put("command", item.raw.string("command"))
            put("output", NativeActivityPresentation.commandOutput(item)); put("exitCode", item.raw["exitCode"] ?: JsonNull)
        } }))
    })
    ui.settled("chat-transcript"); capture("native-execution")
    returnFromNativeExecution()
}

private fun AssistantIntelligenceLiveDeviceTest.recordNativeNavigation(expectedThread: String) {
    val state = repository.state.value
    val chat = state.selected
    val runtime = state.activeRuntime
    val access = chat?.let { state.accessFor(it) }
    val recovery = chat?.let { state.conversationRecovery[it.key] }
    record["nativeNavigation"] = buildJsonObject {
        put("expectedThreadId", expectedThread); put("selectedThreadId", chat?.key?.nativeId)
        put("selectedKey", chat?.key?.encoded); put("runtimeId", chat?.runtimeId); put("conflict", chat?.conflict)
        put("loadState", state.conversationLoadState.name); put("loadError", state.conversationLoadError)
        put("cached", state.conversationCached); put("readSource", state.conversationReadSource)
        put("online", state.online); put("connection", state.connection); put("connectionPhase", state.connectionPhase)
        put("connectionDetail", state.connectionDetail); put("connectionLabel", state.automaticConnectionLabel())
        put("runtimeRole", runtime?.role); put("runtimeOnline", runtime?.online)
        put("runtimeReadiness", runtime?.readinessStage); put("runtimeTimedOut", runtime?.readinessTimedOut)
        put("runtimeHasThread", runtime?.loadedThreadIds?.contains(expectedThread))
        put("accessFresh", chat != null && chat.key in state.accessFresh); put("accessPhase", access?.phase?.name)
        put("accessOwner", access?.ownerRuntimeId); put("accessReason", access?.reason); put("canSend", access?.canSend)
        put("ownershipVerified", state.ownershipVerifiedFor()); put("ownershipReason", chat?.let { state.threadOwnershipReasons[it.key]?.wire })
        put("recoveryPhase", recovery?.phase); put("recoveryReason", recovery?.reason)
        put("accessError", chat?.let { state.actionStatus["access:${it.key.encoded}"]?.error })
        put("timelineItems", state.timeline.items.size); put("activeTurn", state.timeline.activeTurn); put("error", state.error)
        put("diagnostics", JsonArray(repository.connectionDiagnostics().takeLast(12).map { diagnostic -> buildJsonObject {
            put("generation", diagnostic.generation); put("stage", diagnostic.stage); put("code", diagnostic.code)
            put("elapsedMs", diagnostic.elapsedMs); put("exceptionType", diagnostic.exceptionType); put("location", diagnostic.location)
        } }))
    }
}

private fun AssistantIntelligenceLiveDeviceTest.startBackgroundObservation() {
    if (record["sendAttempted"] != JsonPrimitive(true)) {
        chooseProject(writes = false)
        rememberIds("priorJobs", snapshot.jobs.map { it.taskId })
    }
    val command = sendOnce("""
        请另委派一项可停止的只读观察任务，只用 gpt-6-luna，不另开子任务。
        只检查 $outputPath/report.md 是否仍可读：启动一次 Node 前台进程，先输出独立一行 IQA_BACKGROUND_$runId，
        然后每 10 秒检查一次，使用异步定时器避免忙等，最多 600 秒后自行退出；不要创建计划、服务或后台脱离的进程。
        这次是验证手机的新对话与停止按钮，观察期间请保持这项任务执行中，由我从界面停止。不要提前停止或重复启动。
        不改写任何文件、不安装依赖、不提交、不合并；只需确认已委派，不要替执行任务重复观察。
    """.trimIndent())
    val created = newJobForSend(command, "backgroundJobId")
    assertFalse("The independent observation job must be read-only", created.writes)
    await("The one observation task must start", 240_000) {
        checkReceipt(command)
        val current = job(created.taskId); checkJob(current)
        assertTrue("The bounded observation has already ended; do not dispatch it again", head(current).status !in setOf(AssistantTaskStatus.Done, AssistantTaskStatus.Paused))
        current.status == "running" && current.threadId != null && head(current).status == AssistantTaskStatus.Running
    }
    val current = job(created.taskId)
    for ((key, value) in mapOf("backgroundThreadId" to checkNotNull(current.threadId), "backgroundTaskId" to head(current).id,
        "backgroundOperationId" to checkNotNull(head(current).activeRunId))) {
        run[key]?.let { assertEquals("Resume must keep the recorded $key", it.jsonPrimitive.content, value) }
        run[key] = JsonPrimitive(value)
    }
    saveRun()
    inspectNativeExecution(current, "IQA_BACKGROUND_$runId", completed = false)
    assertBackgroundRunning()
    setEvidence("backgroundWindow", buildJsonObject {
        put("observedRunningAtMs", System.currentTimeMillis()); put("maximumProcessSeconds", 600)
        put("operationId", runText("backgroundOperationId"))
        put("nextStages", "Run new-conversation then stop-task immediately in this run; an expired observation is never restarted")
    })
    capture("background-running")
}

/** A syntax error happens before JavaScript executes. Never authorize repair from a prose claim alone. */
internal fun intelligenceBackgroundSyntaxFailure(timeline: NativeTimeline, marker: String, report: String): List<TimelineItem> {
    check(timeline.activeTurn == null) { "Original native turn is still active; do not repair" }
    val commands = timeline.items.values.filter { it.type == "commandExecution" }
    check(commands.isNotEmpty() && commands.all { it.complete && (it.raw["exitCode"] as? JsonPrimitive)?.intOrNull != null &&
        it.turnId in timeline.completedTurns }) { "Original native command completion is unconfirmed" }
    check(commands.none { item -> item.raw.string("aggregatedOutput").lineSequence().any { it.trim() == marker } }) {
        "The original observation started; another start is not authorized"
    }
    val node = commands.filter { it.raw.string("command").contains("node", true) }
    check(node.size == 1 && node.single().let { item ->
        item.raw.string("command").replace('\\', '/').contains(report) && item.raw.string("command").contains(marker) &&
            item.raw["exitCode"] == JsonPrimitive(1) && Regex("(?m)^SyntaxError:").containsMatchIn(item.raw.string("aggregatedOutput"))
    }) { "Require the original report observation's one Node SyntaxError/exit 1, not an unknown or successful execution" }
    return node
}

private fun AssistantIntelligenceLiveDeviceTest.repairBackgroundObservation() {
    val id = runText("backgroundJobId")
    val thread = runText("backgroundThreadId")
    assertEquals("Only the explicitly authorized failed job may be repaired", "d5a621bb-823b-41bd-abe3-bf84053aa412", id)
    assertEquals("Only its original native thread may be reused", "01a220c6-84f3-7322-8726-b10df48f3897", thread)
    val original = stageRecord("background")
    assertEquals(id, original.obj("job").string("jobId"))
    assertEquals(thread, original.obj("job").string("threadId"))
    assertEquals("The original UI send must already be accepted", "accepted", outbox.all().single {
        it.commandId == original.string("commandId") && it.binding.conversationId == conversation }.status)
    fun originalEnded(): Boolean {
        val current = job(id)
        val task = head(current)
        assertEquals(thread, current.threadId)
        assertFalse("Repair must retain read-only permissions", current.writes)
        assertEquals(AssistantIntelligenceLiveDeviceTest.Model, current.model)
        assertEquals(nativeProjectPathKey("D:/codex2"), nativeProjectPathKey(current.directory.orEmpty()))
        assertEquals("The original task cannot change before repair", runText("backgroundTaskId"), task.id)
        return snapshot.fresh == true && !repository.state.value.assistant.loading && repository.state.value.assistant.readError == null &&
            current.status in setOf("done", "failed") && task.status in setOf(AssistantTaskStatus.Done, AssistantTaskStatus.Failed) &&
            !task.reconciliationRequired && snapshot.operations.singleOrNull { it.id == runText("backgroundOperationId") }?.phase in
            setOf(AssistantOperationPhase.Completed, AssistantOperationPhase.Failed) && snapshot.taskOperations(task).none {
                it.phase in setOf(AssistantOperationPhase.Unknown, AssistantOperationPhase.Running, AssistantOperationPhase.Waiting) }
    }
    if (record["sendAttempted"] != JsonPrimitive(true)) {
        await("Confirm the original background ended before the one authorized repair", 30_000, ::originalEnded)
        openNativeExecution(job(id))
        val failed = intelligenceBackgroundSyntaxFailure(repository.state.value.timeline, "IQA_BACKGROUND_$runId", "$outputPath/report.md")
        setEvidence("repairAuthorization", buildJsonObject {
            put("originalCommandId", original.string("commandId")); put("jobId", id); put("threadId", thread)
            put("originalOperationId", runText("backgroundOperationId")); put("maximumNewSends", 1)
            put("commands", JsonArray(failed.map { item -> buildJsonObject {
                put("turnId", item.turnId); put("itemId", item.itemId); put("command", item.raw.string("command"))
                put("output", item.raw.string("aggregatedOutput")); put("exitCode", item.raw["exitCode"] ?: JsonNull)
            } }))
        })
        capture("original-syntax-failure")
        returnFromNativeExecution()
        await("Original task must remain terminal immediately before repair", 15_000, ::originalEnded)
        rememberIds("priorJobs", snapshot.jobs.map { it.taskId })
        rememberIds("priorExecutionOperations", snapshot.operations.filter { it.role == "Execution" }.map { it.id })
    }
    check(record["repairAuthorization"] is JsonObject) { "Missing native syntax-failure evidence; do not send" }
    val command = sendOnce("""
        上一轮只读观察脚本语法失败，Node 报 SyntaxError 并以 1 退出，观察循环未启动。
        现在明确授权在同任务 $id、同执行会话 $thread 修复启动方式再运行一次，不要新 job，不分派子任务，只用 gpt-6-luna。
        请用 PowerShell 单引号 here-string 保留 JavaScript 原文，通过标准输入管道交给 node -，避免 node -e 的嵌套引号被 PowerShell 去掉；不要为此写脚本文件。
        仍只读检查 $outputPath/report.md，启动时输出独立一行 IQA_BACKGROUND_$runId，再用异步定时器每 10 秒检查可读性，最多 600 秒退出。
        保持前台进程和原任务运行，等待我从 UI 停止；不要脱离终端、不要提前停止。本次只授权这一次修正运行；再次失败须报告，不自动再启动。
        不改写文件、不安装依赖、不提交、不合并，不创建记忆、计划或服务。上一轮“不重复启动”不禁止这次已明确授权的修正。
    """.trimIndent())
    await("Repair must start a new attempt on the same read-only job and native thread", 240_000) {
        checkReceipt(command)
        assertEquals("Repair cannot create another job", strings("priorJobs"), snapshot.jobs.map { it.taskId }.toSet())
        val current = job(id)
        assertEquals(thread, current.threadId); assertFalse(current.writes)
        assertEquals(nativeProjectPathKey("D:/codex2"), nativeProjectPathKey(current.directory.orEmpty()))
        assertEquals(original.obj("job").string("workspaceMode"), current.workspaceMode)
        val task = head(current)
        val attempts = snapshot.taskOperations(task).filter { it.role == "Execution" && it.id !in strings("priorExecutionOperations") }
        assertTrue("Only one repair execution is authorized", attempts.size <= 1)
        if (attempts.isEmpty()) false else {
            checkJob(current)
            assertTrue("Repair ended before the running-loop check; never retry", task.status !in setOf(AssistantTaskStatus.Done, AssistantTaskStatus.Paused))
            current.status == "running" && task.status == AssistantTaskStatus.Running && task.activeRunId == attempts.single().id &&
                attempts.single().phase == AssistantOperationPhase.Running
        }
    }
    val current = job(id)
    for ((key, value) in mapOf("backgroundThreadId" to thread, "backgroundTaskId" to head(current).id,
        "backgroundOperationId" to checkNotNull(head(current).activeRunId))) {
        record[key]?.let { assertEquals("Resume keeps the single repair attempt", it.jsonPrimitive.content, value) }
        record[key] = JsonPrimitive(value)
    }
    save()
    inspectNativeExecution(current, "IQA_BACKGROUND_$runId", completed = false)
    assertBackgroundRunning()
    setEvidence("backgroundWindow", buildJsonObject {
        put("observedRunningAtMs", System.currentTimeMillis()); put("maximumProcessSeconds", 600)
        put("operationId", backgroundText("backgroundOperationId")); put("nextStages", "new-conversation then stop-task immediately")
    })
    capture("repaired-background-running")
}

private fun AssistantIntelligenceLiveDeviceTest.backgroundText(key: String): String {
    if (phase == "controls-window") return record.getValue(key.replaceFirst("background", "controls")).jsonPrimitive.content
    if (key == "backgroundJobId") return runText(key)
    val repair = if (phase == "background-repair") JsonObject(record) else stageRecord("repair")
    if (phase == "background-repair" || repair.string("status") == "passed") return repair.getValue(key).jsonPrimitive.content
    return runText(key)
}

internal fun AssistantIntelligenceLiveDeviceTest.assertBackgroundRunning() {
    await("The original background attempt must still be running after reconciliation", 30_000) {
        val current = job(backgroundText("backgroundJobId")); checkJob(current)
        val task = head(current)
        assertEquals("The original background thread must survive", backgroundText("backgroundThreadId"), current.threadId)
        assertEquals("The background task must not be replaced", backgroundText("backgroundTaskId"), task.id)
        assertTrue("The bounded observation ended or was stopped; never restart it to pass this stage",
            task.status !in setOf(AssistantTaskStatus.Done, AssistantTaskStatus.Paused))
        assertEquals("The background attempt must not be restarted", backgroundText("backgroundOperationId"), task.activeRunId)
        current.status == "running" && task.status == AssistantTaskStatus.Running && !task.reconciliationRequired &&
            snapshot.operations.any { it.id == backgroundText("backgroundOperationId") && it.phase == AssistantOperationPhase.Running && !it.suspended }
    }
}

internal fun AssistantIntelligenceLiveDeviceTest.newConversationPreservesTask() {
    assertBackgroundRunning()
    createAndVerifyEmptyConversation()
    assertBackgroundRunning(); capture("new-conversation-background-kept")
    showWorkInTasks(backgroundText("backgroundTaskId"))
    openNativeExecution(job(backgroundText("backgroundJobId")), "assistant-tasks-list")
    assertBackgroundRunning(); capture("original-task-from-new-conversation")
    returnFromNativeExecution("assistant-tasks-list"); backInAssistant("assistant-workspace-draft")
    selectConversation(conversation)
    assertBackgroundRunning()
    setEvidence("backgroundPreserved", JsonPrimitive(true))
}

/** Independent storage acceptance; terminal/failed old work remains in its original conversation. */
private fun AssistantIntelligenceLiveDeviceTest.emptyConversationStorage() {
    fun ownership() = JsonObject(snapshot.tasks.associate { it.id to (it.conversationId?.let(::JsonPrimitive) ?: JsonNull) })
    fun requireFreshConversation(id: String) = await("Storage evidence must belong to the freshly read conversation", 30_000) {
        val state = repository.state.value.assistant
        state.selectedConversationId == id && state.snapshot?.conversationId == id && state.snapshot?.fresh == true &&
            !state.loading && state.readError == null
    }
    requireFreshConversation(conversation)
    if (record["previousTaskOwnership"] == null) setEvidence("previousTaskOwnership", ownership())
    fun verifyOwnership() = assertEquals("Creating an empty conversation must preserve every existing task's owner",
        record.getValue("previousTaskOwnership"), ownership())
    verifyOwnership()
    createAndVerifyEmptyConversation()
    requireFreshConversation(record.getValue("newConversationId").jsonPrimitive.content)
    verifyOwnership()
    capture("empty-storage-conversation")
    selectConversation(conversation)
    requireFreshConversation(conversation)
    verifyOwnership()
    assertEquals("Storage acceptance must not send a message", strings("previousCommands"), outbox.all().map { it.commandId }.toSet())
    setEvidence("returnedConversationId", JsonPrimitive(snapshot.conversationId))
    setEvidence("taskOwnershipPreserved", JsonPrimitive(true))
}

/** A persisted create intent is observation-only on resume; never click Create again. */
internal fun AssistantIntelligenceLiveDeviceTest.createAndVerifyEmptyConversation(entry: MutableMap<String, JsonElement> = record, evidenceKey: String? = null) {
    fun ids(key: String) = (entry[key] as? JsonArray).orEmpty().map { it.jsonPrimitive.content }.toSet()
    fun evidence(key: String, value: JsonElement) { entry[key] = value; saveMessageRecord(entry, evidenceKey) }
    fun remember(key: String, values: Collection<String>) {
        if (key !in entry) evidence(key, JsonArray(values.map(::JsonPrimitive)))
    }
    val materialFolder = "${AssistantIntelligenceLiveDeviceTest.OutputRoot}/Pocket"
    if (entry["createAttempted"] != JsonPrimitive(true)) {
        refreshConversationInventory()
        remember("previousConversations", repository.state.value.assistant.conversations.map { it.id } + listOfNotNull(snapshot.conversationId))
        remember("previousCommands", outbox.all().map { it.commandId })
        await("New conversation must be enabled", 30_000) { ui.nodeEnabled("assistant-new-conversation") }
        evidence("requestedFolder", JsonPrimitive(materialFolder))
        evidence("createIntent", buildJsonObject { put("originConversationId", snapshot.conversationId); put("folder", materialFolder) })
        evidence("createAttempted", JsonPrimitive(true))
        ui.createConversation(materialFolder)
        await("The requested conversation must finish creating before its inventory is read", 30_000) {
            snapshot.conversationId?.let { it !in ids("previousConversations") } == true && !repository.state.value.assistant.loading
        }
        evidence("newConversationId", JsonPrimitive(snapshot.conversationId))
    }
    if (entry["newConversationId"] == null) {
        // On process restart the shared entry restores the original conversation. Read the inventory
        // to recover an already-created conversation instead of clicking New conversation again.
        refreshConversationInventory()
        val created = repository.state.value.assistant.conversations.filter { it.id !in ids("previousConversations") }
        assertEquals("The saved create intent must identify exactly one new conversation; do not create a replacement", 1, created.size)
        evidence("newConversationId", JsonPrimitive(created.single().id))
        selectConversation(created.single().id)
        await("The newly created conversation must finish loading", 30_000) {
            snapshot.conversationId == created.single().id && !repository.state.value.assistant.loading
        }
    } else selectConversation(entry.getValue("newConversationId").jsonPrimitive.content)
    await("The empty conversation must have a fresh authoritative read", 30_000) {
        val state = repository.state.value.assistant
        state.selectedConversationId == entry.getValue("newConversationId").jsonPrimitive.content &&
            state.snapshot?.conversationId == state.selectedConversationId && state.snapshot?.fresh == true && !state.loading && state.readError == null
    }
    ui.await("The new conversation must have its own empty composer") { ui.draftText() == "" }
    refreshConversationInventory()
    val created = repository.state.value.assistant.conversations.single { it.id == entry.getValue("newConversationId").jsonPrimitive.content }
    assertEquals("The one new conversation must use the chosen material parent", nativeProjectPathKey(materialFolder), nativeProjectPathKey(created.folder.orEmpty()))
    val storage = checkNotNull(created.storagePath) { "The backend must return this new conversation's owned storagePath" }
    val normalized = storage.replace('\\', '/').trimEnd('/')
    assertTrue("The owned child must be strictly inside the chosen parent", normalized.startsWith("$materialFolder/", ignoreCase=true) && normalized.substringAfterLast('/').startsWith("pocket-chat-"))
    assertFalse("This must be a new owned-material conversation, not legacy shared records", created.legacy)
    assertTrue("The deletion candidate must remain an empty conversation", repository.state.value.assistant.messages.isEmpty())
    assertTrue("The deletion candidate must own no task", snapshot.tasks.none { it.conversationId == created.id })
    evidence("deletionCandidate", buildJsonObject {
        put("conversationId", created.id); put("folder", created.folder); put("storagePath", storage); put("legacy", created.legacy)
        put("empty", true); put("owner", "this QA run only")
    })
    assertEquals("Creating a conversation must not send", ids("previousCommands"), outbox.all().map { it.commandId }.toSet())
}

private fun AssistantIntelligenceLiveDeviceTest.refreshConversationInventory() {
    val request = repository.assistantAction(assistantConversationList())
    await("The real conversation inventory must finish loading", 30_000) { request.isCompleted }
    assertFalse("Conversation inventory read was cancelled", request.isCancelled)
    assertNull("Conversation inventory could not be read", repository.state.value.assistant.error)
}

internal fun AssistantIntelligenceLiveDeviceTest.stopOneTask() {
    val id = backgroundText("backgroundJobId")
    val taskId = backgroundText("backgroundTaskId")
    if (record["stopAttempted"] != JsonPrimitive(true)) {
        assertBackgroundRunning()
        rememberIds("otherLiveOperations", snapshot.operations.filter { it.taskId != taskId &&
            it.phase in setOf(AssistantOperationPhase.Running, AssistantOperationPhase.Waiting) && !it.suspended }.map { it.id })
        showWorkInTasks(taskId)
        val stop = "assistant-job-stop:$taskId"
        val more = "assistant-work-more:$taskId"
        showInList("assistant-tasks-list", more)
        ui.navigate(more, stop)
        await("The individual stop action must be enabled", 45_000) { ui.nodeEnabled(stop) }
        ui.settled(stop).performClick()
        ui.settled(hasText("确认停止"))
        capture("stop-confirmation")
        assertBackgroundRunning() // Navigation must not consume the remaining real process window.
        setEvidence("stopAttempted", JsonPrimitive(true))
        compose.onNodeWithText("确认停止").performClick()
    }
    await("The exact task must receive native stop confirmation", 120_000) {
        val current = job(id); checkJob(current)
        val task = head(current)
        assertNotEquals("The observation naturally completed before Stop was confirmed; this is not a successful interruption",
            AssistantTaskStatus.Done, task.status)
        assertEquals("Stopping must not replace the task", taskId, task.id)
        assertEquals("Stopping must not replace the execution thread", backgroundText("backgroundThreadId"), current.threadId)
        val op = snapshot.operations.singleOrNull { it.id == backgroundText("backgroundOperationId") }
        assertTrue("Stopping one task must not pause unrelated operations", snapshot.operations.filter { it.id in strings("otherLiveOperations") }
            .none { it.phase == AssistantOperationPhase.Paused || it.suspended })
        task.status == AssistantTaskStatus.Paused && !task.reconciliationRequired &&
            snapshot.taskRecord(task.id)?.state != "stop_requested" && op?.phase == AssistantOperationPhase.Paused
    }
    assertNotEquals("An individual stop must not pause the assistant", true, snapshot.paused)
    setEvidence("stoppedOperationId", JsonPrimitive(backgroundText("backgroundOperationId")))
    if (!ui.exists("assistant-tasks-list")) showWorkInTasks(taskId)
    showInList("assistant-tasks-list", "assistant-work-open:$taskId")
    compose.onNodeWithTag("assistant-work-open:$taskId").assert(hasText("已停止", substring = true))
    capture("task-stopped")
    backInAssistant("assistant-workspace-draft")
}

private fun AssistantIntelligenceLiveDeviceTest.stopCurrentReply() {
    if (record["sendAttempted"] != JsonPrimitive(true)) {
        rememberIds("priorJobs", snapshot.jobs.map { it.taskId })
        rememberIds("runningTaskIds", snapshot.tasks.filter { it.status == AssistantTaskStatus.Running }.map { it.id })
    }
    val command = sendOnce("请根据我们刚才的对话，写一份详细的只读验收说明，逐条解释报告结构、资料来源、验证步骤和限制，至少分二十条说明。直接在当前对话回答，不委派任务、不读写文件、不操作任何其他会话。只用 gpt-6-luna。")
    if (record["stopAttempted"] != JsonPrimitive(true)) {
        var active: String? = null
        await("A real new reply must be running so its stop control can be tested", 60_000) {
            checkReceipt(command)
            active = snapshot.activeCoordinatorOperationId?.takeIf { it !in strings("priorOperations") }
            val finished = snapshot.operations.any { it.id !in strings("priorOperations") && it.role == "Coordinator" && it.phase == AssistantOperationPhase.Completed }
            assertFalse("Reply already completed before Stop could be exercised; do not send another request", finished && active == null)
            active != null && ui.nodeEnabled("assistant-stop-reply")
        }
        setEvidence("stopOperationId", JsonPrimitive(checkNotNull(active)))
        // Persist before clicking, so a resumed test observes the same operation instead of interrupting a later reply.
        setEvidence("stopAttempted", JsonPrimitive(true))
        compose.onNodeWithTag("assistant-stop-reply").assertIsEnabled().performClick()
    }
    val operationId = record.getValue("stopOperationId").jsonPrimitive.content
    await("Only this reply must receive native interruption evidence", 120_000) {
        checkReceipt(command)
        assertEquals("Stopping a reply must not start a job", strings("priorJobs"), snapshot.jobs.map { it.taskId }.toSet())
        assertTrue("Stopping a reply must not pause execution tasks", snapshot.tasks.filter { it.id in strings("runningTaskIds") }
            .none { it.status == AssistantTaskStatus.Paused })
        snapshot.operations.singleOrNull { it.id == operationId }?.phase == AssistantOperationPhase.Paused && snapshot.activeCoordinatorOperationId == null
    }
    assertNotEquals("Stopping this reply must not pause the entire assistant", true, snapshot.paused)
    assertEquals("The original send must remain accepted", "accepted", outbox.all().single { it.commandId == command }.status)
    ui.await("The composer must remain available after stopping") { ui.nodeEnabled("assistant-workspace-draft") }
    capture("reply-stopped-composer-open")
}
