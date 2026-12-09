package dev.codexpocket.app.data

import org.junit.Assert.*
import org.junit.Test

class CodeCommentsTest {
    private fun line(title: String, file: String = "D:/codex2/source/Result.kt") =
        """::code-comment{title="$title" body="观察到 {旧值}。" file="$file" start=389 end=396 priority=2}"""

    @Test fun copyingAnAnswerKeepsTheDesktopCommentAsReadableTextInPlace() {
        val source = """先说明。

::code-comment{title="[P2] 评审交接使用了当前页面" body="旧截图被标成另一页。\n检查 \"path\" 和 {desktop}。" file="D:/codex2/android/PreviewScreen.kt" start=389 end=396 priority=2}

再给结果。"""
        val copy = AnswerDirectives.parse(source).text
        assertFalse(copy, "::code-comment" in copy)
        assertEquals("先说明。\n\n[P2] 评审交接使用了当前页面\nD:/codex2/android/PreviewScreen.kt:389–396\n旧截图被标成另一页。\n检查 \"path\" 和 {desktop}。\n\n再给结果。", copy)
    }

    @Test fun firstAndLaterGroupsStayInTheirOriginalOrder() {
        val source = line("[P2] 第一个") + "\n\n" + line("[P2] 第二个") + "\n\n**中间正文**\n\n" + line("第三个") + "\n\n尾部。"
        val parts = AnswerDirectives.parse(source).commentParts!!
        assertEquals(listOf("第一个", "第二个"), (parts[0] as CodeCommentPart.Group).comments.map { it.title })
        assertEquals("**中间正文**", (parts[1] as CodeCommentPart.Prose).text.trim())
        assertEquals("第三个", (parts[2] as CodeCommentPart.Group).comments.single().title)
        assertEquals("尾部。", (parts[3] as CodeCommentPart.Prose).text.trim())
    }

    @Test fun markdownCodeExamplesAndQuotedExamplesStayLiteral() {
        val example = line("代码示例")
        val backtick = 96.toChar().toString()
        val fence = backtick.repeat(3)
        val source = listOf(
            "行内 " + backtick + example + backtick,
            "多行 " + backtick.repeat(2) + "\n" + example + "\n" + backtick.repeat(2),
            fence + "text\n" + example + "\n" + fence,
            "~~~text\n" + example + "\n~~~",
            "    $example",
            "> 引用\n$example",
        ).joinToString("\n\n")
        assertNull(CodeComments.split(source))
        assertEquals(source, AnswerDirectives.parse(source).text)
        val parts = CodeComments.split(source + "\n\n" + line("真的评论"))!!
        assertEquals(source, (parts.first() as CodeCommentPart.Prose).text.trimEnd())
        assertEquals("真的评论", (parts.last() as CodeCommentPart.Group).comments.single().title)
    }

    @Test fun backslashesInWindowsPathsAreNotTextEscapesAndSameNamesUseTheirParents() {
        val raw = """D:\test\notes\Result.kt"""
        val escaped = """D:\\src\\notes\\Result.kt"""
        val source = line("[P2] 测试路径", raw) + "\r\n" + line("[P2] 源码路径", escaped)
        val comments = (CodeComments.split(source)!!.single() as CodeCommentPart.Group).comments
        assertEquals(listOf(raw, """D:\src\notes\Result.kt"""), comments.map { it.file })
        assertEquals(listOf("test/notes/Result.kt", "src/notes/Result.kt"), CodeComments.fileLabels(comments))
        assertEquals(listOf("Result.kt"), CodeComments.fileLabels(comments.take(1)))
    }

    @Test fun malformedOrIncompleteStreamNeverEatsProseOrLaterValidComments() {
        val partial = """::code-comment{title="还未结束" body="带 {括号} 的字面 ::codex-file-citation{path=\"example\"}"""
        val invalid = line("非法行号").replace("end=396", "end=1")
        val unchanged = "开头\n\n$partial\n独立正文\n\n$invalid"
        assertEquals(unchanged, AnswerDirectives.parse(unchanged).text)
        val parsed = AnswerDirectives.parse(unchanged + "\n\n" + line("完整评论"))
        assertTrue(parsed.text.startsWith(unchanged))
        assertEquals("完整评论", (parsed.commentParts!!.last() as CodeCommentPart.Group).comments.single().title)
        assertNull(CodeComments.split(line("后面还有文字") + " 不应删除的正文"))
    }

    @Test fun quotedAttributesCanContainAnotherDirectiveWithoutCreatingAGroup() {
        val inner = line("只是正文里的示例")
        val literal = inner.replace("\\", "\\\\").replace("\"", "\\\"")
        val source = """::code-comment{body="字面示例：\n$literal" file="src/Test.kt" title="[P3] 正文"}"""
        val comment = (CodeComments.split(source)!!.single() as CodeCommentPart.Group).comments.single()
        assertEquals(3, comment.priority)
        assertEquals("正文", comment.title)
        assertEquals("字面示例：\n$inner", comment.body)
        assertNull(comment.lines)
    }
}
