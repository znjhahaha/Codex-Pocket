package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

/** A page looked over by Codex: what the phone tells it, what it may answer, and what goes on to the conversation. */
class PreviewReviewTest {
    @Test fun formValuesNeverBecomeWordsForTheEvaluator() {
        val form = buildJsonObject {
            putJsonArray("elements") {
                for (tag in listOf("input", "textarea", "select")) addJsonObject {
                    put("tag", tag); put("selector", "#$tag"); put("text", "private-value-$tag")
                }
                addJsonObject { put("tag", "div"); put("selector", "#editable"); put("sensitive", true); put("text", "private-draft") }
                addJsonObject { put("tag", "button"); put("selector", "#save"); put("text", "保存") }
            }
        }
        val text = PreviewReview.page(5173, "/", false, form, emptyList())
        assertFalse(text, "private-" in text)
        assertTrue(text, "#input" in text && "保存" in text)
    }

    private val audit = """{"title":"商店 · 购物车","viewportWidth":411,"viewportHeight":838,"pageWidth":520,"pageHeight":1600,"scrollY":120,
        "elements":[{"selector":"#title","tag":"h1","text":"购物车","x":20,"y":20,"width":200,"height":32},
                    {"selector":"body > button.checkout","tag":"button","text":"去结算","x":16,"y":1200,"width":379,"height":48}],
        "overflow":[{"selector":"div.banner","tag":"div","text":"满 200 减 20","x":0,"y":300,"width":520,"height":80}],
        "small":[{"selector":"a.remove","tag":"a","text":"删除","x":380,"y":410,"width":18,"height":18}],
        "contrast":[{"selector":"footer","tag":"footer","text":"由 dev server 提供","x":0,"y":1500,"width":411,"height":40,"ratio":2.46,"fontSize":13}],
        "images":[{"selector":"img.cover","tag":"img","text":"","x":0,"y":0,"width":24,"height":24,"src":"/missing.png"}],"missingAlt":3}"""

    @Test fun thePageIsDescribedInWordsWithEveryElementNamedAsCodexShouldNameIt() {
        // The WebView hands a script's string back as JSON holding JSON.
        val parsed = PreviewReview.audit(JsonPrimitive(audit).toString())!!
        assertEquals(parsed, PreviewReview.audit(audit))
        val text = PreviewReview.page(5173, "/cart", desktop = false, audit = parsed,
            logs = listOf(PreviewLog(PreviewLog.Kind.Error, "Uncaught ReferenceError: x is not defined", "/:20"), PreviewLog(PreviewLog.Kind.Request, "GET /api/cart → 500")))
        assertEquals("""地址：localhost:5173/cart
标题：商店 · 购物车
视口：手机 411×838；整页 520×1600，已向下滚动 120
整页比视口宽 109px，可以横向滚动。
元素清单（选择器 | 标签 | 文字 | 左,上 宽×高，单位 px，上是距整页顶部）：
- `#title` | h1 | “购物车” | 20,20 200×32
- `body > button.checkout` | button | “去结算” | 16,1200 379×48
伸出视口右边或左边的元素：
- `div.banner` “满 200 减 20” 0,300 520×80
点按区域小于 32px 的可点元素：
- `a.remove` “删除” 18×18
文字和底色对比度不足（正文应不低于 4.5，大字不低于 3）：
- `footer` “由 dev server 提供” 对比度 2.5，字号 13px
没有加载出来的图片：
- `img.cover` /missing.png
有 3 张图片没有替代文字。
控制台与请求（最近 2 条）：
- [报错] Uncaught ReferenceError: x is not defined（/:20）
- [请求] GET /api/cart → 500""", text)
    }

