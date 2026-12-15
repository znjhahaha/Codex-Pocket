package dev.codexpocket.app

import android.content.Context
import android.content.ContextWrapper
import android.content.res.AssetManager
import android.content.res.Configuration
import android.content.res.Resources
import androidx.compose.runtime.mutableStateOf
import java.util.Locale

/**
 * The language the app speaks.
 *
 * The app's own language is Chinese, and its words are written where they are used: in the Kotlin sources and, for
 * the oldest of them, in `res/values/strings.xml`. Another language is a catalogue keyed by those words
 * (`assets/strings/<tag>.tsv`, kept by `scripts/android-strings.py`) and a `values-<tag>` folder for the resources.
 * Nothing is rewritten to be shown in another language: text is translated where it is drawn ([tr], which the kit's
 * `PText` and every label of a control call), so a word with no translation yet is simply shown as it was written.
 * The words the computer's helper sends to be shown (permission presets, the assistant's activity) are Chinese too,
 * and have a catalogue of their own beside it (`assets/strings/<tag>.helper.tsv`).
 *
 * The choice is the system's language, Chinese or English. Following the system, Chinese is shown where the system
 * speaks Chinese and English everywhere else. It is read while composing, drawing and describing (snapshot state),
 * so changing it redraws what is on screen without the activity starting again.
 */
object PocketLanguage {
    const val System = "system"
    const val Chinese = "zh"
    const val English = "en"
    val choices = listOf(System, Chinese, English)

    private val chosen = mutableStateOf(System)
    private val system = mutableStateOf(Chinese)
    private var settings: android.content.SharedPreferences? = null

    /** What was chosen: [System], [Chinese] or [English]. */
    val choice: String get() = chosen.value
    /** What is shown: [Chinese] or [English]. */
    val tag: String get() = if (chosen.value == System) system.value else chosen.value

    /**
     * Reads the saved choice and where the catalogues are. Called as the application is given its context, before
     * anything of it is shown: its activities, its services and the application itself are then given resources in
     * the language chosen ([localized]), so a plain `getString` anywhere answers in it.
     */
    fun start(base: Context) {
        settings = base.getSharedPreferences("settings", Context.MODE_PRIVATE)
        PocketStrings.assets = base.assets
        chosen.value = settings?.getString("language", System)?.takeIf { it in choices } ?: System
        follow(base.resources.configuration)
    }

    fun choose(value: String) {
        require(value in choices)
        settings?.edit()?.putString("language", value)?.apply()
        chosen.value = value
    }

    /** The system's own language, as a configuration has it. (Tests run as a phone that speaks Chinese: `robolectric.properties`.) */
    fun follow(configuration: Configuration) {
        system.value = if (configuration.locales.get(0)?.language == Locale.CHINESE.language) Chinese else English
    }

    /**
     * [context] answering `getString` in the language shown. It is [context] itself where its resources are in that
     * language already, and otherwise the same context (services, the activity and everything else of it) with only
     * its resources exchanged.
     */
    fun localized(context: Context): Context {
        // The language alone, no region: the resources have none for either, and a region changes nothing but how
        // the override is matched (under Robolectric zh-CN over an English system is matched back to English).
        val locale = if (tag == Chinese) Locale.CHINESE else Locale.ENGLISH
        val current = context.resources.configuration
        if (current.locales.get(0)?.language == locale.language) return context
        val configuration = Configuration(current).apply { setLocale(locale) }
        return LocalizedContext(context, context.createConfigurationContext(configuration).resources)
    }
}

private class LocalizedContext(base: Context, private val localized: Resources) : ContextWrapper(base) {
    override fun getResources(): Resources = localized
    override fun getAssets(): AssetManager = localized.assets
}

/**
 * [text] in the language shown. Chinese is returned as it is; so is anything that holds no Chinese, and anything the
 * catalogue does not know. Safe from any thread; where it is read while composing or drawing, a change of language
 * redoes the reading.
 */
fun tr(text: String): String =
    if (PocketLanguage.tag != PocketLanguage.Chinese) PocketStrings.translate(text, PocketLanguage.tag)
    else text.also { if (PocketStrings.probing) PocketStrings.probe(it) }
/** A mark the app joins its own phrases with ("，", "、", "；", "：") as the language shown writes it. */
fun trMark(mark: String): String = if (PocketLanguage.tag == PocketLanguage.Chinese) mark else when (mark) {
    "，", "、" -> ", "
    "；" -> "; "
    "：" -> ": "
    else -> mark
}
/** [tr] for a label that may be absent. */
@JvmName("trOrNull")
fun tr(text: String?): String? = text?.let { tr(it) }

