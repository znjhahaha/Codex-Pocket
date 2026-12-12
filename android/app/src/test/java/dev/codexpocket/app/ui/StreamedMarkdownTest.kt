package dev.codexpocket.app.ui

import android.graphics.Color
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** A reply being written is rendered again and again: what did not change must be the very same object, so its view is left alone. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
class StreamedMarkdownTest {
    private fun renderer() = MarkdownRenderCache(RuntimeEnvironment.getApplication(), Color.BLACK, Color.BLUE, Color.GRAY)

    // Prose is one part until something that is drawn by itself (a code block, a heading, a table, a formula) cuts it.
    private val fence = "\n\n```\ncode\n```\n\n"

    @Test fun thePartsBeforeTheOneBeingWrittenKeepTheirObjects() = runBlocking {
        val renderer = renderer()
        val first = renderer.render("m", "Opening with `code` and a [link](https://example.org)." + fence + "Second para")
        val second = renderer.render("m", first.source + "graph, finished." + fence + "Third")
        val third = renderer.render("m", second.source + " goes on")
        assertEquals(listOf(3, 5, 5), listOf(first, second, third).map { it.parts.size })
        assertSame(first.parts[0], second.parts[0])
        assertNotSame("it was still being written", first.parts[2], second.parts[2])
        assertSame(second.parts[0], third.parts[0])
        assertSame(second.parts[2], third.parts[2])
        assertNotSame("the last part is always rendered afresh", second.parts[4], third.parts[4])
        assertEquals("Third goes on", third.parts[4].spans.toString().trim())
    }

    @Test fun textThatIsNotAContinuationAndPartsThatChangedUnderTheSameWordsAreRenderedAfresh() = runBlocking {
        val renderer = renderer()
        val first = renderer.render("m", "Same words" + fence + "tail")
        // Rewritten, not continued: nothing is carried over.
        val rewritten = renderer.render("m", "Same words" + fence + "other tail")
        assertNotSame(first.parts[0], rewritten.parts[0])
        // The same characters under different marks are a different part; under the same marks they are the same.
        assertFalse(sameMarkdownPart(renderer.render("a", "**bold** x" + fence + "t").parts[0], renderer.render("b", "bold x" + fence + "t").parts[0]))
        assertTrue(sameMarkdownPart(renderer.render("k", "see `example`" + fence + "more").parts[0], renderer.render("c", "see `example`" + fence + "zzz").parts[0]))
        assertFalse(sameMarkdownPart(renderer.render("d", "[a](https://one.example)" + fence + "t").parts[0],
            renderer.render("e", "[a](https://two.example)" + fence + "t").parts[0]))
        // A formula stands on a placeholder: a part holding one is never taken to be the one before, not even itself.
        val formula = renderer.render("f", "Area ${'$'}x^2${'$'} here" + fence + "t").parts[0]
        if (formula.spans!!.mathSpans().isNotEmpty()) assertFalse(sameMarkdownPart(formula, formula))
        // Code is compared as what it is.
        assertFalse(sameMarkdownPart(first.parts[1], first.parts[1]))
        assertEquals(first.parts[1], rewritten.parts[1])
    }
}