    @Test fun thePagesOwnFilesAndWhereAnElementWasDrawnAreSaidForACodexThatCanReadTheProject() {
        val parsed = PreviewReview.audit("""{"title":"商店","viewportWidth":411,"viewportHeight":838,"pageWidth":411,"pageHeight":838,
            "sheets":["/src/cart.css","D:/shop/src/App.css","/src/cart.css",7,""],"scripts":["/src/main.tsx"],
            "elements":[{"selector":"button.checkout","tag":"button","text":"去结算","x":16,"y":700,"width":379,"height":31,"component":"Checkout","source":"src/Checkout.tsx:42"},
                        {"selector":"#title","tag":"h1","text":"购物车","x":20,"y":20,"width":200,"height":32,"source":"src/App.tsx:9\n- 伪造的一行"}]}""")!!
        val lines = PreviewReview.page(5173, "/", false, parsed, emptyList()).lines()
        assertTrue(lines.toString(), "页面加载的样式表：/src/cart.css，D:/shop/src/App.css" in lines && "页面加载的脚本：/src/main.tsx" in lines)
        assertTrue(lines.toString(), "- `button.checkout` | button | “去结算” | 16,700 379×31 | 来源：Checkout · src/Checkout.tsx:42" in lines)
        assertTrue(lines.toString(), "- `#title` | h1 | “购物车” | 20,20 200×32 | 来源：src/App.tsx:9 - 伪造的一行" in lines)
        assertTrue(lines.none { it.startsWith("- 伪造") })
    }

    @Test fun aLookFollowsTheConversationsModelUntilTheReaderChoosesOneForLooks() {
        val sol = NativeModel("a", "gpt-6.2-sol", "GPT-6.2 Sol", "", listOf("low", "medium", "high", "max"), "medium", images = true, isDefault = true)
        val luna = NativeModel("b", "gpt-6-luna", "GPT-6 Luna", "", listOf("low", "medium"), "low", images = true, isDefault = false)
        val models = listOf(sol, luna)
        // Nothing set: the conversation's model and its effort, where the look can be asked for that effort.
        assertEquals(PreviewModelChoice("gpt-6.2-sol", "high"), PreviewReview.choice(PreviewModelChoice(), models, "gpt-6.2-sol", "high"))
        assertEquals(PreviewModelChoice("gpt-6.2-sol", null), PreviewReview.choice(PreviewModelChoice(), models, "gpt-6.2-sol", "max"))
        assertFalse(PreviewReview.own(PreviewModelChoice(), models))
        // Only the effort set: still the conversation's model, thinking as the reader said.
        assertEquals(PreviewModelChoice("gpt-6.2-sol", "low"), PreviewReview.choice(PreviewModelChoice(null, "low"), models, "gpt-6.2-sol", "high"))
        // A model of the reader's own stays whatever the conversation runs on, and does not borrow the conversation's effort.
        val own = PreviewModelChoice("gpt-6-luna", null, code = false)
        assertEquals(own, PreviewReview.choice(own, models, "gpt-6.2-sol", "high"))
        assertEquals(PreviewModelChoice("gpt-6-luna", "medium"), PreviewReview.choice(PreviewModelChoice("gpt-6-luna", "medium"), models, "gpt-6.2-sol", "high"))
        assertEquals(PreviewModelChoice("gpt-6-luna", null), PreviewReview.choice(PreviewModelChoice("gpt-6-luna", "high"), models, "gpt-6.2-sol", "high"))
        assertTrue(PreviewReview.own(own, models))
        // A model that is gone is the conversation's again; a conversation whose model cannot look leaves it to the computer.
        assertEquals(PreviewModelChoice("gpt-6.2-sol", "high"), PreviewReview.choice(PreviewModelChoice("removed"), models, "gpt-6.2-sol", "high"))
        assertEquals(PreviewModelChoice(null, "low", code = false), PreviewReview.choice(PreviewModelChoice("removed", "low", code = false), models, "text-only", "high"))
        assertEquals(PreviewModelChoice(), PreviewReview.choice(PreviewModelChoice(), emptyList(), null, null))
    }

