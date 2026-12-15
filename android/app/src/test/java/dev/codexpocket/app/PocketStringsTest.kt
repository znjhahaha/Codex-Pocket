package dev.codexpocket.app

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Before
import org.junit.Test
import java.io.File

/** How text is put into another language: whole, by a key with holes, phrase by phrase, or not at all. */
class PocketStringsTest {
    private fun en(text: String) = PocketStrings.translate(text, "en")

    @Before fun aSmallCatalogue() = PocketStrings.load("en", sequenceOf(
        "# a comment, and a row without a tab", "ignored",
        "已连接\tConnected", "失败\tFailed", "运行\tRun", "高\tHigh", "继续\tContinue",
        "{0} 个会话运行中\t{0} conversations running", "{0} 个等待你确认\t{0} waiting for you",
        "思考强度 · {0}\tReasoning effort · {0}", "提问：{0}\tQuestion: {0}", "已{0}\t{0} done", "{0} 条\t{0} items",
        "下次 {0} · {1}\tNext {0} · {1}", "{0} 分钟前\t{0} min ago", "第 {0} 页，共 {1} 页\tPage {0} of {1}",
        " · 还有 {0} 条\t · {0} more", "两行\\n文字\tTwo lines\\nof text", "已保存到 {0} 的 {1}\t{1} saved to {0}",
        "正在连接电脑，已保留现有内容\tConnecting to the computer. What you have was kept"))
    @After fun theRealCatalogueAgain() { PocketStrings.load("en", null); PocketLanguage.choose(PocketLanguage.System) }

    @Test fun aPhraseIsReadWholeAndItsEscapesAreItsOwn() {
        assertEquals("Connected", en("已连接"))
        assertEquals("Two lines\nof text", en("两行\n文字"))
        assertEquals(" · 3 more", en(" · 还有 3 条"))
    }

    @Test fun whatHoldsNoChineseOrIsNotTheAppsIsLeftExactlyAsItIs() {
        for (text in listOf("", "Codex Pocket", "main · 3 files", "帮我看看这个报错", "已经做完了，继续下一步", "D:\\项目\\src")) assertSame(text, en(text))
        // Longer than any phrase of the app's: a reply or a document.
        val long = "已连接".repeat(300)
        assertSame(long, en(long))
    }

    @Test fun aKeyWithHolesTakesWhatFillsThemAndPutsItWhereTheTranslationWantsIt() {
        assertEquals("2 conversations running", en("2 个会话运行中"))
        assertEquals("Page 3 of 12", en("第 3 页，共 12 页"))
        assertEquals("report.md saved to Downloads", en("已保存到 Downloads 的 report.md"))
        // What filled a hole is translated in its turn, a key inside a key.
        assertEquals("Reasoning effort · High", en("思考强度 · 高"))
        assertEquals("Next 5 min ago · Run", en("下次 5 分钟前 · 运行"))
    }

    @Test fun aKeyThatSaysLittleFitsOnlyWhatIsTheAppsOwn() {
        assertEquals("Run done", en("已运行"))
        assertEquals("12 items", en("12 条"))
        // Someone's own sentence that happens to begin or end the same way is not taken apart.
        assertSame("已经做完了", en("已经做完了").also { assertEquals("已经做完了", it) })
        assertEquals("买了三条", en("买了三条"))
        // A label takes anything after its colon: a question is asked in the asker's own words.
        assertEquals("Question: 这个为什么会失败", en("提问：这个为什么会失败"))
    }

    @Test fun phrasesTheAppJoinedAreReadOneByOneAndAStrangerAmongThemStays() {
        assertEquals("Connected · 2 conversations running · 1 waiting for you", en("已连接 · 2 个会话运行中 · 1 个等待你确认"))
        assertEquals("Failed · 帮我看看这个报错", en("失败 · 帮我看看这个报错"))
        assertEquals("Connected\n我的电脑", en("已连接\n我的电脑"))
        // Nothing of it is the app's: not a character changes.
        assertEquals("我的项目 · 帮我看看", en("我的项目 · 帮我看看"))
    }

