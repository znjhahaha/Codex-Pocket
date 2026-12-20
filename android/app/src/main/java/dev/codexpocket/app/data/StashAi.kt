package dev.codexpocket.app.data

import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.*
import java.io.File
import java.util.UUID

/** Stash uses ordinary account runtimes, never the assistant's private Host. */
internal fun PocketState.stashRuntime(method: String? = null): RuntimeInfo? {
    val eligible = runtimes.filter { it.online && it.isCodex && it.source in setOf("cli", "desktop") &&
        it.role !in setOf("managedHost", "desktopAuxiliary") && (method == null || supports(method, it)) }
    return eligible.firstOrNull { it.source == "cli" } ?: eligible.firstOrNull()
}

enum class StashAction(val wire: String, val label: String) {
    Clarify("clarify", "说清楚"), Polish("polish", "润色"), Title("title", "生成标题");
    companion object { fun of(value: String?) = entries.firstOrNull { it.wire == value } }
}

/** One AI request waiting for the computer. [start]..[end] is the selected text a polish applies to; -1 is the whole note. */
data class StashJob(val id: String, val note: Int, val action: StashAction, val revision: Long, val start: Int = -1, val end: Int = -1,
    val original: String = "", val attempt: Int = 0, val createdAt: Long = 0) {
    fun json() = buildJsonObject {
        put("id", id); put("note", note); put("action", action.wire); put("revision", revision)
        put("start", start); put("end", end); put("original", original); put("attempt", attempt); put("createdAt", createdAt)
    }
    companion object {
        fun from(value: JsonElement): StashJob? = runCatching {
            val o = value.jsonObject
            StashJob(o.getValue("id").jsonPrimitive.content, o.getValue("note").jsonPrimitive.int,
                StashAction.of(o["action"]?.jsonPrimitive?.content) ?: return null, o.getValue("revision").jsonPrimitive.long,
                o["start"]?.jsonPrimitive?.int ?: -1, o["end"]?.jsonPrimitive?.int ?: -1, o["original"]?.jsonPrimitive?.content.orEmpty(),
                o["attempt"]?.jsonPrimitive?.int ?: 0, o["createdAt"]?.jsonPrimitive?.long ?: 0)
        }.getOrNull()
    }
}

data class StashAiMessage(val note: Int, val text: String, val serial: Long)

data class StashAiState(
    val jobs: List<StashJob> = emptyList(),
    val running: String? = null,
    val messages: List<StashAiMessage> = emptyList(),
    /** The text an applied rewrite replaced, so the rewrite can be taken back. Kept for this run of the app. */
    val undo: Map<Int, String> = emptyMap(),
) {
    fun pending(note: Int) = jobs.filter { it.note == note }
}

/** The computer's answer could not be had right now; the job waits for the next connection. */
class StashAiOffline(message: String = "电脑未连接") : Exception(message)

/**
 * The queue of AI requests. Notes stay on the phone; each request goes to the computer, and a result is applied only
 * to the revision it was computed from, so nothing the user typed meanwhile is overwritten.
 */