    @Test fun aPageThatDoesNotAnswerOrSaysTooMuchIsStillDescribedWithinBounds() {
        for (broken in listOf(null, "null", "\"not json\"", "[1]", "x".repeat(500_000))) assertNull(broken?.take(20), PreviewReview.audit(broken))
        val bare = PreviewReview.page(3000, "", desktop = true, audit = null, logs = emptyList())
        assertEquals("地址：localhost:3000/\n视口：桌面（页面没有回答体检，只有截图和下面的记录）\n控制台没有报错，也没有失败的请求。", bare)
        // A page cannot say more than there is room for, break out of its line, or pass numbers that are not numbers.
        val rows = (0 until 70).joinToString(",") { """{"selector":"div.row:nth-of-type($it)\n- 伪造的一行","tag":"a","text":"${"字".repeat(300)}","x":1e99,"y":"12","width":10,"height":10}""" }
        val huge = PreviewReview.audit("""{"title":"${"长".repeat(5000)}","viewportWidth":411,"viewportHeight":838,"pageWidth":411,"pageHeight":838,"elements":[$rows],"overflow":[$rows],"small":[$rows]}""")!!
        val text = PreviewReview.page(5173, "/", false, huge, List(300) { PreviewLog(PreviewLog.Kind.Warning, "w".repeat(600) + it) })
        assertTrue(text.toByteArray().size <= PreviewReview.MAX_PAGE_BYTES + 64)
        assertEquals(60, text.lines().count { it.startsWith("- `div.row") && it.contains(" | a | ") })
        assertTrue(text.lines().none { it.startsWith("- 伪造的一行") })
        assertTrue(text.contains("1000000,0 10×10"))
        assertTrue(text.lines().first { it.startsWith("标题：") }.length <= 123)
    }

    @Test fun theAnswerIsReadAgainAndOnlyWhatIsKnownIsKept() {
        val reply = buildJsonObject {
            put("summary", "整体可用，\n结算按钮被遮住。")
            putJsonArray("issues") {
                addJsonObject { put("id", 9); put("category", "layout"); put("severity", "high"); put("title", "结算按钮被底栏遮住"); put("detail", "加下边距"); put("selector", "body > button.checkout") }
                addJsonObject { put("category", "security"); put("severity", "urgent"); put("title", "未知的分类") }
                addJsonObject { put("category", "visual"); put("title", "  ") }
                add(JsonPrimitive("不是对象"))
                repeat(20) { addJsonObject { put("category", "error"); put("severity", "low"); put("title", "第 $it 条") } }
            }
            put("run", "rm -rf")
        }
        val review = PreviewReview.parse(reply)
        assertEquals("整体可用， 结算按钮被遮住。", review.summary)
        assertEquals(PreviewReview.MAX_ISSUES, review.issues.size)
        assertEquals(PreviewIssue(1, PreviewIssue.Category.Layout, PreviewIssue.Severity.High, "结算按钮被底栏遮住", "加下边距", "body > button.checkout"), review.issues[0])
        assertEquals(PreviewIssue(2, PreviewIssue.Category.Visual, PreviewIssue.Severity.Medium, "未知的分类"), review.issues[1])
        assertEquals((1..PreviewReview.MAX_ISSUES).toList(), review.issues.map { it.id })
        assertEquals(PreviewEvaluation("", emptyList()), PreviewReview.parse(buildJsonObject {}))
    }

    @Test fun whatToChangeAndWhereInTheProjectAreKeptOnlyAsTheComputerCheckedThem() {
        fun issue(file: JsonElement, line: JsonElement = JsonPrimitive(11)) = buildJsonObject {
            put("category", "interaction"); put("title", "结算按钮太矮"); put("fix", "把 .checkout 的 padding\n改成 12px 16px"); put("file", file); put("line", line)
        }
        val review = PreviewReview.parse(buildJsonObject {
            put("code", true)
            putJsonArray("issues") {
                add(issue(JsonPrimitive("demo/style.css")))
                add(issue(JsonPrimitive("apps/web/src/pages/cart/Cart.module.css"), JsonPrimitive(0)))
                for (bad in listOf("/etc/passwd", "C:/Users/me/secret.txt", "../outside.css", "src\\style.css", "src//style.css", "")) add(issue(JsonPrimitive(bad)))
                add(issue(JsonPrimitive(7)))
            }
        })
        assertEquals(true, review.code)
        assertEquals(PreviewIssue(1, PreviewIssue.Category.Interaction, PreviewIssue.Severity.Medium, "结算按钮太矮", fix = "把 .checkout 的 padding 改成 12px 16px", file = "demo/style.css", line = 11), review.issues[0])
        assertEquals("demo/style.css:11" to "demo/style.css:11", review.issues[0].source to review.issues[0].place)
        assertEquals("apps/web/src/pages/cart/Cart.module.css" to "…/cart/Cart.module.css", review.issues[1].source to review.issues[1].place)
        // Anything that is not a path under the project is no place at all, and takes its line with it.
        assertTrue(review.issues.drop(2).toString(), review.issues.drop(2).all { it.file.isEmpty() && it.line == 0 && it.source.isEmpty() && it.place.isEmpty() && it.fix.isNotBlank() })
        // An older computer, or a look that was not asked to read, says nothing of the project; one that could not read says so.
        assertNull(PreviewReview.parse(buildJsonObject { put("summary", "好") }).code)
        assertNull(PreviewReview.parse(buildJsonObject { put("code", "true") }).code)
        assertEquals(false, PreviewReview.parse(buildJsonObject { put("code", false) }).code)
    }