    @Test fun aCountIsSaidAsOneOrAsManyByTheHoleBeforeIt() {
        PocketStrings.load("en", sequenceOf("{0} 个文件\t{0} [file|files]", "已编辑 {0} 个文件，{1} 条评论\tEdited {0} [file|files], {1} [comment|comments]",
            "还有 {0} 个\t[One|Some] more: {0}", "方括号 {0}\t[x] {0} [ ]"))
        assertEquals("1 file", en("1 个文件"))
        assertEquals("2 files", en("2 个文件"))
        assertEquals("0 files", en("0 个文件"))
        assertEquals("1,001 files", en("1,001 个文件"))
        assertEquals("Edited 1 file, 3 comments", en("已编辑 1 个文件，3 条评论"))
        assertEquals("Edited 12 files, 1 comment", en("已编辑 12 个文件，1 条评论"))
        // With no hole before it, the count is the first after it.
        assertEquals("One more: 1", en("还有 1 个"))
        assertEquals("Some more: 4", en("还有 4 个"))
        // Brackets that offer no choice are only brackets.
        assertEquals("[x] 7 [ ]", en("方括号 7"))
    }

    @Test fun whatTheAppPutTogetherIsReadPhraseByPhraseOnlyWhereEveryRunOfChineseIsItsOwn() {
        PocketStrings.load("en", sequenceOf("缓存读\tCache read", "输入\tInput", "未知\tUnknown", "CLI 连接\tCLI connection", "发送时间：\tSent at: ",
            "未读\tUnread", "运行中\tRunning", "录音\tRecording", "项目\tProject", "高\tHigh", "{0} 个会话运行中\t{0} [conversation|conversations] running",
            "检查用的模型：{0}\tModel used for checking: {0}"))
        // A label beside its value, and a list in Chinese punctuation: the marks are put into the language too.
        assertEquals("Cache read 322.4M", en("缓存读 322.4M"))
        assertEquals("Cache read 322.4M, Input 49.7M", en("缓存读 322.4M，输入 49.7M"))
        assertEquals("Recording 0:21", en("录音 0:21"))
        assertEquals("Unread, Running", en("未读，运行中"))
        assertEquals("CLI connection: Unknown · cli-96a466c3", en("CLI 连接：未知 · cli-96a466c3"))
        assertEquals("Sent at: Dec 9, 2026 4:02 PM", en("发送时间：Dec 9, 2026 4:02 PM"))
        assertEquals("86.74, Unknown, 71.72", en("86.74, 未知, 71.72"))
        // A stretch of a list may be a key with holes, and what fills a hole may be an assembly.
        assertEquals("Ran 3 commands, 1 conversation running", en("Ran 3 commands, 1 个会话运行中"))
        assertEquals("Model used for checking: gpt-6.2-sol, High", en("检查用的模型：gpt-6.2-sol，高"))
        // One run that is someone's own, and not a character changes.
        for (text in listOf("未读，帮我看看", "录音的时候 0:21", "高高 322", "D:" + "\\" + "项目" + "\\" + "src", "项目/src", "src-项目 3", "我的项目 3")) assertSame(text, en(text))
    }

    @Test fun aKeyThatHoldsTheJointOrBeginsWithAMarkIsReadWhereItStandsAmongOtherPhrases() {
        PocketStrings.load("en", sequenceOf("正在刷新 · 上次更新\tRefreshing · last updated", " · 手动保存\t · saved by hand", "个人偏好\tPersonal preferences",
            "{0} 条未完成 · {1} 项待办\t{0} unfinished · {1} [to-do|to-dos]", "：电脑上线后执行\t: runs once the computer is online", "润色\tPolish", "已连接\tConnected"))
        assertEquals("Refreshing · last updated · 11-10 00:00", en("正在刷新 · 上次更新 · 11-10 00:00"))
        assertEquals("Personal preferences · saved by hand", en("个人偏好 · 手动保存"))
        assertEquals("Connected · 3 unfinished · 1 to-do", en("已连接 · 3 条未完成 · 1 项待办"))
        assertEquals("Polish: runs once the computer is online", en("润色：电脑上线后执行"))
        // Someone's own phrase after the joint is not the key that begins with it.
        assertEquals("Connected · 手动保存的草稿", en("已连接 · 手动保存的草稿"))
    }

