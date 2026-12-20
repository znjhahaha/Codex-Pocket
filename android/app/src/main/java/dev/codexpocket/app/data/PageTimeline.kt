package dev.codexpocket.app.data

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.serialization.json.*
import java.io.File
import java.security.MessageDigest

/**
 * One picture of a previewed page, kept for the turn whose changes it shows. [width] and [height] are the view's, with
 * [x] and [y] how far it was scrolled: two pictures of the same view can be laid over one another. [fresh] says the
 * page was loaded after the turn ended; a page that was already open then is as its server left it, changed in place
 * or not at all. [late] says the turn's end was not seen from the preview: the picture was taken the next time the
 * page was opened. [endedAt] is the turn's own time where Codex gave one.
 */
data class PageCapture(val id: String, val turn: String, val port: Int, val path: String, val width: Int, val height: Int, val x: Int, val y: Int,
    val desktop: Boolean, val takenAt: Long, val endedAt: Long? = null, val fresh: Boolean = true, val late: Boolean = false, val bytes: Long = 0) {
    /** When the turn ended, as near as is known. */
    val time: Long get() = endedAt ?: takenAt
    fun sameView(other: PageCapture) = port == other.port && path == other.path && width == other.width && height == other.height &&
        x == other.x && y == other.y && desktop == other.desktop
    fun json() = buildJsonObject {
        put("id", id); put("turn", turn); put("port", port); put("path", path); put("width", width); put("height", height); put("x", x); put("y", y)
        put("desktop", desktop); put("takenAt", takenAt); endedAt?.let { put("endedAt", it) }; put("fresh", fresh); put("late", late); put("bytes", bytes)
    }
    companion object {
        fun read(o: JsonObject): PageCapture? {
            val id = o.string("id")
            if (!Regex("[0-9a-z]{1,40}").matches(id) || o.string("turn").isEmpty()) return null
            return PageCapture(id, o.string("turn"), o.number("port").toInt(), o.string("path", "/"), o.number("width").toInt(), o.number("height").toInt(),
                o.number("x").toInt(), o.number("y").toInt(), o.flag("desktop"), o.number("takenAt"), (o["endedAt"] as? JsonPrimitive)?.longOrNull,
                o.flag("fresh", true), o.flag("late"), o.number("bytes"))
        }
    }
}

/** A turn that is over and changed files: the page shows its result until another one changes something. */
data class PageTurn(val id: String, val endedAt: Long? = null)

/** A picture to take now, for [turn]. */
data class PageOrder(val turn: PageTurn, val fresh: Boolean, val late: Boolean)

object PageTimelines {
    /** Pictures kept for one conversation; the oldest go first. */
    const val MAX_CAPTURES = 24
    /** What all the pictures of one execution location may take on the phone. */
    const val MAX_BYTES = 64L * 1024 * 1024
    /** How long the page is left alone before it is photographed: a hot reload has painted and pictures have arrived by then. */
    const val SETTLE_MILLIS = 1_200L

    /**
     * The turn whose result a page of this conversation shows now: the last one that changed files, once it is over.
     * While a turn that has changed something is still running the page is between two states, and nothing is due.
     */
    fun due(timeline: NativeTimeline): PageTurn? {
        val turn = timeline.items.values.lastOrNull(PreviewOffers::edited)?.turnId ?: return null
        val info = timeline.turns[turn]
        val over = turn != timeline.activeTurn && (turn in timeline.completedTurns || info?.status in setOf("completed", "failed", "interrupted"))
        return if (over) PageTurn(turn, info?.completedAtMs) else null
    }

    /**
     * Whether the page in front of the reader is photographed now. [arrived] is the turn that was due as this preview
     * opened, whose end was therefore not seen from it; [document] the turn that was due as the page shown was
     * loaded. A turn is photographed once; a picture of a page that had not been loaded since the turn ended is
     * taken again when the same page is, and never otherwise. With no page open nothing asks, so nothing is taken.
     */
    fun order(due: PageTurn?, arrived: String?, document: String?, kept: List<PageCapture>, port: Int, path: String): PageOrder? {
        due ?: return null
        val fresh = document == due.id
        val old = kept.lastOrNull { it.turn == due.id && it.port == port }
        return if (old == null || (!old.fresh && fresh && old.path == path)) PageOrder(due, fresh, due.id == arrived) else null
    }

    /** [capture] among [kept], in place of an earlier picture of the same turn and page, and what no longer has a place. */
    fun add(kept: List<PageCapture>, capture: PageCapture, limit: Int = MAX_CAPTURES): Pair<List<PageCapture>, List<PageCapture>> {
        val replaced = kept.filter { it.turn == capture.turn && it.port == capture.port }
        val all = (kept - replaced.toSet()) + capture
        val over = all.take((all.size - limit).coerceAtLeast(0))
        return all.drop(over.size) to (replaced + over)
    }

