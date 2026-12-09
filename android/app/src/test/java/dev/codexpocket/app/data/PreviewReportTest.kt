package dev.codexpocket.app.data

import org.junit.Assert.*
import org.junit.Test

/** What a preview hands to the conversation is put in words Codex can act on; what the page says is cut to size, never trusted. */
class PreviewReportTest {
    @Test fun reopenedPathsKeepQueriesAndFragmentsButCannotChangeHosts() {
        for (path in listOf("/", "/cart?order=42#pay", "/%E4%B8%AD?x=1")) assertEquals(path, PreviewReport.relativePath(path))
        for (path in listOf("https://other.test/", "//other.test/", "/\\other.test/", "/bad\npath", "", "cart")) assertNull(path, PreviewReport.relativePath(path))
    }

    private val picked = """{"selector":"main > button.checkout:nth-of-type(2)","tag":"BUTTON","text":"去结算\n  (3)","x":24.4,"y":610,"width":364,"height":48,
        "source":"src/components/Cart.tsx:42","component":"CheckoutButton","styles":"font-size 14px; color rgb(255, 255, 255)"}"""

    @Test fun aPickedElementIsReadWithItsPlaceItsSourceAndItsWords() {
        val pin = PreviewReport.pin(picked, 1)!!
        assertEquals(PreviewPin(1, "main > button.checkout:nth-of-type(2)", "button", "去结算 (3)", 24, 610, 364, 48, "src/components/Cart.tsx:42", "CheckoutButton",
            "font-size 14px; color rgb(255, 255, 255)"), pin)
        assertEquals("CheckoutButton · 去结算 (3)", pin.label)
        assertEquals("button · 去结算 (3)", pin.copy(component = "").label)
        // Not an element at all, or far more than an element is: refused or cut, never passed on whole.
        assertNull(PreviewReport.pin("not json", 1))
        assertNull(PreviewReport.pin("""{"tag":"DIV"}""", 1))
        assertNull(PreviewReport.pin("""["selector"]""", 1))
        val huge = PreviewReport.pin("""{"selector":"${"a".repeat(900)}","text":"${"字".repeat(900)}","x":1e99,"y":"12","styles":"${"s".repeat(2000)}"}""", 2)!!
        assertEquals(240, huge.selector.length); assertEquals(120, huge.text.length); assertEquals(300, huge.styles.length)
        assertEquals(100_000, huge.x); assertEquals(0, huge.y)
    }

    @Test fun annotationsAreNumberedAsOnThePictureAndNameWhatCodexNeedsToFindThem() {
        val pins = listOf(PreviewReport.pin(picked, 1)!!.copy(note = "按钮太靠下，\n往上挪一点"),
            PreviewPin(2, "#title", "h1", "购物车", 16, 80, 200, 32))
        val text = PreviewReport.annotations(5173, "/cart?tab=1", 412, 915, desktop = false, pins = pins, shots = listOf(listOf(1, 2)))
        assertTrue(text, text.startsWith("我在预览 localhost:5173/cart?tab=1（手机视口 412×915）上标了 2 处，编号和附图里的红框一致："))
        assertTrue(text, "① 按钮太靠下， 往上挪一点\n   元素：`main > button.checkout:nth-of-type(2)`，文字“去结算 (3)”\n   源码：CheckoutButton · src/components/Cart.tsx:42\n   位置：x 24, y 610，宽 364，高 48\n   样式：font-size 14px; color rgb(255, 255, 255)" in text)
        // A pin with nothing said still points; one with no source says only what is known.
        assertTrue(text, "② （看这里）\n   元素：`#title`，文字“购物车”\n   位置：x 16, y 80，宽 200，高 32" in text)
        assertFalse(text, text.substringAfter("②").contains("源码"))
        val wide = PreviewReport.annotations(3000, "", 1280, 2840, desktop = true, pins = pins.take(1), shots = emptyList())
        assertTrue(wide, wide.startsWith("我在预览 localhost:3000/（桌面视口 1280×2840）上标了 1 处："))
        // Marks screens apart are in pictures of their own, and the words say which picture shows which.
        val apart = PreviewReport.annotations(5173, "/", 412, 915, desktop = false, pins = pins, shots = listOf(listOf(1), listOf(2)))
        assertTrue(apart, apart.startsWith("我在预览 localhost:5173/（手机视口 412×915）上标了 2 处，编号和 2 张附图里的红框一致（图 1：①；图 2：②）：\n"))
        assertEquals("①", PreviewReport.mark(1)); assertEquals("⑫", PreviewReport.mark(12)); assertEquals("(13)", PreviewReport.mark(13))
    }