    @Test fun theLanguageChosenDecidesAndChineseIsNeverTouched() {
        assertEquals("until a configuration says otherwise the system is taken to speak the app's own language", PocketLanguage.Chinese, PocketLanguage.tag)
        assertSame("已连接", tr("已连接").also { assertEquals("已连接", it) })
        PocketLanguage.choose(PocketLanguage.English)
        assertEquals("Connected", tr("已连接"))
        assertEquals(null, tr(null as String?))
        assertEquals("Connected", tr("已连接" as String?))
        PocketLanguage.choose(PocketLanguage.Chinese)
        assertEquals("已连接", tr("已连接"))
        PocketLanguage.choose(PocketLanguage.System)
        assertEquals("已连接", tr("已连接"))
    }

    @Test fun theShippedCatalogueReadsTheWayTheAppSpeaks() {
        PocketStrings.load("en", File("src/main/assets/strings/en.tsv").readLines().asSequence())
        assertEquals("Connected · 2 conversations running · 1 waiting for you", en("已连接 · 2 个会话运行中 · 1 个等待你确认"))
        assertEquals("Idea #7 is due", en("灵感 #7 到时间了"))
        assertEquals("A to-do is due · Idea #7", en("待办到时间了 · 灵感 #7"))
        assertEquals("Show more · 28 more", en("显示更多 · 还有 28 条"))
        assertEquals("Reasoning effort · High", en("思考强度 · 高"))
        assertEquals("Question: 为什么失败", en("提问：为什么失败"))
        assertEquals("Language", en("语言 · Language"))
        assertEquals("Phone session established · 1 runtime", en("手机业务会话已建立 · 1 个运行时"))
        assertEquals("Phone session established · 2 runtimes", en("手机业务会话已建立 · 2 个运行时"))
        assertEquals("Token breakdown: Cache read 322.4M, Input 49.7M, Cache write 4.6M, Output 1.3M", en("令牌构成：缓存读 322.4M，输入 49.7M，缓存写 4.6M，输出 1.3M"))
        assertEquals("CLI connection: Unknown · cli-96a466c3", en("CLI 连接：未知 · cli-96a466c3"))
        assertEquals("Sent at: Dec 9, 2026 4:02 PM", en("发送时间：Dec 9, 2026 4:02 PM"))
        assertEquals("Show more, 28 more conversations in AI", en("显示更多，AI还有 28 个会话"))
        assertEquals("40.1M token · 268 calls", en("40.1M token · 268 次"))
        assertEquals("Personal preferences · saved by hand", en("个人偏好 · 手动保存"))
        assertEquals("Refreshing · last updated · 11-10 00:00", en("正在刷新 · 上次更新 · 11-10 00:00"))
        assertEquals("Polish: runs once the computer is online", en("润色：电脑上线后执行"))
        assertEquals("Hooke, Dewey and 2 more subagents working", en("Hooke, Dewey和另外2个子智能体正在工作"))
        assertEquals("Hooke and 1 more subagent working", en("Hooke和另外1个子智能体正在工作"))
        // Each language is named in its own words wherever it is shown.
        assertEquals("简体中文", en("简体中文"))
        // A conversation's own words stay, even beside the app's.
        assertEquals("Failed · 继续清理缓存和工作树", en("失败 · 继续清理缓存和工作树"))
        assertEquals("帮我看看这个报错", en("帮我看看这个报错"))
    }
}
