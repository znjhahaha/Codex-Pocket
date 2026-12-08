package dev.codexpocket.app.ui

import android.graphics.Color
import android.text.Spanned
import android.text.style.ReplacementSpan
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MarkdownMathTest {
    private fun renderer() = MarkdownRenderCache(RuntimeEnvironment.getApplication(), Color.BLACK, Color.BLUE, Color.GRAY)
    private fun formulas(text: Spanned) = text.getSpans(0, text.length, ReplacementSpan::class.java)

    @Test fun nativeEngineLaysOutFormulaWithoutNetwork() {
        ru.noties.jlatexmath.JLatexMathAndroid.init(RuntimeEnvironment.getApplication())
        val drawable = ru.noties.jlatexmath.JLatexMathDrawable.builder("\\frac{1}{2}").textSize(16f).build()
        assertTrue(drawable.intrinsicWidth > 0)
        assertTrue(drawable.intrinsicHeight > 16)
    }

    @Test fun optionalRowSpacingIsNotDrawnAsMathematicalText() = runBlocking {
        val cache = renderer()
        val latex = """\begin{cases}F(i-1,j),&j<w_i,\\[2mm]\max\{F(i-1,j),F(i-1,j-w_i)+v_i\},&j\ge w_i.\end{cases}"""
        val source = "\\[$latex\\]"
        val spaced = cache.render("row-space", source)
        val plain = cache.render("row-plain", "\\[${latex.replace("[2mm]", "")}\\]")
        assertEquals(source, spaced.source)
        assertEquals(latex, spaced.spans.mathSpans().single().latex)
        assertEquals("Unsupported row spacing must not add visible [2mm] glyphs", plain.spans.mathSpans().single().naturalWidth, spaced.spans.mathSpans().single().naturalWidth)
        assertEquals("""a\\[0,1]""", nativeMathLatex("""a\\[0,1]"""))
        assertEquals("""a\\b""", nativeMathLatex("""a\\*[.5em]b"""))
        val expected = latex.replace("[2mm]", "").replace("""\begin{cases}""", """\left\{\begin{array}{l@{\quad}l}""").replace("""\end{cases}""", """\end{array}\right.""")
        val explicit = cache.render("row-explicit", "\\[$expected\\]")
        assertEquals("Values and conditions must retain their normal column gap", explicit.spans.mathSpans().single().naturalWidth, spaced.spans.mathSpans().single().naturalWidth)
    }

    @Test fun matricesCasesGreekAndDisplayDollarsRenderAndDoNotLoseFollowingText() = runBlocking {
        val cache = renderer()
        for (latex in listOf("""\begin{pmatrix}a&b\\c&d\end{pmatrix}""", """\begin{cases}x^2&x>0\\0&x\leq0\end{cases}""",
            """\alpha+\beta\leq\infty""", """\int_0^1 x\,dx""", """\frac{1}{2}""", """\text{容量}=5""", "α+β=γ")) {
            val result = cache.render(latex, "${'$'}${'$'}\n$latex\n${'$'}${'$'}\n\n后文")
            assertEquals(latex, 1, result.spans.mathSpans().size)
            assertTrue(result.spans.toString().endsWith("后文"))
        }
        val sameLine = cache.render("after", """\[x^2\] 后文""")
        assertEquals(1, sameLine.spans.mathSpans().size)
        assertTrue(sameLine.spans.toString().endsWith("后文"))
        val fenced = cache.render("fenced-math", "```math\nx^2\n```\n\n```latex\nx^2\n```")
        assertEquals(1, fenced.spans.mathSpans().size)
        assertEquals(listOf("x^2\n"), fenced.code)
    }

    @Test fun commonFormulaGlyphsAreVisibleInNativeCanvas() = runBlocking {
        val cache = renderer()
        val text = cache.render("glyph-sheet", """\[\frac{-b\pm\sqrt{b^2-4ac}}{2a}\]

\[\int_0^1 x^2\,dx=\frac{1}{3}\]

\[\begin{pmatrix}a&b\\c&d\end{pmatrix}\]

\[f(x)=\begin{cases}x^2&x>0\\[2mm]0&x\leq0\end{cases}\]

\[\alpha+\beta=\gamma\quad α+β=γ\]

\[\text{容量}=5\quad\text{最优值}=38\]
""").spans
        assertEquals(6, text.mathSpans().size)
        val paint = android.text.TextPaint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { textSize = 42f; color = Color.BLACK }
        val layout = android.text.StaticLayout.Builder.obtain(text.fitMath(840), 0, text.length, paint, 840).setIncludePad(false).build()
        val image = android.graphics.Bitmap.createBitmap(900, layout.height + 60, android.graphics.Bitmap.Config.ARGB_8888)
        val canvas = android.graphics.Canvas(image); canvas.drawColor(Color.WHITE); canvas.translate(30f, 30f); layout.draw(canvas)
        java.io.File("build/reports/math/native-glyphs.png").also { it.parentFile!!.mkdirs() }.outputStream().use { image.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
        image.recycle()
    }

    @Test fun screenshotAlignedAndBoxedEquationsAreTypeset() = runBlocking {
        val source = """最后一个状态：

\[
\begin{aligned}
F(4,5)&=\max\{F(3,5),F(3,3)+16\}\\
&=\max\{33,22+16\}\\
&=38.
\end{aligned}
\]

因此最终答案为：

\[\boxed{x^*=(1,1,0,1),\quad W=5,\quad V=38}\]
"""
        val result = renderer().render("screenshot", source)
        assertEquals(source, result.source)
        assertEquals("Both equations must be rendered, not escaped as Markdown", 2, formulas(result.spans).size)
        assertEquals(2, result.parts.sumOf { it.spans?.let(::formulas)?.size ?: 0 })
        result.parts.filter { it.math }.forEach { assertFalse("A standalone formula must not reserve trailing empty lines", it.spans!!.endsWith('\n')) }
    }

    @Test fun inlineDelimitersWorkInsideListsQuotesAndTableCells() = runBlocking {
        val result = renderer().render("inline", """行内 \(x_i^2\) 与 ${'$'}\frac{1}{2}${'$'}。

- 选取 \(F(4,5)>F(3,5)\)

> 根号 ${'$'}\sqrt{x}${'$'}

| 变量 | 结果 |
|---|---|
| \(x_i\) | ${'$'}\sum_{i=1}^n i${'$'} |
""")
        assertEquals(4, result.parts.filter { it.table == null }.sumOf { it.spans?.let(::formulas)?.size ?: 0 })
        assertEquals(2, result.parts.single { it.table != null }.table!!.rows.sumOf { row -> row.sumOf { formulas(it).size } })
    }

    @Test fun dollarsCodeAndOrdinaryMarkdownKeepTheirMeaning() = runBlocking {
        val source = """价格 ${'$'}5 和 ${'$'}10；转义 \${'$'}x\${'$'}；`\(raw\)`，**加粗** [链接](https://example.org/a?q=${'$'}x${'$'})。

```latex
\[\frac{1}{2}\]
```

    ${'$'}${'$'}not math${'$'}${'$'}
"""
        val result = renderer().render("literal", source)
        assertEquals(0, formulas(result.spans).filterNot { it is MarkdownLinkBadgeSpan || it is InlineCodeEdgeSpan }.size)
        assertEquals(listOf("\\[\\frac{1}{2}\\]\n", "${'$'}${'$'}not math${'$'}${'$'}\n"), result.code)
        assertTrue(result.spans.toString().contains("价格 ${'$'}5 和 ${'$'}10"))
        assertTrue(result.spans.toString().contains("\\(raw\\)"))
        assertEquals(1, result.spans.getSpans(0, result.spans.length, io.noties.markwon.core.spans.StrongEmphasisSpan::class.java).size)
    }

    @Test fun streamingCompletionReplacesOnlyItsOwnRevision() = runBlocking {
        val cache = renderer()
        val before = cache.render("stream", """开始 \(\frac{1}{""")
        assertTrue(before.spans.toString().contains("frac"))
        val other = cache.render("other", "unchanged")
        val complete = cache.render("stream", """开始 \(\frac{1}{2}\)""")
        assertEquals(1, formulas(complete.spans).size)
        assertSame(complete, cache.render("stream", complete.source))
        assertSame(other, cache.render("other", "unchanged"))
        val broken = cache.render("invalid", """\(\unknownPocketCommand{a}\) 后文""")
        assertTrue(broken.spans.toString().contains("unknownPocketCommand"))
        assertTrue(broken.spans.toString().contains("后文"))
    }
}
