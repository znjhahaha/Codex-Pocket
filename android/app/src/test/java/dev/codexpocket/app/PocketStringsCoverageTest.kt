package dev.codexpocket.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Holds the English catalogue to the sources. Every string literal that holds Chinese is either translated
 * (`src/main/assets/strings/en.tsv`) or listed as not shown to anyone (`src/test/resources/strings-not-shown.txt`),
 * and every string resource has its English. A new phrase written in a screen fails here until it is given one of
 * the two: run `python scripts/android-strings.py missing en`, translate what it prints and `merge` it.
 *
 * The sources are read here the way `scripts/android-strings.py` reads them (a literal with each interpolation
 * written {0}, {1}, …; literals joined with + are one key), so the two agree on what a key is.
 */
class PocketStringsCoverageTest {
    private val main = File("src/main")
    private fun holdsChinese(text: String) = text.any { it in '\u3400'..'\u9fff' }

    private class Literal(val line: Int, val parts: List<Pair<Boolean, String>>, val start: Int, val end: Int)

    /** Every string literal of [text] from [from]; with [first], only the one that begins there. A part is words (true) or an expression. */
    private fun literals(text: String, from: Int = 0, first: Boolean = false): List<Literal> {
        val out = ArrayList<Literal>()
        var i = from
        var line = 1
        val n = text.length
        while (i < n) {
            val c = text[i]
            when {
                c == '\n' -> { line++; i++ }
                text.startsWith("//", i) -> { val j = text.indexOf('\n', i); i = if (j < 0) n else j }
                text.startsWith("/*", i) -> {
                    var depth = 1; i += 2
                    while (i < n && depth > 0) when {
                        text.startsWith("/*", i) -> { depth++; i += 2 }
                        text.startsWith("*/", i) -> { depth--; i += 2 }
                        else -> { if (text[i] == '\n') line++; i++ }
                    }
                }
                c == '\'' -> {
                    var j = i + 1
                    while (j < n && text[j] != '\'') j += if (text[j] == '\\') 2 else 1
                    i = j + 1
                }
                c == '"' -> {
                    val start = i
                    val begun = line
                    val raw = text.startsWith("\"\"\"", i)
                    i += if (raw) 3 else 1
                    val parts = ArrayList<Pair<Boolean, String>>()
                    val words = StringBuilder()
                    fun flush() { if (words.isNotEmpty()) { parts += true to words.toString(); words.setLength(0) } }
                    while (i < n) {
                        val ch = text[i]
                        if (raw && text.startsWith("\"\"\"", i)) {
                            while (text.startsWith("\"\"\"\"", i)) { words.append('"'); i++ }
                            i += 3; break
                        }
                        if (!raw && ch == '"') { i++; break }
                        if (!raw && ch == '\\') {
                            val e = text[i + 1]
                            if (e == 'u') { words.append(text.substring(i + 2, i + 6).toInt(16).toChar()); i += 6 }
                            else { words.append(when (e) { 'n' -> '\n'; 't' -> '\t'; 'r' -> '\r'; 'b' -> '\b'; else -> e }); i += 2 }
                            continue
                        }
                        if (ch == '$' && i + 1 < n && text[i + 1] == '{') {
                            var depth = 1
                            var j = i + 2
                            while (j < n && depth > 0) {
                                if (text[j] == '"') { j = literals(text, j, first = true).firstOrNull()?.end ?: (j + 1); continue }
                                if (text[j] == '{') depth++ else if (text[j] == '}') depth--
                                if (text[j] == '\n') line++
                                j++
                            }
                            flush(); parts += false to text.substring(i + 2, j - 1); i = j
                            continue
                        }
                        if (ch == '$' && i + 1 < n && (text[i + 1].isLetter() || text[i + 1] == '_')) {
                            var j = i + 1
                            while (j < n && (text[j].isLetterOrDigit() || text[j] == '_')) j++
                            flush(); parts += false to text.substring(i + 1, j); i = j
                            continue
                        }
                        if (ch == '\n') line++
                        words.append(ch); i++
                    }
                    flush()
                    out += Literal(begun, parts, start, i)
                    if (first) return out
                }
                else -> i++
            }
        }
        return out
    }

