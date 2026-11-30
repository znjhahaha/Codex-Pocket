package dev.codexpocket.app.data

import java.time.DayOfWeek
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.ZoneId
import java.time.temporal.TemporalAdjusters

/** What a file kept with a note is, told by its name: it decides how the note shows it. */
enum class StashAttachmentKind {
    Image, Audio, File;
    companion object {
        private val images = setOf("png", "jpg", "jpeg", "webp", "gif")
        private val audio = setOf("m4a", "aac", "mp3", "wav", "ogg", "amr", "3gp", "opus", "flac")
        fun of(path: String): StashAttachmentKind = when (path.substringAfterLast('.', "").lowercase()) {
            in images -> Image
            in audio -> Audio
            else -> File
        }
    }
}

/** A picture, a recording or a document a note keeps, as its Markdown names it. */
data class StashAttachment(val label: String, val path: String, val kind: StashAttachmentKind)

/**
 * A note as the editor lays it out: stretches of words, and between them the things that stand on a line of their own.
 * [start] and [end] are offsets in the body and never include the line break that ends the block.
 */
sealed interface StashBlock { val start: Int; val end: Int }

/** Lines of words. A [virtual] one is not in the body yet: it is the room to write before a leading or after a trailing attachment. */
data class StashWords(override val start: Int, override val end: Int, val virtual: Boolean = false) : StashBlock

/** A picture, a recording or a document on a line of its own. */
data class StashPlaced(override val start: Int, override val end: Int, val attachment: StashAttachment) : StashBlock

private val placedPicture = Regex("""^\s*!\[([^\]\n]*)]\((\d{1,9}/[A-Za-z0-9._-]{1,80})\)\s*$""")
private val placedFile = Regex("""^\s*\[([^\]\n]*)]\((\d{1,9}/[A-Za-z0-9._-]{1,80})\)\s*$""")

/** Everything a note keeps, in the order it is written. */
fun StashText.attachments(body: String): List<StashAttachment> {
    val pictures = imagePattern.findAll(body).map { it.range.first to StashAttachment(it.value.substringAfter('[').substringBefore(']'), it.groupValues[1], StashAttachmentKind.Image) }
    val files = filePattern.findAll(body).map { it.range.first to StashAttachment(it.groupValues[1], it.groupValues[2], StashAttachmentKind.of(it.groupValues[2])) }
    return (pictures + files).sortedBy { it.first }.map { it.second }.toList()
}

/** The body cut into what the editor shows. There is always somewhere to write: at the very start and after the last attachment. */
fun StashText.blocks(body: String): List<StashBlock> {
    val blocks = ArrayList<StashBlock>()
    var offset = 0
    var fenced = false
    var words: Int? = null
    var wordsEnd = 0
    fun close() { words?.let { blocks += StashWords(it, wordsEnd) }; words = null }
    body.split('\n').forEach { line ->
        val end = offset + line.length
        val fence = fence(line)
        val placed = if (fenced || fence) null else placedPicture.find(line)?.let { StashAttachment(it.groupValues[1], it.groupValues[2], StashAttachmentKind.Image) }
            ?: placedFile.find(line)?.let { StashAttachment(it.groupValues[1], it.groupValues[2], StashAttachmentKind.of(it.groupValues[2])) }
        if (fence) fenced = !fenced
        if (placed != null) { close(); blocks += StashPlaced(offset, end, placed) }
        else { if (words == null) words = offset; wordsEnd = end }
        offset = end + 1
    }
    close()
    if (blocks.first() is StashPlaced) blocks.add(0, StashWords(0, 0, virtual = true))
    if (blocks.last() is StashPlaced) blocks += StashWords(body.length, body.length, virtual = true)
    return blocks
}

/** The body with the words of [block] replaced by [text], and where those words now begin. */
fun StashText.replaceWords(body: String, block: StashWords, text: String): Pair<String, Int> = when {
    !block.virtual -> body.replaceRange(block.start, block.end, text) to block.start
    text.isEmpty() -> body to block.start
    block.start == 0 -> "$text\n$body" to 0
    else -> "$body\n$text" to body.length + 1
}

/** The body without the attachment standing at [block], line and all. */
fun StashText.withoutBlock(body: String, block: StashPlaced): String = when {
    block.end < body.length -> body.removeRange(block.start, block.end + 1)
    block.start > 0 -> body.removeRange(block.start - 1, block.end)
    else -> ""
}

