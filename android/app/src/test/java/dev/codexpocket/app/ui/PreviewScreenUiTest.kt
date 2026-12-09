package dev.codexpocket.app.ui

import android.graphics.Bitmap
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import dev.codexpocket.wire.WireException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.serialization.json.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The preview's own chrome: opening, what the page reported, pointing at elements, and what goes back to the draft. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PreviewScreenUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var session: PreviewSession? = null
    private val drafts = mutableListOf<Pair<String, ByteArray?>>()
    private val sent = mutableListOf<Pair<String, ByteArray?>>()
    private val answers = mutableListOf<Pair<PendingApproval, JsonObject>>()
    private var closed = 0
    /** What the conversation offers the preview. A test changes it the way the conversation would while the page is open. */
    private var link by mutableStateOf(PreviewLink(onDraft = { text, picture -> drafts += text to picture }))
    private fun conversation(blocked: String? = null, work: PreviewWork = PreviewWork(), approvals: List<PendingApproval> = emptyList(),
        evaluate: (suspend (String, ByteArray?) -> PreviewEvaluation)? = null) = PreviewLink(
        onDraft = { text, picture -> drafts += text to picture }, onSend = { text, picture -> sent += text to picture }, blocked = blocked, work = work,
        approvals = approvals, answerable = true, onRespond = { approval, answer -> answers += approval to answer }, evaluate = evaluate)
    @After fun stop() { scope.cancel() }

    private fun proxy(port: Int) = PreviewProxy(port, { method, _, _ ->
        if (method == "preview/open") buildJsonObject { put("previewId", "p"); put("title", "商店"); put("path", "/cart") } else buildJsonObject {}
    }, scope)
    private fun show(open: suspend (Int) -> PreviewProxy = { proxy(it).also { p -> p.open() } }) {
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") { CompositionLocalProvider(LocalPocketGlass provides false,
                LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) { PocketOverlayHost {
                PreviewScreen(5173, open, onClose = { closed++ }, link = link) { s, _ ->
                    session = s
                    // The page itself is the WebView's; here it is a stand-in the chrome is drawn around.
                    Box(Modifier.fillMaxSize().background(Color.White).testTag("preview-page"), contentAlignment = Alignment.Center) { PText("页面") }
                }
            } } }
        } }
        compose.waitForIdle()
    }
    private fun capture(name: String) = compose.runOnIdle {
        val view = compose.activity.window.decorView
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        view.draw(android.graphics.Canvas(bitmap))
        java.io.File("build/reports/preview/$name.png").also { it.parentFile.mkdirs() }.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        bitmap.recycle()
    }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private val button = """{"selector":"main > button.checkout","tag":"BUTTON","text":"去结算","x":24,"y":610,"width":364,"height":48,"source":"src/Cart.tsx:42","component":"CheckoutButton"}"""

    @Test fun thePageOpensUnderItsOwnAddressAndTitle() {
        show()
        compose.waitUntil(10_000) { exists("preview-page") }
        compose.onNodeWithText("商店").assertIsDisplayed()
        compose.onNodeWithText("localhost:5173/cart").assertIsDisplayed()
        compose.onNodeWithTag("preview-annotate").assertIsDisplayed()
        compose.onNodeWithText("点一下元素，告诉 Codex 改哪里").assertIsDisplayed()
        assertFalse(exists("preview-to-draft"))
        capture("page")
        compose.onNodeWithTag("preview-close").performClick()
        assertEquals(1, closed)
    }

    @Test fun aRefusedPortSaysWhyAndCanBeTriedAgain() {
        var attempts = 0
        show(open = { attempts++; if (attempts == 1) throw WireException("not_found", "Remote request failed") else proxy(it).also { p -> p.open() } })
        compose.waitUntil(10_000) { exists("preview-failure") }
        compose.onNodeWithText("电脑的 5173 端口上没有程序在运行。").assertIsDisplayed()
        assertFalse(exists("preview-dock")); assertFalse(exists("preview-viewport"))
        capture("refused")
        compose.onNodeWithText("再试一次").performClick()
        compose.waitUntil(10_000) { exists("preview-page") }
        assertEquals(2, attempts)
    }

    @Test fun theWaitForThePageSitsInTheMiddleWhereARefusalWouldBe() {
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
        show(open = { port -> gate.await(); throw WireException("not_found", "nothing there") })
        compose.waitUntil(5_000) { exists("preview-opening") }
        compose.waitForIdle()
        val root = compose.onRoot().fetchSemanticsNode().boundsInRoot
        fun middle(text: String) = compose.onNodeWithText(text).fetchSemanticsNode().boundsInRoot.center
        val waiting = middle("正在打开电脑上的 localhost:5173")
        assertEquals("the wait is centred across the page", root.center.x, waiting.x, 2f)
        assertTrue("the wait is in the middle of the page, not under the bar: $waiting in $root", waiting.y > root.height * .35f && waiting.y < root.height * .65f)
        capture("opening")
        gate.complete(Unit)
        compose.waitUntil(10_000) { exists("preview-failure") }
        compose.waitForIdle()
        val refused = middle("电脑的 5173 端口上没有程序在运行。")
        assertEquals(waiting.x, refused.x, 2f)
        assertEquals("the reason stands where the wait stood", waiting.y, refused.y, 6f)
    }

    @Test fun pointingAtElementsNumbersThemAndPutsThemInTheDraftWithWhatWasSaid() {
        show()
        compose.waitUntil(10_000) { exists("preview-page") }
        compose.onNodeWithTag("preview-annotate").performClick()
        compose.onNodeWithText("点页面上要改的地方").assertIsDisplayed()
        compose.runOnUiThread { session!!.picked(button); session!!.picked("""{"selector":"#title","tag":"H1","text":"购物车","x":16,"y":80,"width":200,"height":32}""") }
        compose.waitUntil(5_000) { exists("preview-note-2") }
        compose.onNodeWithText("已标 2 处").assertIsDisplayed()
        compose.onNodeWithTag("preview-note-1").performTextInput("按钮太靠下")
        capture("pins")
        // One taken back keeps the other's number: it matches the mark that is still on the page.
        compose.onNodeWithContentDescription("去掉第 2 处").performClick()
        compose.runOnUiThread { session!!.picked("""{"selector":"footer","tag":"FOOTER","text":"","x":0,"y":800,"width":412,"height":60}""") }
        compose.waitUntil(5_000) { exists("preview-note-3") }
        assertFalse(exists("preview-note-2"))
        compose.onNodeWithTag("preview-to-draft").performClick()
        compose.waitForIdle()
        val (text, picture) = drafts.single()
        assertTrue(text, text.startsWith("我在预览 localhost:5173/cart"))
        assertTrue(text, "① 按钮太靠下\n   元素：`main > button.checkout`，文字“去结算”\n   源码：CheckoutButton · src/Cart.tsx:42" in text)
        assertTrue(text, "③ （看这里）\n   元素：`footer`" in text)
        assertFalse(text, "②" in text)
        assertNull("No WebView here, so no picture; the words say so", picture)
        assertTrue(text, "编号和附图" !in text)
        assertEquals(1, closed)
    }

    @Test fun clearingTakesEveryMarkAwayAndNoMoreThanADozenAreKept() {
        show()
        compose.waitUntil(10_000) { exists("preview-page") }
        compose.runOnUiThread { repeat(20) { session!!.picked(button) } }
        compose.waitForIdle()
        assertEquals(PreviewReport.MAX_PINS, session!!.pins.size)
        compose.onNodeWithTag("preview-clear").performClick()
        compose.waitForIdle()
        assertTrue(session!!.pins.isEmpty())
        compose.waitUntil(5_000) { !exists("preview-to-draft") }
        // A new page has none of the old page's marks, and numbering starts again.
        compose.runOnUiThread { session!!.picked(button); session!!.navigated(); session!!.picked(button) }
        compose.waitForIdle()
        assertEquals(listOf(1), session!!.pins.map { it.number })
    }

    @Test fun whatThePageComplainedOfIsCountedListedAndHandedToCodex() {
        show()
        compose.waitUntil(10_000) { exists("preview-page") }
        compose.onNodeWithTag("preview-problems").performClick()
        compose.onNodeWithText("页面没有报错").assertIsDisplayed()
        compose.runOnUiThread {
            session!!.report(PreviewLog.Kind.Error, "Uncaught TypeError: cart.items is undefined", "/src/Cart.tsx:12")
            session!!.report(PreviewLog.Kind.Request, "GET /api/cart → 500")
        }
        compose.waitUntil(5_000) { exists("preview-problems-list") }
        compose.onNodeWithContentDescription("2 条", useUnmergedTree = true).assertExists()
        compose.onNodeWithText("Uncaught TypeError: cart.items is undefined").assertIsDisplayed()
        compose.onNodeWithText("GET /api/cart → 500").assertIsDisplayed()
        capture("problems")
        compose.onNodeWithTag("preview-problems-draft").performClick()
        compose.waitForIdle()
        assertEquals("预览 localhost:5173/cart 时页面报告了这些问题：\n- [报错] Uncaught TypeError: cart.items is undefined（/src/Cart.tsx:12）\n- [请求] GET /api/cart → 500", drafts.single().first)
        assertEquals(1, closed)
    }

    @Test fun sentFromThePreviewThePageStaysAndItsMarksAreTakenOff() {
        link = conversation()
        show()
        compose.waitUntil(10_000) { exists("preview-page") }
        compose.onNodeWithTag("preview-annotate").performClick()
        compose.runOnUiThread { session!!.picked(button) }
        compose.waitUntil(5_000) { exists("preview-send") }
        compose.onNodeWithTag("preview-note-1").performTextInput("往上挪")
        compose.onNodeWithTag("preview-to-draft").assertIsDisplayed()
        capture("send")
        compose.onNodeWithTag("preview-send").performClick()
        compose.waitForIdle()
        assertTrue(sent.single().first, "① 往上挪" in sent.single().first)
        assertTrue(drafts.isEmpty())
        // The reader stays on the page to watch the change arrive; what was pointed at has been said.
        assertEquals(0, closed)
        assertTrue(session!!.pins.isEmpty()); assertFalse(session!!.annotating)
        compose.waitUntil(5_000) { !exists("preview-send") }
    }

    @Test fun whenItCannotBeSentItSaysWhyAndTheDraftIsStillThere() {
        link = conversation(blocked = "Codex 正在工作")
        show()
        compose.waitUntil(10_000) { exists("preview-page") }
        compose.runOnUiThread { session!!.picked(button) }
        compose.waitUntil(5_000) { exists("preview-to-draft") }
        assertFalse(exists("preview-send"))
        compose.onNodeWithText("Codex 正在工作，先放进草稿。").assertIsDisplayed()
        compose.onNodeWithTag("preview-to-draft").performClick()
        compose.waitForIdle()
        assertEquals(1, drafts.size); assertTrue(sent.isEmpty()); assertEquals(1, closed)
    }

    @Test fun whatCodexIsDoingIsSaidOverThePageAndItsQuestionIsAnsweredThere() {
        // The capsule's icon loops while Codex works: the clock is stepped by hand so the loop is not cancelled.
        compose.mainClock.autoAdvance = false
        fun frames(count: Int) = repeat(count) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
        link = conversation()
        show()
        repeat(200) { if (!exists("preview-page")) { Thread.sleep(20); frames(2) } }
        assertTrue(exists("preview-page")); assertFalse(exists("preview-work"))
        link = conversation(blocked = "Codex 正在工作", work = PreviewWork(PreviewWork.Phase.Working, "正在运行 npm test", ActivityKind.Command, turn = "t"))
        frames(30)
        compose.onNodeWithContentDescription("正在运行 npm test").assertIsDisplayed()
        capture("working")
        val approval = PendingApproval("runtime", JsonPrimitive(7), "item/commandExecution/requestApproval",
            buildJsonObject { put("threadId", "thread"); put("command", "npm install left-pad") })
        link = conversation(blocked = "Codex 在等你确认", work = PreviewWork(PreviewWork.Phase.Asking, "Codex 在等你确认", turn = "t"), approvals = listOf(approval))
        frames(40)
        // It is put in front of the reader without being asked for.
        compose.onNodeWithText("npm install left-pad").assertIsDisplayed()
        capture("asking")
        compose.onNodeWithText("允许一次").performClick()
        frames(10)
        assertEquals("accept", answers.single().second.string("decision"))
        assertSame(approval, answers.single().first)
        // Answered, Codex goes on; finished, the capsule says so for a moment and then leaves.
        link = conversation(blocked = "Codex 正在工作", work = PreviewWork(PreviewWork.Phase.Working, "正在修改 Cart.tsx", ActivityKind.Files, turn = "t"))
        frames(40)
        assertFalse(exists("preview-asking"))
        compose.onNodeWithContentDescription("正在修改 Cart.tsx").assertIsDisplayed()
        link = conversation()
        frames(30)
        compose.onNodeWithContentDescription("Codex 改完了 · 点这里刷新").assertIsDisplayed()
        capture("finished")
        // It waits to be acted on: a few seconds later it is still there, and a page loaded again takes it away.
        frames(420)
        compose.onNodeWithContentDescription("Codex 改完了 · 点这里刷新").assertIsDisplayed()
        compose.runOnUiThread { session!!.navigated() }
        frames(40)
        assertFalse(exists("preview-work"))
        assertEquals(0, closed)
    }

    @Test fun codexLooksThePageOverAndOnlyWhatIsTickedGoesToTheConversation() {
        val asked = mutableListOf<String>()
        val gate = kotlinx.coroutines.CompletableDeferred<PreviewEvaluation>()
        link = conversation(evaluate = { page, _ -> asked += page; gate.await() })
        show()
        compose.waitUntil(10_000) { exists("preview-page") }
        // With a second way of looking at the page offered, the row is its two buttons.
        compose.onNodeWithText("让 Codex 看看").assertIsDisplayed()
        compose.runOnUiThread { session!!.report(PreviewLog.Kind.Request, "GET /api/cart → 500") }
        compose.onNodeWithTag("preview-evaluate").performClick()
        compose.waitUntil(5_000) { exists("preview-reviewing") }
        compose.onNodeWithText("Codex 正在看这个页面").assertIsDisplayed()
        assertTrue(asked.single(), asked.single().startsWith("地址：localhost:5173/cart\n") && "- [请求] GET /api/cart → 500" in asked.single())
        capture("reviewing")
        gate.complete(PreviewEvaluation("整体可用，结算按钮被底栏遮住。", listOf(
            PreviewIssue(1, PreviewIssue.Category.Layout, PreviewIssue.Severity.High, "结算按钮被底栏遮住", "按钮下半部分被遮挡，建议加下边距。", "body > button.checkout"),
            PreviewIssue(2, PreviewIssue.Category.Error, PreviewIssue.Severity.Medium, "购物车接口返回 500", "检查 /api/cart。"),
            PreviewIssue(3, PreviewIssue.Category.Visual, PreviewIssue.Severity.Low, "页脚文字太淡", "对比度 2.5。", "footer"))))
        compose.waitUntil(5_000) { exists("preview-issues") }
        compose.onNodeWithText("整体可用，结算按钮被底栏遮住。").assertIsDisplayed()
        compose.onNodeWithText("评价 3").assertIsDisplayed()
        // Nothing is chosen for the reader, and nothing can be handed over until something is.
        assertTrue(session!!.chosen.isEmpty())
        compose.onNodeWithTag("preview-review-send").assertIsNotEnabled()
        compose.onNodeWithText("结算按钮被底栏遮住").performClick()
        compose.waitForIdle()
        assertEquals(1, session!!.pointed); assertTrue(session!!.chosen.isEmpty())
        compose.onNodeWithTag("preview-issue-check-1").performClick()
        compose.onNodeWithTag("preview-issue-check-2").performClick()
        compose.onNodeWithTag("preview-issue-check-2").performClick()
        compose.onNodeWithTag("preview-issue-check-3").performClick()
        compose.onNodeWithText("已选 2 条").assertIsDisplayed()
        capture("review")
        compose.onNodeWithTag("preview-review-send").performClick()
        compose.waitForIdle()
        val text = sent.single().first
        assertTrue(text, text.startsWith("我让 Codex 单独检查了预览 localhost:5173/cart"))
        assertTrue(text, "1. [排版] 结算按钮被底栏遮住" in text && "2. [视觉] 页脚文字太淡" in text && "元素：`footer`" in text)
        assertFalse(text, "购物车接口" in text)
        // The page stays; what was sent is no longer waiting, the rest can still be looked at.
        assertEquals(0, closed)
        assertEquals(listOf(2), session!!.review!!.issues.map { it.id })
        compose.onNodeWithText("评价 1").performClick()
        compose.waitUntil(5_000) { exists("preview-issue-2") }
        assertFalse(exists("preview-issue-1"))
    }

    @Test fun aLookThatFailsSaysSoAndCanBeAskedForAgainOrGivenUp() {
        var attempts = 0
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
        link = conversation(evaluate = { _, _ ->
            attempts++
            when (attempts) { 1 -> throw WireException("operation_in_progress", "busy"); 2 -> { gate.await(); error("unreachable") }; else -> PreviewEvaluation("没有问题。", emptyList()) }
        })
        show()
        compose.waitUntil(10_000) { exists("preview-page") }
        compose.onNodeWithTag("preview-evaluate").performClick()
        compose.waitUntil(5_000) { exists("preview-review-failure") }
        compose.onNodeWithText("电脑正在处理别的请求，稍后再试。").assertIsDisplayed()
        compose.onNodeWithText("再试一次").performClick()
        compose.waitUntil(5_000) { exists("preview-reviewing") }
        // Given up while Codex is still looking: nothing is shown as found, and nothing as failed.
        compose.onNodeWithTag("preview-review-cancel").performClick()
        compose.waitUntil(5_000) { !exists("preview-reviewing") }
        assertNull(session!!.review); assertNull(session!!.reviewFailure)
        compose.onNodeWithText("让 Codex 看看").performClick()
        compose.waitUntil(5_000) { exists("preview-review-summary") }
        compose.onNodeWithText("没有别的要改的地方了").assertIsDisplayed()
        assertFalse(exists("preview-review-send"))
        assertEquals(3, attempts)
    }

    @Test fun aPortIsAskedForByHandAndOnlyARealPortOpens() {
        val opened = mutableListOf<Int>()
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") { CompositionLocalProvider(LocalPocketGlass provides false,
                LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) { PocketOverlayHost {
                PreviewPortDialog(listOf(5173, 3000), onOpen = { opened += it }, onDismiss = {})
            } } }
        } }
        compose.waitForIdle()
        compose.onNodeWithText("预览电脑上的页面").assertIsDisplayed()
        compose.onNodeWithText(":3000").performClick()
        compose.onNodeWithText("打开").performClick()
        assertEquals(listOf(3000), opened)
        compose.onNodeWithTag("preview-port").performTextClearance()
        compose.onNodeWithTag("preview-port").performTextInput("99999x")
        compose.onNodeWithText("打开").performClick()
        assertEquals(listOf(3000), opened)
        capture("port")
    }
}
