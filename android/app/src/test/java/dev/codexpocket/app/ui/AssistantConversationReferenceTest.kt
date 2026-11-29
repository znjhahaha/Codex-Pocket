package dev.codexpocket.app.ui

import android.graphics.Color
import dev.codexpocket.app.data.*
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
class AssistantConversationReferenceTest {
    private val id = "01a1c7fb-7bda-7a71-a782-a020229c9573"
    private val url = "codex://threads/$id"
    private fun renderer() = MarkdownRenderCache(RuntimeEnvironment.getApplication(), Color.BLACK, Color.BLUE, Color.GRAY)

    @Test fun standaloneReferenceBecomesOneCardWithoutAnEmptyBubble() = runBlocking {
        val result = renderer().render("reply", "[真实标题]($url)\n\n[真实标题]($url)", true)
        assertEquals(listOf(AssistantConversationLink(id, "真实标题")), result.references)
        assertEquals("", result.spans.toString())
        assertTrue(result.parts.isEmpty())
    }

    @Test fun inlineReferenceKeepsReadableProseAndCodeExamplesRemainCode() = runBlocking {
        val result = renderer().render("reply", "我读了[任务]($url)，正在处理连接。\n\n`$url`\n\n```text\n$url\n```\n\n![图]($url)\n\n[网页](https://example.invalid)", true)
        assertEquals(1, result.references.size)
        assertTrue(result.spans.toString().startsWith("我读了任务，正在处理连接。"))
        assertEquals(listOf("$url\n"), result.code)
        assertEquals(listOf(url), result.images)
        assertEquals(listOf("https://example.invalid"), result.spans.getSpans(0, result.spans.length, MarkdownLinkMetadata::class.java).map { it.destination })
    }

    @Test fun normalMarkdownAndAssistantRenderingKeepSeparateCacheEntries() = runBlocking {
        val renderer = renderer()
        val source = "[标题]($url)"
        assertEquals(1, renderer.render("same", source, true).references.size)
        assertTrue(renderer.render("same", source).references.isEmpty())
        assertEquals("标题", renderer.render("same", source).spans.toString())
        assertTrue(renderer.render("partial", "[标题](codex://threads/01a1", true).references.isEmpty())
    }

    @Test fun projectMetadataCannotLeakAcrossComputerOrProfile() {
        val chat = ChatEntity(ThreadKey("pc", "store", id), "runtime", "cli", "标题", "", "D:/codex2", 0, "idle", false)
        val link = AssistantConversationLink(id, "标题")
        assertEquals(chat, assistantReferenceChat(link, chat.key, "pc", listOf(chat)))
        assertNull(assistantReferenceChat(link, chat.key.copy(configStoreId = "other"), "pc", listOf(chat)))
        assertNull(assistantReferenceChat(link, chat.key, "other-pc", listOf(chat)))
        assertNull(assistantReferenceChat(link, null, "pc", listOf(chat, chat.copy(key = chat.key.copy(configStoreId = "other")))))
    }

    @Test fun oldUnnamedReferencesDoNotExposeOpaqueIdsAsTitles() {
        assertEquals("未命名对话", assistantReferenceTitle(AssistantConversationLink(id, id), ""))
        assertEquals("已命名", assistantReferenceTitle(AssistantConversationLink(id, id), "已命名"))
        assertEquals("用户给的标题", assistantReferenceTitle(AssistantConversationLink(id, "用户给的标题"), null))
    }

    @Test fun scopedNativeTitleWinsOverModelActionLabelsAndStaleTitles() {
        assertEquals("未命名对话", assistantReferenceTitle(AssistantConversationLink(id, "打开原对话：未命名对话"), ""))
        assertEquals("连接修复", assistantReferenceTitle(AssistantConversationLink(id, "打开原对话：连接修复"), "连接修复"))
        assertEquals("新标题", assistantReferenceTitle(AssistantConversationLink(id, "旧标题"), "新标题"))
    }

    @Test fun navigationOnlyParagraphMovesIntoCardWithoutRepeatingItsLabel() = runBlocking {
        val result = renderer().render("old-reply", "刚读完，它在更新报告。\n\n原对话入口：[$id]($url)", true)
        assertEquals("刚读完，它在更新报告。", result.spans.toString())
        assertEquals(1, result.references.size)
    }
}
