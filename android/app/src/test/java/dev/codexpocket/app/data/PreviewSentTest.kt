package dev.codexpocket.app.data

import org.junit.Assert.*
import org.junit.Test

/** A hand-over from a preview, read back out of the message that carried it: the page, the reader's words, and the rest. */
class PreviewSentTest {
    private val pins = listOf(
        PreviewPin(1, "body > button.checkout", "button", "去结算", 16, 311, 120, 31, source = "src/Cart.tsx:42", component = "CheckoutButton",
            styles = "font-size 13px; color rgb(255, 255, 255)", note = "Make this button full width.\nOnly edit style.css"),
        PreviewPin(2, "div.banner", "div", "今日满 200 减 20", 0, 75, 588, 44, note = ""))
    private val issues = listOf(
        PreviewIssue(4, PreviewIssue.Category.Interaction, PreviewIssue.Severity.High, "结算按钮点按区域偏矮", "「去结算」只有 31px 高。", "body > button.checkout"),
        PreviewIssue(9, PreviewIssue.Category.Visual, PreviewIssue.Severity.Low, "页脚文字太淡"))

    @Test fun pinsAreReadBackAsTheReadersWordsWithWhatCodexWasGivenBehindThem() {
        val text = PreviewReport.annotations(5190, "/cart?tab=1", 411, 668, desktop = false, pins = pins, shots = listOf(listOf(1)))
        val sent = PreviewSent.of(text)!!
        assertEquals(PreviewSent.Kind.Pins, sent.kind)
        assertEquals("localhost:5190/cart?tab=1", sent.address)
        assertEquals("/cart?tab=1", sent.path)
        assertEquals(5190, sent.port)
        assertEquals("手机视口 411×668", sent.viewport)
        assertEquals("标了 2 处", sent.count)
        assertEquals(listOf("①" to "Make this button full width. Only edit style.css", "②" to "（看这里）"), sent.entries.map { it.mark to it.text })
        assertEquals(listOf("元素：`body > button.checkout`，文字“去结算”", "源码：CheckoutButton · src/Cart.tsx:42", "位置：x 16, y 311，宽 120，高 31",
            "样式：font-size 13px; color rgb(255, 255, 255)"), sent.entries[0].details)
        assertTrue(sent.before.isEmpty() && sent.after.isEmpty())
        // Without a picture, and as wide as a desk, it is the same hand-over.
        val wide = PreviewSent.of(PreviewReport.annotations(3000, "", 1280, 2840, desktop = true, pins = pins.take(1), shots = emptyList()))!!
        assertEquals("localhost:3000/" to "桌面视口 1280×2840", wide.address to wide.viewport)
        assertEquals(1, wide.entries.size)
        // Marks screens apart go with a picture each, and a box round several things is a mark like any other.
        val region = PreviewPin(3, "#grid", "div", "Alpha / Beta", 12, 246, 188, 60, note = "这一排太挤", region = true, count = 2, parts = listOf("#c1", "#c2"))
        val apart = PreviewSent.of(PreviewReport.annotations(5190, "/", 411, 668, desktop = false, pins = pins + region, shots = listOf(listOf(1, 2), listOf(3))))!!
        assertEquals("标了 3 处", apart.count)
        assertEquals("③" to "这一排太挤", apart.entries[2].mark to apart.entries[2].text)
        assertEquals(listOf("区域：`#grid`，文字“Alpha / Beta”", "框选了其中 2 个元素：`#c1`、`#c2`", "位置：x 12, y 246，宽 188，高 60"), apart.entries[2].details)
    }

    @Test fun whatTheReaderWroteAroundItInTheDraftStaysWhereItWas() {
        val body = PreviewReport.annotations(5190, "/", 411, 668, desktop = false, pins = pins.take(1), shots = listOf(listOf(1)))
        val text = "先看这个 \$pdf 再改：\n\n$body\n\n改完告诉我。\n谢谢"
        val sent = PreviewSent.of(text)!!
        assertEquals("先看这个 \$pdf 再改：", sent.before)
        assertEquals("改完告诉我。\n谢谢", sent.after)
        assertEquals(text.indexOf("改完告诉我"), sent.afterStart)
        assertEquals(1, sent.entries.size)
        assertEquals(4, sent.entries[0].details.size)
    }

    @Test fun issuesTheReaderAgreedWithAndWhatThePageReportedAreReadBackToo() {
        val review = PreviewSent.of(PreviewReview.request(5190, "/", 411, 370, desktop = false, issues = issues, pictured = true))!!
        assertEquals(PreviewSent.Kind.Review, review.kind)
        assertEquals("认同 Codex 找到的 2 条", review.count)
        assertEquals(listOf("1." to "结算按钮点按区域偏矮", "2." to "页脚文字太淡"), review.entries.map { it.mark to it.text })
        assertEquals(listOf("类别：交互", "「去结算」只有 31px 高。", "元素：`body > button.checkout`"), review.entries[0].details)
        assertEquals(listOf("类别：视觉"), review.entries[1].details)
        // What Codex read in the project goes under the issue like the rest, behind the link.
        val read = PreviewSent.of(PreviewReview.request(5190, "/", 411, 370, false, listOf(issues[0].copy(fix = "把 .checkout 的 padding 改成 12px 16px", file = "demo/style.css", line = 11)), true))!!
        assertEquals(listOf("类别：交互", "「去结算」只有 31px 高。", "建议：把 .checkout 的 padding 改成 12px 16px", "元素：`body > button.checkout`", "源码：`demo/style.css:11`"), read.entries.single().details)
        val logs = (1..33).map { PreviewLog(if (it % 2 == 0) PreviewLog.Kind.Error else PreviewLog.Kind.Request, "problem $it", "/app.js:$it") }
        val problems = PreviewSent.of(PreviewReport.problems(5173, "/cart", logs) + "\n\n先修第一个")!!
        assertEquals(PreviewSent.Kind.Problems, problems.kind)
        assertEquals("页面报告的 30 个问题" to "", problems.count to problems.viewport)
        assertEquals("报错" to "problem 4（/app.js:4）", problems.entries.first().let { it.mark to it.text })
        assertEquals("先修第一个", problems.after)
    }

    @Test fun wordsThatOnlyLookLikeAHandOverArePlainText() {
        val body = PreviewReport.annotations(5190, "/", 411, 668, desktop = false, pins = pins.take(1), shots = listOf(listOf(1)))
        for (text in listOf("", "打开 localhost:5190/ 看看", body.substringBefore('\n'), "他说：" + body, body.replace("\n\n①", "，\n\n①"),
            "我在预览 localhost:99999/（手机视口 1×1）上标了 1 处：\n\n① x", body.lines().first() + "\n\n没有编号的一行"))
            assertNull(text, PreviewSent.of(text))
    }
}