    @Test fun aMarkKeepsThePagesOwnNumberAndABoxRoundSeveralThingsNamesThem() {
        // The page numbers its marks: the list shows the number that is drawn on the page.
        assertEquals(7, PreviewReport.pin("""{"number":7,"selector":"#a","tag":"P"}""", 3)!!.number)
        assertEquals(3, PreviewReport.pin("""{"number":0,"selector":"#a","tag":"P"}""", 3)!!.number)
        assertEquals(3, PreviewReport.pin("""{"number":"7","selector":"#a","tag":"P"}""", 3)!!.number)
        val region = PreviewReport.pin("""{"number":2,"selector":"#grid","tag":"DIV","text":"Alpha / Beta","x":12,"y":246,"width":188,"height":60,
            "region":true,"count":9,"parts":["#c1","#c2",7,"${"p".repeat(900)}","","#c5","#c6","#c7","#c8"]}""", 1)!!
        assertTrue(region.region); assertEquals(9, region.count)
        assertEquals(listOf("#c1", "#c2", "p".repeat(240), "#c5", "#c6", "#c7"), region.parts)
        assertEquals("框选 9 个元素 · Alpha / Beta", region.label)
        val text = PreviewReport.annotations(5173, "/", 412, 915, desktop = false, pins = listOf(region.copy(parts = region.parts.take(2), note = "这一排太挤")), shots = listOf(listOf(2)))
        assertTrue(text, "② 这一排太挤\n   区域：`#grid`，文字“Alpha / Beta”\n   框选了其中 9 个元素：`#c1`、`#c2` 等\n   位置：x 12, y 246，宽 188，高 60" in text)
        // One thing in a box is that thing, and a region with nothing named in it is not a region.
        val single = PreviewReport.pin("""{"selector":"#c3","tag":"DIV","region":true,"count":1,"parts":["#c3"]}""", 4)!!
        assertFalse(single.region); assertTrue(single.parts.isEmpty()); assertEquals(1, single.count)
    }

    @Test fun whatThePageAnswersAboutItsMarksIsReadAsNumbersAndNothingElse() {
        // The WebView hands a returned JSON string over as a JSON string holding it.
        assertEquals(listOf(1, 3), PreviewReport.numbers("\"[1,3,3,\\\"4\\\",0,1000,2.5]\""))
        assertEquals(listOf(2), PreviewReport.numbers("[2]"))
        assertTrue(PreviewReport.numbers("null").isEmpty()); assertTrue(PreviewReport.numbers(null).isEmpty()); assertTrue(PreviewReport.numbers("\"{}\"").isEmpty())
        assertEquals(0 to 1840, PreviewReport.scrolled("\"{\\\"x\\\":0,\\\"y\\\":1840.4}\""))
        assertNull(PreviewReport.scrolled("\"{\\\"x\\\":0}\"")); assertNull(PreviewReport.scrolled("null")); assertNull(PreviewReport.scrolled("x".repeat(5000)))
    }

    @Test fun whatThePageReportedIsKeptShortAndSaidOnce() {
        var logs = emptyList<PreviewLog>()
        fun add(kind: PreviewLog.Kind, message: String, source: String = "") { PreviewReport.log(kind, message, source)?.let { logs = PreviewReport.add(logs, it) } }
        add(PreviewLog.Kind.Error, "Uncaught TypeError: cart.items is undefined\n    at Cart (Cart.tsx:12)", "/src/components/Cart.tsx:12")
        repeat(50) { add(PreviewLog.Kind.Request, "GET /api/cart → 500") }
        add(PreviewLog.Kind.Warning, "  ")
        add(PreviewLog.Kind.Warning, "Each child in a list should have a unique \"key\" prop.")
        assertEquals(3, logs.size)
        val report = PreviewReport.problems(5173, "/cart", logs)
        repeat(400) { add(PreviewLog.Kind.Error, "loop $it") }
        assertEquals(PreviewReport.MAX_LOGS, logs.size)
        assertEquals("""预览 localhost:5173/cart 时页面报告了这些问题：
- [报错] Uncaught TypeError: cart.items is undefined     at Cart (Cart.tsx:12)（/src/components/Cart.tsx:12）
- [请求] GET /api/cart → 500
- [警告] Each child in a list should have a unique "key" prop.""", report)
        assertTrue(PreviewReport.problems(5173, "/", logs).endsWith("（只列出最近 30 条，共 200 条）"))
        assertEquals(600, PreviewReport.log(PreviewLog.Kind.Error, "x".repeat(5000))!!.message.length)
    }

