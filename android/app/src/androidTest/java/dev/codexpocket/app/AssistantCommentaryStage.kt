package dev.codexpocket.app

import androidx.compose.ui.test.*
import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import org.junit.Assert.*

/** A real project read: public speech must reach the app before the operation completes. */
internal fun AssistantIntelligenceLiveDeviceTest.liveProjectCommentary() {
    if (record["sendAttempted"] != JsonPrimitive(true)) {
        chooseProject(writes = false)
        rememberIds("priorJobs", snapshot.jobs.map { it.taskId })
    }
    val command = sendOnce("帮我读一下已选项目 README.md 和 AGENTS.md，解释这个项目手机与电脑怎样配合，再挑两条开发约束告诉我为什么要注意。你可以边看边和我说进展，最后用三四句话讲清楚；只读，不修改文件，不委派任务。")
    if (record["intermediateVisible"] != JsonPrimitive(true)) {
        var interim: AssistantLiveMessage? = null
        var operation: String? = null
        await("Public commentary must be visible while the real project read is still running", 180_000) {
            val state=repository.state.value.assistant
            val scope=commandScope(command)
            scope.requireNoFailure()
            val active=scope.operations.firstOrNull {it.role=="Coordinator" && it.phase==AssistantOperationPhase.Running}
            operation=active?.id
            interim=if(active==null) null else state.streamingCoordinatorMessages?.firstOrNull {it.text.length>8}
                ?: state.messages.firstOrNull {it.operationId==active.id && it.id.startsWith("assistant-item:") && it.text.length>8}
                    ?.let {AssistantLiveMessage(it.id,it.text)}
            interim?.let {ui.exists("assistant-message:${it.id}")} == true && ui.exists("assistant-typing")
        }
        ui.frames(8)
        val item=checkNotNull(interim)
        compose.onNodeWithTag("assistant-message:${item.id}").assertIsDisplayed()
        compose.onNodeWithTag("assistant-typing").assertIsDisplayed()
        assertTrue("The observed bubble must precede completion", snapshot.operations.any {it.id==operation && it.phase==AssistantOperationPhase.Running})
        record["intermediateVisible"]=JsonPrimitive(true)
        record["intermediate"]=buildJsonObject {put("id",item.id);put("text",item.text);put("operationId",operation);put("phase","Running")}
        capture("during-work"); save()
    }
    val reply=completedReply(command)
    assertTrue(reply.contains("手机") || reply.contains("Android",true))
    assertTrue(reply.contains("电脑") || reply.contains("Windows",true))
    assertEquals(0,snapshot.jobs.count {it.taskId !in strings("priorJobs")})
    val replies=record.getValue("replies").jsonArray
    assertTrue("Commentary and final answer keep separate native identities",replies.size>=2)
    assertEquals(replies.size,replies.map {it.jsonObject.getValue("id")}.toSet().size)
    ui.frames(20)
    compose.onNodeWithTag("assistant-typing").assertDoesNotExist()
    capture("final-reply")
    // Re-enter from the actual page: stored history must retain the same public messages once each.
    compose.onNodeWithTag("assistant-back").performClick(); ui.frames(20)
    ui.navigate("assistant-pocket-button","assistant-workspace-draft")
    await("Re-entered history must contain every public message",30_000) {
        val messages=repository.state.value.assistant.messages
        replies.all {raw -> messages.count {it.id==raw.jsonObject.getValue("id").jsonPrimitive.content}==1}
    }
    ui.frames(20)
    compose.onNodeWithTag("assistant-typing").assertDoesNotExist()
    record["reentryNoDuplicate"]=JsonPrimitive(true)
    record["newJobCount"]=JsonPrimitive(0)
    save()
}