    /** Where the operand of a + that begins at [from] ends: at the next +, comma or closing bracket at its own depth. */
    private fun operandEnd(text: String, from: Int): Int {
        var depth = 0
        var i = from
        while (i < text.length) {
            val c = text[i]
            when {
                c in "([{" -> depth++
                c in ")]}" -> { if (depth == 0) return i; depth-- }
                depth == 0 && (c in "+,;" || c == '\n' || text.startsWith(" else", i) || text.startsWith(" to ", i) || text.startsWith("->", i)) -> return i
                c == '"' -> { i = literals(text, i, first = true).firstOrNull()?.end ?: (i + 1); continue }
            }
            i++
        }
        return text.length
    }

    private val joining = Regex("(?U)\\s*\\+\\s*")
    private val joinedBefore = Regex("(?U)([\\w.)\\]]+)\\s*\\+\\s*$")

    /** The keys of one source. */
    private fun keysOf(text: String): List<String> {
        val found = literals(text)
        val byStart = found.associateBy { it.start }
        val used = HashSet<Int>()
        val out = ArrayList<String>()
        for (literal in found) {
            if (literal.start in used) continue
            val chain = ArrayList(literal.parts)
            var i = literal.end
            while (true) {
                val match = joining.matchAt(text, i) ?: break
                // A + at the end of a line carries on; so does one at the start of the next.
                if (match.value.count { it == '\n' } > 1) break
                val j = i + match.value.length
                val next = byStart[j]
                if (next != null) { used += j; chain += next.parts; i = next.end }
                else {
                    val e = operandEnd(text, j)
                    if (e <= j) break
                    chain += false to text.substring(j, e).trim(); i = e
                }
            }
            joinedBefore.find(text.substring(maxOf(0, literal.start - 80), literal.start))?.let { chain.add(0, false to it.groupValues[1]) }
            val merged = ArrayList<Pair<Boolean, String>>()
            for (part in chain) {
                if (part.first && merged.lastOrNull()?.first == true) merged[merged.lastIndex] = true to merged.last().second + part.second
                else merged += part
            }
            if (merged.none { it.first && holdsChinese(it.second) }) continue
            var hole = 0
            out += merged.joinToString("") { if (it.first) it.second else "{${hole++}}" }
        }
        // A literal written inside another's interpolation is a phrase of its own.
        for (literal in found) for ((words, value) in literal.parts) if (!words && '"' in value) out += keysOf(value)
        return out
    }

    private fun unescape(value: String): String {
        val out = StringBuilder()
        var i = 0
        while (i < value.length) {
            if (value[i] == '\\' && i + 1 < value.length) { out.append(when (val e = value[i + 1]) { 'n' -> '\n'; 't' -> '\t'; else -> e }); i += 2 }
            else { out.append(value[i]); i++ }
        }
        return out.toString()
    }

    private val sourceKeys: Map<String, String> by lazy {
        val keys = LinkedHashMap<String, String>()
        File(main, "java").walkTopDown().filter { it.extension == "kt" }.sortedBy { it.path }.forEach { file ->
            // Longer than any phrase of the app's: a script or a prompt, never translated when drawn.
            keysOf(file.readText()).filter { it.length <= 600 }.forEach { keys.putIfAbsent(it, file.name) }
        }
        keys
    }
    private val english: Map<String, String> by lazy {
        File(main, "assets/strings/en.tsv").readLines().filter { it.isNotEmpty() && !it.startsWith("#") && '\t' in it }
            .associate { unescape(it.substringBefore('\t')) to unescape(it.substringAfter('\t')) }
    }
    private val notShown: Set<String> by lazy {
        File("src/test/resources/strings-not-shown.txt").readLines().filter { it.isNotEmpty() && !it.startsWith("#") }.map(::unescape).toSet()
    }

    @Test fun everyPhraseTheSourcesHoldHasItsEnglishOrIsListedAsNotShown() {
        assertTrue("The sources were read: ${sourceKeys.size} phrases", sourceKeys.size > 2000)
        val missing = sourceKeys.filterKeys { it !in english && it !in notShown }
        assertTrue("${missing.size} phrases have no English yet. Run `python scripts/android-strings.py missing en`, translate and merge. " +
            "The first few: " + missing.entries.take(12).joinToString { "${it.value}: ${it.key.take(60)}" }, missing.isEmpty())
    }