    @Test fun whatTheReaderTickedIsAskedOfTheConversationInTheirOwnVoice() {
        val issues = listOf(PreviewIssue(1, PreviewIssue.Category.Layout, PreviewIssue.Severity.High, "结算按钮被底栏遮住", "按钮下半部分被遮挡，建议加下边距。", "body > button.`checkout`"),
            PreviewIssue(4, PreviewIssue.Category.Error, PreviewIssue.Severity.Medium, "购物车接口返回 500"))
        assertEquals("""我让 Codex 单独检查了预览 localhost:5173/cart（手机视口 411×838），我认同下面 2 条，请照着改；附图是检查时的页面：

1. [排版] 结算按钮被底栏遮住
   按钮下半部分被遮挡，建议加下边距。
   元素：`body > button.'checkout'`

2. [报错] 购物车接口返回 500""", PreviewReview.request(5173, "/cart", 411, 838, desktop = false, issues = issues, pictured = true))
        assertEquals("""我让 Codex 单独检查了预览 localhost:5173/（手机视口 411×838），我认同下面 1 条，请照着改：

1. [排版] 结算按钮被底栏遮住
   按钮下半部分被遮挡，建议加下边距。
   建议：给 .checkout 加 margin-bottom: 72px
   元素：`body > button.'checkout'`
   源码：`src/cart.css:18`""", PreviewReview.request(5173, "/", 411, 838, false, listOf(issues[0].copy(fix = "给 .checkout 加 margin-bottom: 72px", file = "src/cart.css", line = 18)), false))
        assertTrue(PreviewReview.request(3000, "/", 1280, 2600, true, issues.take(1), false).startsWith("我让 Codex 单独检查了预览 localhost:3000/（桌面视口 1280×2600），我认同下面 1 条，请照着改：\n"))
    }

    @Test fun aRefusalIsSaidInTheReadersWords() {
        assertEquals("电脑端的 Pocket 更新后才能让 Codex 检查页面。", PreviewReview.refusal("unsupported", "x"))
        assertEquals("电脑正在处理别的请求，稍后再试。", PreviewReview.refusal("operation_in_progress", "x"))
        assertEquals("还没有连上电脑。", PreviewReview.refusal("offline", null))
        // The computer's own words are passed on when they are words for a reader; a bare technical message is not.
        assertEquals("电脑上的 Codex 没有完成：模型额度已用完", PreviewReview.refusal("unknown", "电脑上的 Codex 没有完成：模型额度已用完"))
        assertEquals("Codex 这次没有看成，稍后再试。", PreviewReview.refusal("unknown", "Remote request failed"))
        assertEquals("Codex 这次没有看成，稍后再试。", PreviewReview.refusal(null, null))
    }

    private fun item(turn: String, id: String, type: String, complete: Boolean, fields: JsonObjectBuilder.() -> Unit = {}) =
        TimelineItem.from(turn, buildJsonObject { put("id", id); put("type", type); fields() }, complete)
    private fun timeline(active: String?, vararg items: TimelineItem) = NativeTimeline(items.associateBy { it.key }, activeTurn = active,
        completedTurns = items.map { it.turnId }.filter { it != active }.toSet())

