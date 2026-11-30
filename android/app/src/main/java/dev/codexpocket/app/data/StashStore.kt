package dev.codexpocket.app.data

import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.json.*
import java.io.File
import java.io.InputStream
import java.util.UUID

/**
 * The phone's notes. The files are the data: `N.md` plus an `N/` folder of attachments, numbered from
 * `.stash.json`. Everything in memory can be rebuilt by reading the folder again.
 */
class StashStore(val root: File, private val clock: () -> Long = System::currentTimeMillis) {
    private val io = Dispatchers.IO.limitedParallelism(1)
    private val _notes = MutableStateFlow<List<StashNote>>(emptyList())
    val notes: StateFlow<List<StashNote>> = _notes.asStateFlow()
    private val _settings = MutableStateFlow(StashSettings())
    val settings: StateFlow<StashSettings> = _settings.asStateFlow()
    private val _loaded = MutableStateFlow(false)
    val loaded: StateFlow<Boolean> = _loaded.asStateFlow()
    private val index = File(root, ".stash.json")

    init { CoroutineScope(SupervisorJob() + io).launch { reload() } }

    suspend fun reload() = withContext(io) {
        root.mkdirs()
        val found = root.listFiles { file -> file.isFile && file.name.matches(Regex("""\d{1,9}\.md""")) }.orEmpty().mapNotNull { file ->
            runCatching { StashFile.decode(file.readText(), file.nameWithoutExtension.toInt()) }.getOrNull()
        }
        val saved = readIndex()
        val highest = found.maxOfOrNull { it.id } ?: 0
        _settings.value = saved.copy(next = maxOf(saved.next, highest + 1))
        publish(found)
        _loaded.value = true
    }

    fun note(id: Int): StashNote? = _notes.value.firstOrNull { it.id == id }

    /** A new, unsaved note with its own number, so attachments have a folder from the first moment. */
    suspend fun draft(project: String? = null, sourceChat: String? = null, sourceTitle: String? = null): StashNote = withContext(io) {
        val settings = _settings.value
        val id = settings.next
        writeIndex(settings.copy(next = id + 1))
        val now = clock()
        StashNote(id, created = now, updated = now, project = project, sourceChat = sourceChat, sourceTitle = sourceTitle)
    }

    /** Writes [note]; an empty note is discarded instead. Returns what is stored, or null when nothing is. */
    suspend fun save(note: StashNote): StashNote? = withContext(io) {
        if (note.blank) { discardLocked(note.id); return@withContext null }
        val previous = note(note.id)
        val changed = previous == null || previous.body != note.body || previous.title != note.title
        val stored = note.copy(updated = if (previous == null || previous != note) clock() else note.updated,
            revision = if (changed) maxOf(note.revision, previous?.revision ?: 0) + 1 else note.revision)
        write(stored)
        stored
    }

    suspend fun update(id: Int, transform: (StashNote) -> StashNote): StashNote? = withContext(io) {
        val current = note(id) ?: return@withContext null
        val next = transform(current)
        if (next == current) return@withContext current
        if (next.blank) { discardLocked(id); return@withContext null }
        val changed = next.body != current.body || next.title != current.title
        val stored = next.copy(id = id, updated = clock(), revision = if (changed) current.revision + 1 else current.revision)
        write(stored)
        stored
    }

    /** Drops a note and its attachments. The number goes back when no later note has taken one. */
    suspend fun discard(id: Int) = withContext(io) { discardLocked(id) }

    suspend fun delete(ids: Collection<Int>) = withContext(io) { ids.forEach { discardLocked(it) } }

    /**
     * Folds [ids] into the oldest of them: bodies in number order, attachments moved over, links and
     * the project kept. The merged note is as far along as the least advanced of them.
     */
    suspend fun merge(ids: Collection<Int>): StashNote? = withContext(io) {
        val notes = ids.distinct().mapNotNull(::note).sortedBy { it.id }
        if (notes.size < 2) return@withContext notes.firstOrNull()
        val keep = notes.first()
        val bodies = notes.map { note ->
            if (note.id == keep.id) note.body else moveAssets(note.id, keep.id, note.body).let { body ->
                listOf(note.title.takeIf(String::isNotBlank)?.let { "## $it" }, body.trim()).filterNotNull().filter(String::isNotBlank).joinToString("\n\n")
            }
        }
        val merged = keep.copy(
            body = bodies.map(String::trim).filter(String::isNotBlank).joinToString("\n\n---\n\n"),
            pinned = notes.any { it.pinned },
            status = notes.minOf { it.status },
            project = keep.project ?: notes.firstNotNullOfOrNull { it.project },
            links = notes.flatMap { it.links }.distinctBy { it.chat },
            updated = clock(), revision = keep.revision + 1,
        )
        write(merged)
        notes.drop(1).forEach { discardLocked(it.id) }
        merged
    }

