package dev.codexpocket.app

import kotlinx.serialization.json.*
import org.junit.Assert.*

/** One real UI send against a selected project. The shared journal never repeats it on resume. */
internal fun AssistantIntelligenceLiveDeviceTest.simpleProjectRead() {
    if (record["sendAttempted"] != JsonPrimitive(true)) {
        chooseProject(writes = false)
        rememberIds("priorJobs", snapshot.jobs.map { it.taskId })
    }
    val command = sendOnce("读一下已选项目的 README.md，用两句话告诉我这个项目做什么、手机和电脑怎样配合。只读，不修改文件。")
    val reply = completedReply(command)
    assertTrue("Reading the README must not create a work conversation", snapshot.jobs.all { it.taskId in strings("priorJobs") })
    assertTrue("The completed answer must explain the project", reply.contains("Pocket", ignoreCase = true) || reply.contains("口袋"))
    assertTrue("Explain phone and desktop roles", reply.contains("手机") || reply.contains("Android", ignoreCase = true))
    assertTrue("Explain desktop role", reply.contains("电脑") || reply.contains("桌面") || reply.contains("Windows", ignoreCase = true))
    record["newJobCount"] = JsonPrimitive(snapshot.jobs.count { it.taskId !in strings("priorJobs") })
    record["coordinatorThreadId"] = JsonPrimitive(snapshot.coordinatorThreadId)
    record["semanticReview"] = JsonPrimitive("Compare saved reply with README and native assistant_read_project_file tool result")
    save()
}
