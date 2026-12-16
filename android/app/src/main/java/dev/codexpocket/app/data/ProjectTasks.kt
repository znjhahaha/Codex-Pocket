package dev.codexpocket.app.data

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.json.*

/** Only deliberately followed messages are kept. Native turn IDs are scoped to their original thread. */
internal data class Follow(
    val thread: ThreadKey, val message: String, val title: String, val project: String,
    val turns: List<String>, val accepted: Boolean = false, val ended: Boolean = false,
) {
    val id get() = JsonArray(listOf(JsonPrimitive(thread.encoded), JsonPrimitive(message))).toString()
    fun attach(owner: ThreadKey, turn: String): Follow =
        if (thread != owner || turn.isBlank() || turn in turns) this
        else copy(turns = turns + turn, accepted = false, ended = false)

    fun json() = buildJsonObject {
        put("thread", thread.encoded); put("message", message); put("title", title); put("cwd", project)
        put("turns", JsonArray(turns.map(::JsonPrimitive))); put("accepted", accepted); put("ended", ended)
    }
    companion object {
        fun read(o: JsonObject) = Follow(ThreadKey.decode(o.string("thread")), o.string("message"),
            o.string("title"), o.string("cwd"), o.array("turns").map { it.jsonPrimitive.content }.also { require(it.isNotEmpty()) },
            o.flag("accepted"), o.flag("ended"))
    }
}

internal class ProjectTasks(context: Context, val location: String) {
    private val store = context.getSharedPreferences("pocket-follow-$location", Context.MODE_PRIVATE)
    private val records = MutableStateFlow(store.all.values.mapNotNull {
        runCatching { Follow.read(pocketJson.parseToJsonElement(it as String).jsonObject) }.getOrNull()
    }.associateBy { it.id })
    val tasks = records.asStateFlow()

    @Synchronized private fun save(task: Follow) {
        if (records.value[task.id] == task) return
        store.edit().putString(task.id, task.json().toString()).apply()
        records.value = records.value + (task.id to task)
    }
    @Synchronized fun follow(chat: ChatEntity, item: TimelineItem, title: String, timeline: NativeTimeline) {
        if (item.type != "userMessage" || item.turnId.isBlank() || item.raw.flag("_pocketOptimistic")) return
        val task = Follow(chat.key, item.key, title.take(160).ifBlank { chat.title }, chat.cwd, listOf(item.turnId),
            ended = item.turnId in timeline.completedTurns)
        if (task.id !in records.value) save(task)
    }
    @Synchronized fun accept(task: Follow, done: Boolean) {
        if (records.value[task.id] == task && task.ended) save(task.copy(accepted = done))
    }
    @Synchronized fun link(id: String, thread: ThreadKey, turn: String) {
        records.value[id]?.let { save(it.attach(thread, turn)) }
    }
    @Synchronized fun observe(key: ThreadKey, timeline: NativeTimeline) {
        if (timeline.completedTurns.isEmpty()) return
        records.value.values.filter { it.thread == key && !it.ended && it.turns.last() in timeline.completedTurns }
            .forEach { save(it.copy(ended = true)) }
    }
    @Synchronized fun forget(computer: String) {
        val removed = records.value.filterValues { it.thread.computerId == computer }.keys
        val edit = store.edit()
        removed.forEach { edit.remove(it) }
        edit.apply()
        records.value = records.value - removed
    }
}

internal fun Follow.evidence(timeline: NativeTimeline): String {
    val excerpts = timeline.items.values.filter { it.turnId in turns && it.type in setOf("userMessage", "agentMessage") }
        .joinToString("\n") { it.type + ": " + it.text.take(2000) }
    require(excerpts.isNotBlank())
    return title + "\n" + excerpts.takeLast(7000)
}