    /** Copies an attachment into the note's folder and returns its path relative to the Stash folder. */
    suspend fun addAsset(id: Int, input: InputStream, name: String, maxBytes: Long = MAX_ASSET_BYTES): String = withContext(io) {
        val folder = File(root, id.toString()).apply { mkdirs() }
        val extension = name.substringAfterLast('.', "").lowercase().filter { it.isLetterOrDigit() }.take(8)
        val file = File(folder, UUID.randomUUID().toString() + if (extension.isEmpty()) "" else ".$extension")
        var total = 0L
        try {
            input.use { source -> file.outputStream().use { sink ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val read = source.read(buffer)
                    if (read < 0) break
                    total += read
                    if (total > maxBytes) throw StashTooLarge(maxBytes)
                    sink.write(buffer, 0, read)
                }
            } }
        } catch (failure: Throwable) { file.delete(); throw failure }
        "$id/${file.name}"
    }

    /** The file behind a relative attachment path, never anything outside the Stash folder. */
    fun asset(relative: String): File? {
        if (!relative.matches(Regex("""\d{1,9}/[A-Za-z0-9._-]{1,80}""")) || ".." in relative) return null
        return File(root, relative).takeIf { it.isFile }
    }

    suspend fun setSettings(transform: (StashSettings) -> StashSettings) = withContext(io) { writeIndex(transform(_settings.value)) }

    private fun discardLocked(id: Int) {
        File(root, "$id.md").delete()
        File(root, id.toString()).deleteRecursively()
        publish(_notes.value.filterNot { it.id == id })
        val settings = _settings.value
        if (settings.next == id + 1) writeIndex(settings.copy(next = id))
    }

    private fun moveAssets(from: Int, to: Int, body: String): String {
        val source = File(root, from.toString())
        if (!source.isDirectory) return body
        val target = File(root, to.toString()).apply { mkdirs() }
        source.listFiles().orEmpty().forEach { file -> file.renameTo(File(target, file.name)) || run { file.copyTo(File(target, file.name), true); file.delete() } }
        return body.replace("]($from/", "]($to/")
    }

    private fun write(note: StashNote) {
        root.mkdirs()
        val file = File(root, "${note.id}.md")
        val temporary = File(root, ".${note.id}.md.tmp")
        temporary.writeText(StashFile.encode(note))
        if (!temporary.renameTo(file)) { file.delete(); check(temporary.renameTo(file)) { "无法保存这条灵感" } }
        publish(_notes.value.filterNot { it.id == note.id } + note)
    }

    private fun publish(notes: List<StashNote>) { _notes.value = notes.sortedByDescending { it.id } }

    private fun readIndex(): StashSettings = runCatching {
        val o = pocketJson.parseToJsonElement(index.readText()).jsonObject
        StashSettings((o["next"] as? JsonPrimitive)?.intOrNull ?: 1, (o["model"] as? JsonPrimitive)?.contentOrNull?.takeIf(String::isNotBlank),
            (o["welcomed"] as? JsonPrimitive)?.booleanOrNull == true)
    }.getOrDefault(StashSettings())

    private fun writeIndex(settings: StashSettings) {
        root.mkdirs()
        val temporary = File(root, ".stash.json.tmp")
        temporary.writeText(buildJsonObject {
            put("next", settings.next); settings.model?.let { put("model", it) }; put("welcomed", settings.welcomed)
        }.toString())
        if (!temporary.renameTo(index)) { index.delete(); temporary.renameTo(index) }
        _settings.value = settings
    }

    companion object { const val MAX_ASSET_BYTES = 50L * 1024 * 1024 }
}

data class StashSettings(val next: Int = 1, val model: String? = null, val welcomed: Boolean = false)

class StashTooLarge(val limit: Long) : Exception("文件超过 ${limit / 1024 / 1024} MB")

enum class StashWithin(val label: String, val days: Int?) { All("全部时间", null), Day("今天", 1), Week("7 天内", 7), Month("30 天内", 30) }

/** The list's filters. Empty sets mean "any". */
data class StashFilter(
    val query: String = "",
    val statuses: Set<StashStatus> = emptySet(),
    val within: StashWithin = StashWithin.All,
    val projects: Set<String> = emptySet(),
    val showDone: Boolean = false,
    /** Only notes with a to-do still to be done. */
    val todoOnly: Boolean = false,
) {
    val active get() = statuses.isNotEmpty() || within != StashWithin.All || projects.isNotEmpty()
}

data class StashGroups(val pinned: List<StashNote>, val others: List<StashNote>, val done: List<StashNote>) {
    val empty get() = pinned.isEmpty() && others.isEmpty() && done.isEmpty()
}

/** Pinned first, then the rest, newest number first; finished ones sink to the bottom only when asked for. */
fun StashFilter.groups(notes: List<StashNote>, now: Long = System.currentTimeMillis()): StashGroups {
    val words = query.trim().lowercase().split(Regex("\\s+")).filter(String::isNotBlank)
    val since = within.days?.let { now - it * 24L * 60 * 60 * 1000 }
    val matching = notes.filter { note ->
        (statuses.isEmpty() || note.status in statuses) &&
            (since == null || note.updated >= since) &&
            (projects.isEmpty() || note.project in projects) &&
            (!todoOnly || StashText.tasks(note.body).any { !it.done }) &&
            (words.isEmpty() || (note.title + "\n" + note.body + "\n#" + note.id).lowercase().let { text -> words.all(text::contains) })
    }.sortedByDescending { it.id }
    val (done, open) = matching.partition { it.status == StashStatus.Done }
    val showFinished = showDone || StashStatus.Done in statuses
    return StashGroups(open.filter { it.pinned }, open.filterNot { it.pinned }, if (showFinished) done else emptyList())
}