/**
 * The catalogues. A key is Chinese as the sources have it, with each interpolation written {0}, {1}, …; its value is
 * how it reads in the catalogue's language, with the same holes. Text is matched whole, then against the keys with
 * holes (what filled a hole is translated in its turn), then phrase by phrase where the app joined phrases itself
 * (with " · " or a line break), and last as an assembly: the app's phrases standing beside values, or listed in
 * Chinese punctuation, where every run of Chinese is one of them. What matches nothing is left exactly as it was: a
 * conversation's own words are not the app's, and are never translated in part.
 *
 * A translation that counts says both forms, "{0} [file|files]": the first is read where the hole before it (or,
 * with none before it, the first after it) was filled with 1.
 */
internal object PocketStrings {
    private class Template(val key: String, val pattern: Regex, val anchor: String, val weight: Int, val open: Boolean, val text: String)
    /** [starting] is the whole phrases by their first character, longest first: what an assembly is searched for. */
    private class Catalogue(val exact: Map<String, String>, val templates: List<Template>, val starting: Map<Char, List<String>>)

    /** Where the catalogues are read from. Given anew (another application, under test), what was read is read again. */
    @Volatile internal var assets: AssetManager? = null
        set(value) {
            field = value
            synchronized(catalogues) { catalogues.clear() }
            synchronized(remembered) { remembered.clear() }
        }
    private val catalogues = HashMap<String, Catalogue?>()
    private val remembered = object : LinkedHashMap<String, String>(256, .75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, String>?): Boolean = size > 2048
    }
    private val hole = Regex("""\{(\d+)\}""")
    private val counted = Regex("""\[([^\[\]|]*)\|([^\[\]|]*)]""")
    /** Longer than any phrase of the app's: a document or a reply, which is someone's own writing. */
    private const val LongestPhrase = 600
    /** Longer than anything the app puts together from a label and its value. */
    private const val LongestAssembly = 240

    private fun chinese(c: Char) = c in '\u3400'..'\u9fff'
    /**
     * Set POCKET_STRINGS_PROBE to a file and run the unit tests: every text a test showed that the English catalogue
     * cannot read whole is written there, with as much of it as was read. This finds what the coverage test cannot
     * see, text put together while the app runs ("缓存读 322.4M"). What is listed is the app's to translate or
     * someone's own words in a fixture; telling them apart is the reader's part.
     */
    private val probeFile: java.io.File? = runCatching { System.getenv("POCKET_STRINGS_PROBE") }.getOrNull()?.takeIf { it.isNotBlank() }?.let { java.io.File(it) }
    internal val probing: Boolean = probeFile != null
    private val probed = HashSet<String>()
    internal fun probe(text: String) {
        if (text.length > LongestPhrase || !holdsChinese(text)) return
        synchronized(probed) { if (!probed.add(text)) return }
        val read = runCatching { translate(text, PocketLanguage.English) }.getOrDefault(text)
        if (!holdsChinese(read)) return
        fun flat(value: String) = value.replace("\n", "\\n").replace("\t", "\\t")
        synchronized(probed) { runCatching { probeFile?.appendText(flat(text) + "\t" + flat(read) + "\n") } }
    }

    fun holdsChinese(text: String): Boolean {
        for (c in text) if (chinese(c)) return true
        return false
    }

    fun translate(text: String, tag: String): String {
        if (text.length > LongestPhrase || !holdsChinese(text)) return text
        val catalogue = catalogue(tag) ?: return text
        catalogue.exact[text]?.let { return it }
        synchronized(remembered) { remembered[tag + '\u0000' + text]?.let { return it } }
        val result = said(text, catalogue, 0) ?: text
        synchronized(remembered) { remembered[tag + '\u0000' + text] = result }
        return result
    }

    /** A catalogue given directly, for tests and tools. Null forgets it, and it is read from the assets again. */
    fun load(tag: String, rows: Sequence<String>?) = synchronized(catalogues) {
        if (rows == null) catalogues.remove(tag) else catalogues[tag] = read(rows)
        synchronized(remembered) { remembered.clear() }
    }

    /** Every key of a catalogue, for the test that holds the catalogue to the sources. */
    fun keys(tag: String): Map<String, String> = catalogue(tag)?.let { c -> c.exact + c.templates.associate { it.key to it.text } }.orEmpty()

    private fun catalogue(tag: String): Catalogue? = synchronized(catalogues) {
        if (!catalogues.containsKey(tag)) catalogues[tag] = runCatching {
            // The app's own words, and with them the words the computer's helper sends to be shown.
            val rows = listOf("strings/$tag.tsv", "strings/$tag.helper.tsv").flatMap { name ->
                runCatching { assets?.open(name)?.bufferedReader(Charsets.UTF_8)?.use { it.readLines() } }.getOrNull().orEmpty()
            }
            if (rows.isEmpty()) null else read(rows.asSequence())
        }.getOrNull()
        catalogues[tag]
    }

    private fun read(rows: Sequence<String>): Catalogue {
        val exact = HashMap<String, String>()
        val templates = ArrayList<Template>()
        for (row in rows) {
            if (row.isEmpty() || row.startsWith("#")) continue
            val tab = row.indexOf('\t')
            if (tab <= 0) continue
            val key = unescape(row.substring(0, tab))
            val value = unescape(row.substring(tab + 1))
            if (!hole.containsMatchIn(key)) { exact[key] = value; continue }
            // The words between the holes, word for word; a hole is whatever stands between them.
            val words = hole.split(key)
            val pattern = buildString {
                append('^')
                words.forEachIndexed { index, word -> if (index > 0) append("(.+?)"); append(Regex.escape(word)) }
                append('$')
            }
            val said = words.joinToString("")
            // A key that says little in its own words ("已{0}", "{0} 条") would fit a great many sentences that are not
            // the app's. It is taken to fit only where what fills its holes is the app's own too. A key that is
            // plainly a label (it carries a colon, a number sign or quotation marks) or says a good deal takes anything.
            val open = said.any { it in LabelMarks } || said.count { it in '\u3400'..'\u9fff' } >= 4
            templates += Template(key, Regex(pattern, RegexOption.DOT_MATCHES_ALL), words.maxByOrNull { it.length }.orEmpty(), said.length, open, value)
        }
        // The key that says most in its own words is tried first.
        templates.sortByDescending { it.weight }
        return Catalogue(exact, templates, exact.keys.groupBy { it[0] }.mapValues { (_, keys) -> keys.sortedByDescending { it.length } })
    }

    private fun unescape(value: String): String {
        if ('\\' !in value) return value
        val out = StringBuilder(value.length)
        var index = 0
        while (index < value.length) {
            val c = value[index]
            if (c == '\\' && index + 1 < value.length) {
                out.append(when (val next = value[index + 1]) { 'n' -> '\n'; 't' -> '\t'; else -> next })
                index += 2
            } else { out.append(c); index++ }
        }
        return out.toString()
    }

    private fun said(text: String, catalogue: Catalogue, depth: Int): String? =
        whole(text, catalogue, depth) ?: phrases(text, catalogue, depth) ?: assembly(text, catalogue, depth)

    /**
     * [value] with its holes filled, and each "[one|other]" read by the count in the hole before it. The count is
     * the last word of what filled the hole: a hole at the head of a key takes everything said before the number too.
     */
    private fun fill(value: String, filled: List<String>): String {
        val read = if ('[' !in value) value else counted.replace(value) { choice ->
            val count = hole.findAll(value.substring(0, choice.range.first)).lastOrNull() ?: hole.find(value, choice.range.last)
            val one = count?.let { filled.getOrNull(it.groupValues[1].toInt()) }?.trim()?.substringAfterLast(' ') == "1"
            if (one) choice.groupValues[1] else choice.groupValues[2]
        }
        return hole.replace(read) { filled.getOrNull(it.groupValues[1].toInt()) ?: it.value }
    }

    private fun whole(text: String, catalogue: Catalogue, depth: Int): String? {
        catalogue.exact[text]?.let { return it }
        if (depth > 3) return null
        templates@ for (template in catalogue.templates) {
            if (!text.contains(template.anchor)) continue
            val match = template.pattern.matchEntire(text) ?: continue
            val filled = ArrayList<String>(match.groupValues.size)
            for (part in match.groupValues.drop(1)) {
                if (!holdsChinese(part)) { filled += part; continue }
                // What filled a hole: translated if it is the app's own. A key that takes anything keeps the rest as
                // it is; one that says little fits only a hole filled with one phrase that is wholly the app's.
                val read = if (!template.open && Joints.any { it in part }) null else said(part, catalogue, depth + 1)
                filled += when {
                    template.open -> read ?: part
                    read == null || holdsChinese(read) -> continue@templates
                    else -> read
                }
            }
            return fill(template.text, filled)
        }
        return null
    }

    private fun phrases(text: String, catalogue: Catalogue, depth: Int): String? {
        if (depth > 3) return null
        for (joint in Joints) {
            if (!text.contains(joint)) continue
            val parts = text.split(joint)
            val out = ArrayList<String>(parts.size)
            var known = false
            var index = 0
            while (index < parts.size) {
                // A key may hold the joint itself ("正在刷新 · 上次更新"): the longest run of phrases that is one key
                // is read as one. (All of them together were tried before this was asked.)
                var taken = 0
                for (length in minOf(3, parts.size - index, parts.size - 1) downTo 2) {
                    val run = parts.subList(index, index + length).joinToString(joint)
                    if (!holdsChinese(run)) continue
                    val read = whole(run.trim(), catalogue, depth + 1)?.takeIf { !holdsChinese(it) } ?: continue
                    out += run.replace(run.trim(), read); taken = length; known = true
                    break
                }
                if (taken == 0) {
                    val phrase = parts[index]
                    taken = 1
                    if (!holdsChinese(phrase)) out += phrase else {
                        val core = phrase.trim()
                        // … or begin with it (" · 手动保存"): written so where it is added to what stands before it.
                        val read = said(core, catalogue, depth + 1)
                            ?: if (index == 0) null else whole(joint + core, catalogue, depth + 1)?.takeIf { !holdsChinese(it) }?.removePrefix(joint)?.trimStart()
                        if (read == null) out += phrase else { known = true; out += phrase.replace(core, read) }
                    }
                }
                index += taken
            }
            if (known) return out.joinToString(joint)
        }
        return null
    }

    /**
     * What the app put together in a way no key describes: its phrases listed in Chinese punctuation
     * ("未读，运行中"), a label beside its value ("缓存读 322.4M", "发送时间：" and a date). It is read only where every
     * run of Chinese in it is a phrase of the app's standing by itself, and the punctuation between is then put into
     * the language too. One run that is someone's own, and not a character changes: a sentence of theirs that
     * happens to hold one of the app's words is not taken apart.
     */
    private fun assembly(text: String, catalogue: Catalogue, depth: Int): String? {
        if (depth > 3 || text.length > LongestAssembly) return null
        val out = StringBuilder(text.length + 16)
        var from = 0
        var known = false
        for (index in 0..text.length) {
            val mark = if (index == text.length) "" else ListMarks[text[index]] ?: continue
            val stretch = text.substring(from, index)
            if (!holdsChinese(stretch)) out.append(stretch) else {
                val core = stretch.trim()
                // The text as a whole was tried before this was asked; a stretch of it was not.
                val read = (if (from > 0 || index < text.length) whole(core, catalogue, depth + 1) else null) ?: labelled(core, catalogue) ?: return null
                if (holdsChinese(read)) return null
                out.append(stretch.replace(core, read)); known = true
            }
            // The space after a mark is the mark's own, unless what follows brings one or nothing follows.
            out.append(if (index + 1 >= text.length || text[index + 1] == ' ') mark.trimEnd() else mark)
            from = index + 1
        }
        return if (known) out.toString() else null
    }

    /** A stretch that is the app's phrases beside values holding no Chinese ("CLI 连接：1.0.8"), or null. */
    private fun labelled(text: String, catalogue: Catalogue): String? {
        val out = StringBuilder(text.length + 16)
        var index = 0
        var known = false
        while (index < text.length) {
            val c = text[index]
            val key = catalogue.starting[c]?.firstOrNull { text.startsWith(it, index) && apart(text, index, index + it.length) }
            when {
                key != null -> { out.append(catalogue.exact.getValue(key)); index += key.length; known = true }
                chinese(c) -> return null
                else -> { out.append(LabelMarksRead[c] ?: c.toString()); index++ }
            }
        }
        return if (known) out.toString().replace("  ", " ") else null
    }

    /**
     * Whether text[from, to) stands by itself: it begins the stretch, follows a space or a mark or begins with one
     * itself ("：电脑上线后执行"), and ends it, is followed by one or ends in one itself (a label with its colon). A word
     * inside a path or a name does not.
     */
    private fun apart(text: String, from: Int, to: Int): Boolean =
        (from == 0 || text[from - 1] in Gaps || text[from] in Gaps) && (to == text.length || text[to] in Gaps || text[to - 1] in Gaps)

    private val Joints = listOf("\n", " · ")
    private const val LabelMarks = "：:#「」“”"
    private const val Gaps = " \u00a0：:（）()，、；。,;·\n"
    // The Chinese marks are put into the language; a comma or semicolon already in it only parts the stretches.
    private val ListMarks = mapOf('，' to ", ", '、' to ", ", '；' to "; ", '。' to ". ", ',' to ",", ';' to ";")
    private val LabelMarksRead = mapOf('：' to ": ", '（' to " (", '）' to ")")
}