    @Test fun oneErrorHeardTwiceIsOneLineAndThePhonesOwnAddressIsLeftOut() {
        var logs = emptyList<PreviewLog>()
        val origin = "http://127.0.0.1:38713"
        fun add(kind: PreviewLog.Kind, message: String, source: String = "") { PreviewReport.log(kind, message, source, origin)?.let { logs = PreviewReport.add(logs, it) } }
        add(PreviewLog.Kind.Warning, "这是一条警告", "/:14")
        PreviewReport.failedRequest("GET", "/api/cart", 500)?.let { logs = PreviewReport.add(logs, it) }
        // The WebView's own request for an icon is not something the page did.
        assertNull(PreviewReport.failedRequest("GET", "/favicon.ico", 404))
        // The console and the page's handler both report an uncaught error, a request apart, each naming the file its own way.
        add(PreviewLog.Kind.Error, "Uncaught ReferenceError: undefinedFunction is not defined", "/:20")
        add(PreviewLog.Kind.Request, "GET /logo.png → 404")
        add(PreviewLog.Kind.Error, "Uncaught ReferenceError: undefinedFunction is not defined", "http://127.0.0.1:38713/:20")
        assertEquals(listOf("这是一条警告", "GET /api/cart → 500", "Uncaught ReferenceError: undefinedFunction is not defined", "GET /logo.png → 404"), logs.map { it.message })
        assertEquals("/:20", logs[2].source)
        // The address is taken out of the words too; another port on the computer is the page's business and stays.
        val log = PreviewReport.log(PreviewLog.Kind.Error, "Failed to load http://127.0.0.1:38713/src/a.js, then http://localhost:8080/api", "", origin)!!
        assertEquals("Failed to load /src/a.js, then http://localhost:8080/api", log.message)
        assertFalse(PreviewReport.problems(5173, "/", logs).contains("38713"))
    }

    @Test fun aRefusalIsSaidInTheReadersWords() {
        assertEquals("电脑的 5173 端口上没有程序在运行。", PreviewReport.refusal("not_found", 5173))
        assertTrue("不是一个网页" in PreviewReport.refusal("rejected", 5432))
        assertEquals("电脑端的 Pocket 更新后才能预览页面。", PreviewReport.refusal("unsupported", 5173))
        assertEquals("还没有连上电脑。", PreviewReport.refusal("offline", 5173))
        assertEquals("暂时打不开 5173 端口的页面。", PreviewReport.refusal(null, 5173))
    }

    @Test fun theInspectorIsOneSelfContainedScriptThatTalksOnlyToItsBridge() {
        val script = PreviewScripts.INSPECT
        assertTrue(script.startsWith("(function(){") && script.trimEnd().endsWith("})();"))
        assertTrue("window.PocketPreview" in script && "__pocketInspect" in script)
        assertTrue("__reactFiber$" in script && "__vueParentComponent" in script && "data-source" in script)
        // It reports and marks; it never sends anything anywhere itself, and never evaluates text.
        for (forbidden in listOf("eval(", "new Function", "document.cookie", "localStorage", "sendBeacon", "import(")) assertFalse(forbidden, forbidden in script)
        // A finger's tap reaches the page as a click only if nothing prevented the touch before it.
        // While pointing, the page still scrolls under the finger: only the click itself is kept from the page.
        val pointing = script.substring(script.indexOf("function pick(e)"), script.indexOf("['click','mousedown'"))
        assertEquals(1, Regex("preventDefault").findAll(pointing).count())
        assertTrue(pointing.indexOf("if (t !== 'click') return;") in 0 until pointing.indexOf("e.preventDefault();"))
        assertTrue(pointing.indexOf("if (mode === 'box')") in 0 until pointing.indexOf("if (t !== 'click') return;"))
        // What a mark says of an element is its label, never what a field holds.
        val marking = script.substring(script.indexOf("function add(els, region)"), script.indexOf("function pickOne(el)"))
        assertTrue("label(head)" in marking && "els.map(label)" in marking)
        assertFalse(".value" in marking || "innerText" in marking)
        assertEquals(script.count { it == '{' }, script.count { it == '}' })
        assertEquals(script.count { it == '(' }, script.count { it == ')' })
    }
}