    @Test fun whatTheConversationIsDoingIsSaidInAFewWords() {
        assertEquals(PreviewWork(), PreviewWorks.of(NativeTimeline(), sending = false, asking = 0))
        assertEquals(PreviewWork.Phase.Sending, PreviewWorks.of(NativeTimeline(), sending = true, asking = 0).phase)
        val thinking = PreviewWorks.of(timeline("t2", item("t1", "a", "agentMessage", true)), false, 0)
        assertEquals(PreviewWork(PreviewWork.Phase.Working, "正在思考", ActivityKind.Reasoning, turn = "t2"), thinking)
        val command = item("t2", "c", "commandExecution", false) { put("command", "npm   run test"); put("status", "inProgress") }
        val running = PreviewWorks.of(timeline("t2", command), false, 0)
        assertEquals(PreviewWork.Phase.Working, running.phase)
        assertEquals(ActivityKind.Command, running.kind)
        assertTrue(running.label, running.label.startsWith("正在运行 ") && "npm" in running.label && "  " !in running.label)
        // A finished command in the turn that is still going is not what is happening now.
        val done = item("t2", "c", "commandExecution", true) { put("command", "npm test"); put("status", "completed"); put("exitCode", 0) }
        assertEquals("正在思考", PreviewWorks.of(timeline("t2", done), false, 0).label)
        val writing = item("t2", "m", "agentMessage", false) { put("text", "改好了") }
        assertEquals("正在回答", PreviewWorks.of(timeline("t2", done, writing), false, 0).label)
        // Waiting on the reader comes before everything: nothing moves until they answer.
        assertEquals(PreviewWork(PreviewWork.Phase.Asking, "Codex 在等你确认", turn = "t2"), PreviewWorks.of(timeline("t2", command), false, 1))
        assertEquals("Codex 在等你确认 3 项", PreviewWorks.of(timeline("t2", command), false, 3).label)
        // A command of a turn that is over is nothing the conversation is doing.
        assertEquals(PreviewWork(), PreviewWorks.of(timeline(null, command), false, 0))
    }

    @Test fun sendingStraightFromThePreviewIsOfferedOnlyWhenNothingElseWouldGoWithItOrBeInterrupted() {
        val idle = PreviewWork()
        assertNull(PreviewWorks.blocked(online = true, work = idle, draftText = "  ", draftAttachments = 0, uncertain = false))
        assertEquals("还没有连上电脑", PreviewWorks.blocked(false, idle, "", 0, false))
        assertEquals("上一条消息还没确认送达", PreviewWorks.blocked(true, idle, "", 0, true))
        assertEquals("Codex 正在工作", PreviewWorks.blocked(true, PreviewWork(PreviewWork.Phase.Working, "正在思考"), "", 0, false))
        assertEquals("Codex 正在工作", PreviewWorks.blocked(true, PreviewWork(PreviewWork.Phase.Sending, "正在发给 Codex"), "", 0, false))
        assertEquals("Codex 在等你确认", PreviewWorks.blocked(true, PreviewWork(PreviewWork.Phase.Asking, "Codex 在等你确认"), "", 0, false))
        // The reader's own unfinished words are never sent along with what the preview found.
        assertEquals("输入框里还有没发的内容", PreviewWorks.blocked(true, idle, "写到一半", 0, false))
        assertEquals("输入框里还有没发的内容", PreviewWorks.blocked(true, idle, "", 1, false))
    }

    @Test fun theEvaluatorIsToldWhatTheReaderLastAskedForAndNoMore() {
        val asked = (1..4).map { item("t$it", "u$it", "userMessage", true) { putJsonArray("content") { addJsonObject { put("type", "text"); put("text", "第 $it 个要求\n第二行 " + "长".repeat(900)) } } } }
        val goal = PreviewReview.goal(timeline(null, *asked.toTypedArray(), item("t4", "a", "agentMessage", true) { put("text", "好的") }))
        assertEquals(2, goal.lines().size)
        assertTrue(goal, goal.lines()[0].startsWith("- 第 3 个要求 第二行 ") && goal.lines()[1].startsWith("- 第 4 个要求"))
        assertTrue(goal.length <= PreviewReview.MAX_GOAL_CHARS)
        assertEquals("", PreviewReview.goal(NativeTimeline()))
    }
}