    @Test fun theCatalogueHoldsNothingTheSourcesNoLongerSay() {
        val stale = english.keys.filter { it !in sourceKeys }
        assertTrue("${stale.size} keys are no longer in the sources (`python scripts/android-strings.py stale en`): " + stale.take(12), stale.isEmpty())
        val unlisted = notShown.filter { it !in sourceKeys }
        assertTrue("${unlisted.size} phrases listed as not shown are no longer in the sources: " + unlisted.take(12).map { it.take(40) }, unlisted.isEmpty())
    }

    @Test fun aTranslationCarriesItsKeysHolesAndNoChinese() {
        val hole = Regex("""\{\d+\}""")
        for ((key, value) in english) {
            assertEquals("Holes of: $key", hole.findAll(key).map { it.value }.toSortedSet(), hole.findAll(value).map { it.value }.toSortedSet())
            assertTrue("Still Chinese: $value", !holdsChinese(value))
            assertTrue("Empty translation of: $key", value.isNotBlank())
            // The space around a fragment is the fragment's own.
            assertEquals("Leading space of: $key", key.takeWhile { it == ' ' || it == '\n' }, value.takeWhile { it == ' ' || it == '\n' })
        }
    }

    @Test fun everyStringResourceHasItsEnglishWithTheSameArguments() {
        val entry = Regex("""<string name="([^"]+)"[^>]*>(.*?)</string>""", RegexOption.DOT_MATCHES_ALL)
        fun strings(folder: String) = File(main, "res/$folder").listFiles { file -> file.extension == "xml" }.orEmpty().sortedBy { it.name }
            .flatMap { entry.findAll(it.readText()).map { match -> match.groupValues[1] to match.groupValues[2] } }.toMap()
        val base = strings("values")
        val en = strings("values-en")
        assertTrue("The resources were read: ${base.size}", base.size > 400)
        assertEquals("Strings without English", emptySet<String>(), base.keys - en.keys)
        assertEquals("English for strings that are gone", emptySet<String>(), en.keys - base.keys)
        val argument = Regex("""%\d+\$[sd]""")
        for ((name, value) in base) {
            assertEquals("Arguments of $name", argument.findAll(value).map { it.value }.sorted().toList(), argument.findAll(en.getValue(name)).map { it.value }.sorted().toList())
            assertTrue("Still Chinese: $name", !holdsChinese(en.getValue(name)))
        }
    }

    /** A count is a plural: Chinese says it one way, English says one and says many, with the same arguments. */
    @Test fun everyPluralHasItsEnglishForOneAndForMany() {
        val plural = Regex("""<plurals name="([^"]+)">(.*?)</plurals>""", RegexOption.DOT_MATCHES_ALL)
        val item = Regex("""<item quantity="([a-z]+)">(.*?)</item>""", RegexOption.DOT_MATCHES_ALL)
        fun plurals(folder: String) = File(main, "res/$folder").listFiles { file -> file.extension == "xml" }.orEmpty().sortedBy { it.name }
            .flatMap { plural.findAll(it.readText()).map { match -> match.groupValues[1] to item.findAll(match.groupValues[2]).associate { i -> i.groupValues[1] to i.groupValues[2] } } }.toMap()
        val base = plurals("values")
        val en = plurals("values-en")
        assertTrue("The plurals were read: ${base.size}", base.size >= 12)
        assertEquals(base.keys, en.keys)
        val argument = Regex("""%\d+\$[sd]""")
        for ((name, forms) in base) {
            assertEquals("Chinese says a count one way: $name", setOf("other"), forms.keys)
            assertEquals("English says one and many: $name", setOf("one", "other"), en.getValue(name).keys)
            for ((quantity, value) in en.getValue(name)) {
                assertEquals("Arguments of $name ($quantity)", argument.findAll(forms.getValue("other")).map { it.value }.sorted().toList(), argument.findAll(value).map { it.value }.sorted().toList())
                assertTrue("Still Chinese: $name", !holdsChinese(value))
            }
        }
    }
}