class StashAi(
    private val store: StashStore,
    private val call: suspend (action: StashAction, text: String, images: List<File>, model: String?) -> String,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    private val file = File(store.root, ".ai-queue.json")
    private val gate = Mutex()
    private val _state = MutableStateFlow(StashAiState(jobs = read()))
    val state: StateFlow<StashAiState> = _state.asStateFlow()
    private var serial = 0L

    fun enqueue(note: StashNote, action: StashAction, start: Int = -1, end: Int = -1): StashJob? {
        if (note.body.isBlank()) return null
        if (_state.value.jobs.any { it.note == note.id && it.action == action }) return null
        val selected = start in 0 until end && end <= note.body.length
        val job = StashJob(UUID.randomUUID().toString(), note.id, action, note.revision,
            if (selected) start else -1, if (selected) end else -1, if (selected) note.body.substring(start, end) else "", createdAt = clock())
        _state.update { it.copy(jobs = it.jobs + job) }
        persist()
        return job
    }

    fun cancel(id: String) { _state.update { it.copy(jobs = it.jobs.filterNot { job -> job.id == id && it.running != id }) }; persist() }

    fun dismiss(serial: Long) = _state.update { it.copy(messages = it.messages.filterNot { m -> m.serial == serial }) }

    suspend fun undo(note: Int): Boolean {
        val previous = _state.value.undo[note] ?: return false
        store.update(note) { it.copy(body = previous) } ?: return false
        _state.update { it.copy(undo = it.undo - note) }
        return true
    }

    /** Runs queued requests one at a time until the queue is empty or the computer goes away. */
    suspend fun drain() = gate.withLock {
        while (true) {
            val job = _state.value.jobs.firstOrNull() ?: return@withLock
            _state.update { it.copy(running = job.id) }
            val outcome = try { run(job) } catch (offline: StashAiOffline) { _state.update { it.copy(running = null) }; return@withLock }
            catch (cancelled: CancellationException) { _state.update { it.copy(running = null) }; throw cancelled }
            catch (failure: Exception) { Outcome.Failed(failure.message?.takeIf(String::isNotBlank) ?: "电脑没有完成这次请求") }
            _state.update { s ->
                val jobs = s.jobs.filterNot { it.id == job.id } + listOfNotNull((outcome as? Outcome.Retry)?.job)
                s.copy(jobs = jobs, running = null, messages = (outcome as? Outcome.Failed)?.let { s.messages + StashAiMessage(job.note, "${job.action.label}：${it.reason}", ++serial) } ?: s.messages)
            }
            persist()
        }
    }

    private sealed interface Outcome { object Done : Outcome; data class Failed(val reason: String) : Outcome; data class Retry(val job: StashJob) : Outcome }

    private suspend fun run(job: StashJob): Outcome {
        val note = store.note(job.note) ?: return Outcome.Done
        if (note.revision != job.revision) return Outcome.Failed("正文已经改过，没有替换。需要的话请再试一次")
        val text = if (job.start >= 0) job.original else note.body
        val images = if (job.start >= 0) emptyList() else StashText.imagePaths(note.body).mapNotNull(store::asset)
            .filter { it.extension.lowercase() in setOf("png", "jpg", "jpeg", "webp") && it.length() <= 5L * 1024 * 1024 }.take(8)
        val result = call(job.action, text, images, store.settings.value.model).trim()
        if (result.isBlank()) return Outcome.Failed("模型没有返回内容")
        val latest = store.note(job.note) ?: return Outcome.Done
        if (latest.revision != job.revision) return Outcome.Failed("正文已经改过，没有替换。需要的话请再试一次")
        when (job.action) {
            StashAction.Title -> {
                val title = result.lineSequence().first().trim().trim('"', '“', '”', '「', '」', '《', '》', '#', ' ').take(40)
                if (title.isBlank()) return Outcome.Failed("模型没有给出标题")
                store.update(job.note) { it.copy(title = title) }
            }
            StashAction.Polish -> {
                if (!StashText.polishAcceptable(text, result)) return Outcome.Failed("结果比原文长太多，像是扩写，没有采用")
                if (!StashText.keepsImages(text, result)) return Outcome.Failed("结果丢了图片标记，没有采用")
                val body = if (job.start >= 0) {
                    if (latest.body.length < job.end || latest.body.substring(job.start, job.end) != job.original) return Outcome.Failed("选中的文字已经变了，没有替换")
                    latest.body.replaceRange(job.start, job.end, result)
                } else result
                if (body == latest.body) return Outcome.Done
                store.update(job.note) { it.copy(body = body) }
                _state.update { it.copy(undo = it.undo + (job.note to latest.body)) }
            }
            StashAction.Clarify -> {
                if (!StashText.keepsImages(text, result)) {
                    return if (job.attempt == 0) Outcome.Retry(job.copy(id = UUID.randomUUID().toString(), attempt = 1))
                    else Outcome.Failed("整理后的正文丢了图片，没有采用")
                }
                store.update(job.note) { it.copy(body = result, status = if (it.status == StashStatus.Collect) StashStatus.Ready else it.status) }
                _state.update { it.copy(undo = it.undo + (job.note to latest.body)) }
            }
        }
        return Outcome.Done
    }

    private fun read(): List<StashJob> = runCatching {
        pocketJson.parseToJsonElement(file.readText()).jsonArray.mapNotNull(StashJob::from)
    }.getOrDefault(emptyList())

    private fun persist() = runCatching {
        file.parentFile?.mkdirs()
        val temporary = File(file.parentFile, ".ai-queue.json.tmp")
        temporary.writeText(JsonArray(_state.value.jobs.map(StashJob::json)).toString())
        if (!temporary.renameTo(file)) { file.delete(); temporary.renameTo(file) }
    }
}