    /** The oldest of [all] that have to go for the rest to fit in [limit] bytes. The newest always stays. */
    fun <T> overflow(all: List<Pair<T, PageCapture>>, limit: Long = MAX_BYTES): List<Pair<T, PageCapture>> {
        var total = all.sumOf { it.second.bytes }
        val oldest = all.sortedBy { it.second.takenAt }
        return oldest.dropLast(1).takeWhile { (_, capture) -> (total > limit).also { if (it) total -= capture.bytes } }
    }
}

/**
 * The pictures of one execution location, under the app's own files: `<computer>/<conversation>/index.json` says what
 * is kept for a conversation and `<port>/<id>.jpg` beside it are the pictures. Folders are named by a digest, so
 * nothing a computer calls itself becomes a path. Reading and writing touch the disk: call from a thread that may.
 */
internal class PageTimelineStore(private val root: File, private val limit: Int = PageTimelines.MAX_CAPTURES, private val budget: Long = PageTimelines.MAX_BYTES) {
    private val shown = MutableStateFlow<Map<ThreadKey, List<PageCapture>>>(emptyMap())
    /** What is kept for each conversation read so far, oldest first. */
    val captures: StateFlow<Map<ThreadKey, List<PageCapture>>> get() = shown

    private fun name(text: String) = MessageDigest.getInstance("SHA-256").digest(text.toByteArray()).take(12).joinToString("") { "%02x".format(it) }
    private fun computer(id: String) = File(root, name(id))
    private fun folder(key: ThreadKey) = File(computer(key.computerId), name(key.encoded))
    fun file(key: ThreadKey, capture: PageCapture) = File(File(folder(key), capture.port.toString()), "${capture.id}.jpg")

    private fun index(folder: File): Pair<ThreadKey, List<PageCapture>>? = runCatching {
        val o = pocketJson.parseToJsonElement(File(folder, "index.json").readText()).jsonObject
        ThreadKey.decode(o.string("thread")) to o.array("captures").mapNotNull { (it as? JsonObject)?.let(PageCapture::read) }
    }.getOrNull()

    private fun write(key: ThreadKey, list: List<PageCapture>) {
        val folder = folder(key)
        if (list.isEmpty()) { folder.deleteRecursively(); return }
        folder.mkdirs()
        val next = File(folder, "index.json.new")
        next.writeText(buildJsonObject { put("thread", key.encoded); put("captures", JsonArray(list.map { it.json() })) }.toString())
        val index = File(folder, "index.json")
        if (!next.renameTo(index)) { index.delete(); next.renameTo(index) }
    }

    @Synchronized fun read(key: ThreadKey): List<PageCapture> {
        shown.value[key]?.let { return it }
        val list = index(folder(key))?.takeIf { it.first == key }?.second.orEmpty().filter { file(key, it).isFile }
        shown.value = shown.value + (key to list)
        return list
    }

    /** Keeps [picture], a JPEG, as [capture]. The picture it takes the place of and whatever is over a limit are deleted. */
    @Synchronized fun add(key: ThreadKey, capture: PageCapture, picture: ByteArray): PageCapture {
        val kept = read(key)
        var id: String
        do { id = capture.takenAt.coerceAtLeast(0).toString(36) + (0 until 4).map { "0123456789abcdefghijklmnopqrstuvwxyz".random() }.joinToString("") }
        while (kept.any { it.id == id })
        val saved = capture.copy(id = id, bytes = picture.size.toLong())
        file(key, saved).also { it.parentFile?.mkdirs() }.writeBytes(picture)
        val (list, dropped) = PageTimelines.add(kept, saved, limit)
        dropped.forEach { file(key, it).delete() }
        write(key, list)
        shown.value = shown.value + (key to list)
        trim()
        return saved
    }

    /** Holds every conversation's pictures to the budget together: the oldest go first, whichever conversation they are of. */
    private fun trim() {
        val all = root.listFiles().orEmpty().flatMap { it.listFiles().orEmpty().toList() }.mapNotNull(::index)
        val dropped = PageTimelines.overflow(all.flatMap { (key, list) -> list.map { key to it } }, budget)
        dropped.groupBy({ it.first }, { it.second }).forEach { (key, gone) ->
            gone.forEach { file(key, it).delete() }
            val list = all.first { it.first == key }.second - gone.toSet()
            write(key, list)
            if (key in shown.value) shown.value = shown.value + (key to list)
        }
    }

    /** The pictures of [computer]'s conversations go with everything else the phone kept of them. */
    @Synchronized fun forget(computer: String) {
        computer(computer).deleteRecursively()
        shown.value = shown.value.filterKeys { it.computerId != computer }
    }
}