/** The note as plain words for another app: a title, to-dos as boxes, no paths. */
fun StashText.plain(note: StashNote): String {
    val lines = note.body.split('\n').mapNotNull { line ->
        val task = taskPattern.find(line)
        when {
            task != null -> due(task.groupValues[3]).first.takeIf(String::isNotEmpty)?.let { task.groupValues[1].takeWhile(Char::isWhitespace) + (if (task.groupValues[2] == " ") "☐ " else "☑ ") + it }
            placedPicture.matches(line) -> null
            else -> filePattern.replace(imagePattern.replace(line, "")) { it.groupValues[1] }
        }
    }
    return (listOfNotNull(note.title.takeIf(String::isNotBlank)) + lines).joinToString("\n").trim()
}

/** Something to be brought up at a time: a to-do of a note, or (with [line] null) the note itself. */
data class StashReminder(val note: Int, val line: Int?, val text: String, val at: Long) {
    /** Stays the same while the reminder does, so it is shown once however often the notes are read. */
    val key get() = "$note:${line ?: "note"}:${text.hashCode()}:$at"
}

object StashRemind {
    /** Every reminder of what is still open: to-dos not yet done in notes not yet finished, and those notes themselves. */
    fun all(notes: List<StashNote>, zone: ZoneId = ZoneId.systemDefault()): List<StashReminder> = notes.filter { it.status != StashStatus.Done }.flatMap { note ->
        val own = note.remind?.let { StashReminder(note.id, null, note.displayTitle, it) }
        val tasks = StashText.tasks(note.body).filter { !it.done && it.due != null }
            .map { task -> StashReminder(note.id, task.line, task.text, task.due!!.atZone(zone).toInstant().toEpochMilli()) }
        listOfNotNull(own) + tasks
    }.sortedBy { it.at }

    /** One way of saying when: what to call it, and the time it means. */
    data class Choice(val label: String, val at: LocalDateTime)

    /** The times most reminders are set for, said the way they would be said aloud; only ones still ahead. */
    fun choices(now: LocalDateTime): List<Choice> {
        val today = now.toLocalDate()
        val evening = today.atTime(20, 0)
        val monday = today.with(TemporalAdjusters.next(DayOfWeek.MONDAY)).atTime(9, 0)
        return listOfNotNull(
            Choice("1 小时后", now.plusHours(1).withSecond(0).withNano(0)),
            Choice("今晚 20:00", evening).takeIf { now.isBefore(evening.minusMinutes(30)) },
            Choice("明天 9:00", today.plusDays(1).atTime(9, 0)),
            Choice("后天 9:00", today.plusDays(2).atTime(9, 0)),
            Choice("下周一 9:00", monday).takeIf { monday.toLocalDate() > today.plusDays(2) },
        )
    }

    /** The day a reminder falls on, named from [today]: 今天, 明天, 后天, then the weekday within a week, else the date. */
    fun day(day: LocalDate, today: LocalDate): String {
        val ahead = java.time.temporal.ChronoUnit.DAYS.between(today, day)
        return when {
            ahead == 0L -> "今天"
            ahead == 1L -> "明天"
            ahead == 2L -> "后天"
            ahead == -1L -> "昨天"
            ahead in 3..6 -> "周" + "一二三四五六日"[day.dayOfWeek.value - 1]
            day.year == today.year -> "${day.monthValue}月${day.dayOfMonth}日"
            else -> "${day.year}年${day.monthValue}月${day.dayOfMonth}日"
        }
    }

    /** A reminder's time as it is read on a card: `明天 9:00`. */
    fun label(at: LocalDateTime, now: LocalDateTime): String = day(at.toLocalDate(), now.toLocalDate()) + " " + time(at.toLocalTime())

    fun time(time: LocalTime): String = "%d:%02d".format(time.hour, time.minute)

    fun local(at: Long, zone: ZoneId = ZoneId.systemDefault()): LocalDateTime = java.time.Instant.ofEpochMilli(at).atZone(zone).toLocalDateTime()
}

/**
 * What an answer on a reminder does to its note. "完成" ticks the to-do (or finishes the note); "一小时后" moves the
 * time on. The to-do is found by its words, since its line may have moved since the reminder was set.
 */
fun StashRemind.settle(note: StashNote, line: Int?, text: String, later: Boolean, now: Long, zone: ZoneId = ZoneId.systemDefault()): StashNote {
    val again = now + 60L * 60 * 1000
    if (line == null) return if (later) note.copy(remind = again) else note.copy(status = StashStatus.Done, remind = null)
    val tasks = StashText.tasks(note.body).filter { !it.done }
    val task = tasks.firstOrNull { it.line == line && it.text == text } ?: tasks.firstOrNull { it.text == text } ?: return note
    return if (later) note.copy(body = StashText.remind(note.body, task.line, local(again, zone).withSecond(0).withNano(0))) else note.withTaskToggled(task.line)
}
