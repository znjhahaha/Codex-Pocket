package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.PocketApplication
import dev.codexpocket.app.StashInboxWidgetProvider
import dev.codexpocket.app.data.*
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.time.ZoneId

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h720dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class StashHomeUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    private fun show(content: @Composable () -> Unit) {
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") { CompositionLocalProvider(LocalPocketGlass provides false,
                LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) { PocketOverlayHost { content() } } }
        } }
        compose.waitForIdle()
    }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()

    @Test fun aLongProjectListScrollsAndItsLastActionsStayInReach() {
        var chosen: String? = "none"
        val projects = (1..40).map { "D:/work/project-%02d".format(it) }
        show { StashProjectPicker(projects, projects.first(), {}, { chosen = it }) }
        // Typing a directory and unlinking are not pushed off the sheet by the list above them.
        compose.onNodeWithTag("stash-project-clear").assertIsDisplayed()
        compose.onNodeWithTag("stash-project-typed").assertIsDisplayed()
        compose.onNodeWithTag("stash-project:${projects.last()}").assertDoesNotExist()
        compose.onNodeWithTag("stash-projects").performScrollToNode(hasTestTag("stash-project:${projects.last()}"))
        compose.onNodeWithTag("stash-project:${projects.last()}").assertIsDisplayed().performClick()
        assertEquals(projects.last(), chosen)
        compose.onNodeWithTag("stash-project-clear").performClick()
        assertEquals(null, chosen)
    }

    @Test fun aLineWrittenAtTheFootOfThePageIsKeptAtOnceAndCanBeTickedOff() {
        val stash = (compose.activity.application as PocketApplication).stash
        runBlocking { stash.store.reload(); stash.store.setSettings { it.copy(welcomed = true) } }
        show { CompositionLocalProvider(LocalHomeSearchCoordinator provides HomeSearchCoordinator()) { StashHome(stash, PocketState(), {}, {}) } }
        compose.onNodeWithTag("stash-empty").assertIsDisplayed()
        compose.onNodeWithTag("stash-search").assertDoesNotExist()
        // Nothing written, nothing to keep: the button at the end opens a full page instead.
        compose.onNodeWithTag("stash-quick-save").assertDoesNotExist()
        compose.onNodeWithTag("stash-quick-expand").assertIsDisplayed()
        assertTrue(stash.store.notes.value.isEmpty())
        compose.onNodeWithTag("stash-quick-field").performTextInput("给首页加一个小组件")
        compose.onNodeWithTag("stash-quick-save").performClick()
        compose.waitUntil(5_000) { stash.store.notes.value.any { it.body == "给首页加一个小组件" } }
        val note = stash.store.notes.value.single()
        assertEquals("no title, place or status was asked for", StashStatus.Collect to "", note.status to note.title)
        compose.waitUntil(5_000) { exists("stash-row-${note.id}") }
        compose.onNodeWithText("给首页加一个小组件").assertIsDisplayed()
        compose.onNodeWithText("今天").assertIsDisplayed()
        // Ticked off, it folds away under one line and comes back from there.
        compose.onNodeWithTag("stash-done-${note.id}").performClick()
        compose.waitUntil(5_000) { stash.store.notes.value.single().status == StashStatus.Done && exists("stash-finished") && !exists("stash-row-${note.id}") }
        compose.onNodeWithTag("stash-finished").performClick()
        compose.waitUntil(5_000) { exists("stash-row-${note.id}") }
        compose.onNodeWithTag("stash-done-${note.id}").performClick()
        compose.waitUntil(5_000) { stash.store.notes.value.single().status == StashStatus.Collect }
    }

    private fun capture(name: String) {
        lateinit var bitmap: android.graphics.Bitmap
        compose.runOnIdle {
            val decor = compose.activity.window.decorView
            bitmap = android.graphics.Bitmap.createBitmap(decor.width, decor.height, android.graphics.Bitmap.Config.ARGB_8888)
            decor.draw(android.graphics.Canvas(bitmap))
        }
        java.io.File("build/reports/stash/$name.png").apply { parentFile?.mkdirs() }.outputStream().use { bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
    }

    @Test fun thePageReadsAsAnInboxInBothThemes() {
        val stash = (compose.activity.application as PocketApplication).stash
        val now = System.currentTimeMillis()
        val day = 24 * 3_600_000L
        runBlocking {
            stash.store.reload(); stash.store.setSettings { it.copy(welcomed = true) }
            listOf(StashNote(0, body = "首页的连接提示太吵，先安静几秒再说", created = now - 40_000),
                StashNote(0, title = "桌面小组件", body = "能直接写一句，最近三条也显示出来", created = now - 50 * 60_000, project = "D:/codex2", status = StashStatus.Ready),
                StashNote(0, body = "助理的问候语按时间变化\n- 早上\n- 晚上", created = now - day, pinned = true),
                StashNote(0, body = "周报模板换一版", created = now - 3 * day, status = StashStatus.Doing),
                StashNote(0, body = "已经做完的一条", created = now - 9 * day, status = StashStatus.Done),
            ).forEach { note -> stash.store.save(note.copy(id = stash.store.draft().id)) }
        }
        for (theme in listOf("light", "dark")) {
            compose.activity.runOnUiThread { compose.activity.setContent {
                PocketTheme(theme) { CompositionLocalProvider(LocalPocketGlass provides false, LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false),
                    LocalHomeSearchCoordinator provides HomeSearchCoordinator(), LocalHomeContentPadding provides androidx.compose.foundation.layout.PaddingValues(top = androidx.compose.ui.unit.Dp(64f), bottom = androidx.compose.ui.unit.Dp(96f))) {
                    PocketOverlayHost { androidx.compose.foundation.layout.Box(androidx.compose.ui.Modifier.then(androidx.compose.ui.Modifier)) { PocketBackdrop { StashHome(stash, PocketState(), {}, {}, nowMs = now) } } } } }
            } }
            compose.waitForIdle()
            listOf("置顶", "今天", "近 7 天").forEach { compose.onNodeWithText(it).assertIsDisplayed() }
            compose.onNodeWithTag("stash-finished").assertIsDisplayed()
            compose.onNodeWithTag("stash-quick").assertIsDisplayed()
            // "收集" is what every note starts as and is not repeated on each of them.
            compose.onNodeWithText("收集").assertDoesNotExist()
            compose.onNodeWithText("已成需求").assertIsDisplayed()
            capture("stash-home-$theme")
        }
    }

    @Test fun whenANoteWasWrittenIsSaidTheWayItWouldBeSaidAloud() {
        val zone = ZoneId.of("UTC")
        val now = 1_700_000_000_000L // 2023-11-14 22:13 UTC
        assertEquals("刚刚", stashWhen(now - 20_000, now, zone))
        assertEquals("12 分钟前", stashWhen(now - 12 * 60_000, now, zone))
        assertEquals("9:05", stashWhen(now - (13 * 60 + 8) * 60_000L, now, zone))
        assertEquals("昨天", stashWhen(now - 24 * 3_600_000L, now, zone))
        assertEquals("11月1日", stashWhen(now - 13 * 24 * 3_600_000L, now, zone))
        assertEquals("2022年11月14日", stashWhen(now - 365 * 24 * 3_600_000L, now, zone))
        assertEquals("", stashWhen(0, now, zone))
        assertEquals(listOf("今天", "昨天", "近 7 天", "更早"),
            listOf(0L, 1, 6, 7).map { stashDay(now - it * 24 * 3_600_000L, now, zone) })
    }

    @Test fun theWidgetShowsWhatIsStillOpenPinnedFirstThenNewest() {
        val notes = listOf(StashNote(1, body = "一"), StashNote(2, body = "二", status = StashStatus.Done), StashNote(3, body = "三"),
            StashNote(4, body = "四", pinned = true), StashNote(5, body = "五"), StashNote(6))
        assertEquals(listOf(4, 5, 3), StashInboxWidgetProvider.shown(notes).map { it.id })
    }

    @Test fun aNoteOpensAsItsWordsWithOneLineOfToolsAndTheRestOneTapAway() {
        val stash = (compose.activity.application as PocketApplication).stash
        val draft = runBlocking { stash.store.reload(); stash.store.save(stash.store.draft().copy(body = "买牛奶"))!! }
        var implemented = false
        show { PocketBackdrop { StashEditor(stash, PocketState(), draft, {}, {}, {}, { _, _ -> implemented = true }, { emptyList() }, aiAvailable = false) } }
        // No title to fill in, no rows of formatting and no AI buttons before they are asked for.
        compose.onNodeWithTag("stash-title").assertDoesNotExist()
        compose.onNodeWithText("标题（可以不写）").assertDoesNotExist()
        listOf("说清楚", "润色", "生成标题", "引用", "代码块", "列表").forEach { compose.onNodeWithText(it).assertDoesNotExist() }
        compose.onNodeWithTag("stash-format").assertDoesNotExist()
        listOf("stash-ai", "stash-task", "stash-add", "stash-implement").forEach { compose.onNodeWithTag(it).assertIsDisplayed() }
        capture("stash-editor-light")
        // A to-do is one tap.
        compose.onNodeWithTag("stash-task").performClick()
        compose.onNodeWithTag("stash-body").assertTextContains("- [ ] 买牛奶")
        // Help from the computer is behind one button.
        compose.onNodeWithTag("stash-ai").performClick()
        listOf("说清楚", "润色", "生成标题", "模型").forEach { compose.onNodeWithText(it).assertIsDisplayed() }
        compose.onNodeWithText("润色").performClick()
        compose.waitUntil(5_000) { stash.ai.state.value.pending(draft.id).any { it.action == StashAction.Polish } }
        // Formatting and attachments are behind "+".
        compose.onNodeWithTag("stash-add").performClick()
        listOf("拍照", "文件", "小标题", "列表", "引用", "代码块").forEach { compose.onNodeWithText(it).assertIsDisplayed() }
        compose.onNodeWithText("引用").performClick()
        compose.onNodeWithTag("stash-body").assertTextContains("> 买牛奶")
        // A title is there once it is asked for.
        compose.onNodeWithContentDescription("更多").performClick()
        listOf("置顶", "关联项目", "分享或复制文字", "收集", "已成需求", "实施中", "已完成").forEach { compose.onNodeWithText(it).assertIsDisplayed() }
        compose.onNodeWithText("删除这条灵感").performScrollTo().assertIsDisplayed()
        compose.onNodeWithTag("stash-add-title").performClick()
        compose.onNodeWithTag("stash-title").assertIsDisplayed().performTextInput("采购")
        // Ticking it off is on the bar.
        compose.onNodeWithTag("stash-editor-done").performClick()
        compose.waitUntil(5_000) { stash.store.note(draft.id)?.let { it.status == StashStatus.Done && it.title == "采购" } == true }
        compose.onNodeWithTag("stash-implement").performClick()
        compose.onNodeWithText("直接在项目里开发").performClick()
        compose.waitUntil(5_000) { implemented }
    }

    @Test fun aTagIsAWordAfterAHashAndIsOneTapAwayWhileSearching() {
        assertEquals(listOf("想法", "ui/首页", "todo"), StashText.tags("#想法 首页改版 #ui/首页\n# 标题不是标签 #12 也不是，网址 a.com/x#frag 不算 #todo #想法"))
        val stash = (compose.activity.application as PocketApplication).stash
        runBlocking {
            stash.store.reload(); stash.store.setSettings { it.copy(welcomed = true) }
            listOf("首页改版 #想法", "周报模板 #工作", "换个图标 #想法").forEach { words -> stash.store.save(stash.store.draft().copy(body = words)) }
        }
        val search = HomeSearchCoordinator()
        show { CompositionLocalProvider(LocalHomeSearchCoordinator provides search) { StashHome(stash, PocketState(), {}, {}) } }
        compose.onNodeWithTag("stash-tags").assertDoesNotExist()
        compose.runOnIdle { search.stashExpanded = true }
        compose.waitUntil(5_000) { exists("stash-tags") }
        // The tag used most comes first; choosing it leaves only the notes that carry it.
        compose.onNodeWithTag("stash-tag:想法").assertIsDisplayed().performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("周报模板 #工作").fetchSemanticsNodes().isEmpty() }
        compose.onNodeWithText("首页改版 #想法").assertIsDisplayed()
        compose.onNodeWithText("换个图标 #想法").assertIsDisplayed()
        compose.onNodeWithTag("stash-tag:想法").performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("周报模板 #工作").fetchSemanticsNodes().isNotEmpty() }
    }

    private fun home(stash: StashService, search: HomeSearchCoordinator = HomeSearchCoordinator(), header: Boolean = false) = show {
        CompositionLocalProvider(LocalHomeSearchCoordinator provides search, LocalStash provides stash) {
            androidx.compose.foundation.layout.Column { if (header) StashHeader(); StashHome(stash, PocketState(), {}, {}) }
        }
    }
    private fun fresh(): StashService = (compose.activity.application as PocketApplication).stash.also { stash ->
        runBlocking { stash.store.reload(); stash.store.delete(stash.store.notes.value.map { it.id }); stash.store.setSettings { it.copy(welcomed = true) } }
    }

    @Test fun whatIsWrittenWithTheToDoMarkOnIsKeptAsToDosAndTickedOnTheList() {
        val stash = fresh()
        home(stash)
        compose.onNodeWithTag("stash-quick-todo").performClick()
        compose.onNodeWithTag("stash-quick-field").performTextInput("买牛奶\n取快递")
        compose.onNodeWithTag("stash-quick-save").performClick()
        compose.waitUntil(5_000) { stash.store.notes.value.any { it.body == "- [ ] 买牛奶\n- [ ] 取快递" } }
        val note = stash.store.notes.value.single()
        compose.waitUntil(5_000) { exists("stash-task-${note.id}-0") }
        compose.onNodeWithText("买牛奶").assertIsDisplayed()
        compose.onNodeWithText("- [ ] 买牛奶", substring = true).assertDoesNotExist()
        compose.onNodeWithText("待办 0/2", substring = true).assertIsDisplayed()
        compose.onNodeWithTag("stash-quick-field").performTextInput("再记一件")
        capture("stash-todo-quick-light")
        compose.onNodeWithTag("stash-quick-field").performTextClearance()
        compose.onNodeWithTag("stash-task-${note.id}-0").performClick()
        compose.waitUntil(5_000) { stash.store.notes.value.single().body == "- [x] 买牛奶\n- [ ] 取快递" }
        assertEquals("One of two is not the list", StashStatus.Collect, stash.store.notes.value.single().status)
        // The last one finishes the list, which folds away with the other finished notes.
        compose.onNodeWithTag("stash-task-${note.id}-1").performClick()
        compose.waitUntil(5_000) { stash.store.notes.value.single().status == StashStatus.Done && exists("stash-finished") && !exists("stash-row-${note.id}") }
        compose.onNodeWithTag("stash-finished").performClick()
        compose.waitUntil(5_000) { exists("stash-task-${note.id}-1") }
        compose.onNodeWithTag("stash-task-${note.id}-1").performClick()
        compose.waitUntil(5_000) { stash.store.notes.value.single().let { it.status == StashStatus.Collect && it.body == "- [x] 买牛奶\n- [ ] 取快递" } }
    }

    @Test fun oneToDoIsTickedByItsOwnBoxAndTheToDoViewShowsOnlyWhatIsLeft() {
        val stash = fresh()
        val (single, mixed, plain) = runBlocking { listOf("- [ ] 订机票", "周末\n- [x] 洗车\n- [ ] 交电费", "只是一个想法")
            .map { words -> stash.store.save(stash.store.draft().copy(body = words))!! } }
        val search = HomeSearchCoordinator()
        home(stash, search, header = true)
        // A note that is one to-do has one box, not two.
        compose.onNodeWithTag("stash-done-${single.id}").assertDoesNotExist()
        compose.onNodeWithTag("stash-done-${mixed.id}").assertIsDisplayed()
        compose.onNodeWithText("3 条未完成 · 2 项待办").assertIsDisplayed()
        capture("stash-todo-light")
        compose.onNodeWithTag("stash-todo-toggle").performClick()
        compose.waitUntil(5_000) { search.stashTodoOnly && !exists("stash-row-${plain.id}") }
        compose.onNodeWithText("只看待办 · 2 项").assertIsDisplayed()
        compose.onNodeWithText("洗车").assertDoesNotExist()
        compose.onNodeWithText("交电费").assertIsDisplayed()
        // Here, what is written is a to-do without asking.
        compose.onNodeWithTag("stash-quick-field").performTextInput("还信用卡")
        compose.onNodeWithTag("stash-quick-save").performClick()
        compose.waitUntil(5_000) { stash.store.notes.value.any { it.body == "- [ ] 还信用卡" } }
        compose.onNodeWithTag("stash-task-${single.id}-0").performClick()
        compose.waitUntil(5_000) { stash.store.note(single.id)?.status == StashStatus.Done && !exists("stash-row-${single.id}") }
        compose.onNodeWithTag("stash-todo-toggle").performClick()
        compose.waitUntil(5_000) { !search.stashTodoOnly && exists("stash-row-${plain.id}") }
    }

    @Test fun deletedNotesLeaveAtOnceAndCanBeAskedBackForAMoment() {
        val stash = fresh()
        val (first, second) = runBlocking { listOf("留下的", "删掉的").map { words -> stash.store.save(stash.store.draft().copy(body = words))!! } }
        home(stash)
        fun frames(count: Int) = repeat(count) { compose.mainClock.advanceTimeByFrame(); compose.waitForIdle() }
        compose.onNodeWithTag("stash-row-${second.id}").performTouchInput { longClick() }
        // The wait for a change of mind is counted in frames: the clock is stepped by hand so it does not run out by itself.
        compose.mainClock.autoAdvance = false
        compose.onNodeWithTag("stash-delete").performClick()
        frames(30)
        assertTrue(!exists("stash-row-${second.id}") && exists("stash-undo"))
        compose.onNodeWithText("已删除 1 条灵感").assertIsDisplayed()
        assertTrue("Nothing is gone while it can still be asked back", stash.store.note(second.id) != null)
        compose.onNodeWithTag("stash-undo-action").performClick()
        frames(30)
        assertTrue(exists("stash-row-${second.id}") && !exists("stash-undo"))
        compose.mainClock.autoAdvance = true
        compose.onNodeWithTag("stash-row-${second.id}").performTouchInput { longClick() }
        compose.mainClock.autoAdvance = false
        compose.onNodeWithTag("stash-delete").performClick()
        frames(30)
        assertTrue(exists("stash-undo") && stash.store.note(second.id) != null)
        compose.mainClock.advanceTimeBy(StashUndoMillis + 500)
        compose.mainClock.autoAdvance = true
        compose.waitUntil(5_000) { stash.store.note(second.id) == null && !exists("stash-undo") }
        assertEquals(listOf(first.id), stash.store.notes.value.map { it.id })
    }

    @Test fun aTagBeingWrittenIsFinishedFromTheOnesInUse() {
        val stash = fresh()
        runBlocking { listOf("首页改版 #想法", "周报模板 #工作").forEach { words -> stash.store.save(stash.store.draft().copy(body = words)) } }
        home(stash)
        compose.onNodeWithTag("stash-quick-tags").assertDoesNotExist()
        compose.onNodeWithTag("stash-quick-field").performTextInput("新点子 #想")
        compose.waitUntil(5_000) { exists("stash-quick-tag:想法") }
        compose.onNodeWithTag("stash-quick-tag:工作").assertDoesNotExist()
        compose.onNodeWithTag("stash-quick-tag:想法").performClick()
        compose.onNodeWithTag("stash-quick-field").assertTextContains("新点子 #想法 ")
        compose.onNodeWithTag("stash-quick-tags").assertDoesNotExist()
    }

    @Test fun inANoteATapOnABoxTicksItAndEnterGoesOnWithTheList() {
        val stash = fresh()
        val draft = runBlocking { stash.store.save(stash.store.draft().copy(body = "- [ ] 买牛奶"))!! }
        show { PocketBackdrop { StashEditor(stash, PocketState(), draft, {}, {}, {}, { _, _ -> }, { emptyList() }, aiAvailable = false) } }
        compose.onNodeWithTag("stash-body").performTouchInput { click(androidx.compose.ui.geometry.Offset(36f, 24f)) }
        compose.onNodeWithTag("stash-body").assertTextContains("- [x] 买牛奶")
        compose.waitUntil(5_000) { stash.store.note(draft.id)?.body == "- [x] 买牛奶" }
        // A tap on the words is a tap in the text.
        compose.onNodeWithTag("stash-body").performTouchInput { click(androidx.compose.ui.geometry.Offset(centerX, 24f)) }
        compose.onNodeWithTag("stash-body").assertTextContains("- [x] 买牛奶")
        compose.onNodeWithTag("stash-body").performTextInputSelection(androidx.compose.ui.text.TextRange(9))
        compose.onNodeWithTag("stash-body").performTextInput("\n")
        compose.onNodeWithTag("stash-body").assertTextContains("- [x] 买牛奶\n- [ ] ")
    }

    @Test fun onlyTheBoxOfAToDoTicksItAndItsWordsOpenTheNoteLikeTheRestOfTheCard() {
        val stash = fresh()
        val note = runBlocking { stash.store.save(stash.store.draft().copy(body = "- [ ] 买牛奶\n- [ ] 取快递"))!! }
        val opened = mutableListOf<Int>()
        show { CompositionLocalProvider(LocalHomeSearchCoordinator provides HomeSearchCoordinator(), LocalStash provides stash) {
            StashHome(stash, PocketState(), { opened += it }, {})
        } }
        compose.waitUntil(5_000) { exists("stash-task-${note.id}-0") }
        // The words of a to-do are the card: a tap on them opens the note and ticks nothing.
        compose.onNodeWithText("买牛奶", useUnmergedTree = true).performClick()
        compose.runOnIdle { assertEquals(listOf(note.id), opened) }
        assertEquals("- [ ] 买牛奶\n- [ ] 取快递", stash.store.note(note.id)?.body)
        // The box has a finger's room of its own and stays clear of where the words begin.
        val box = compose.onNodeWithTag("stash-task-${note.id}-0").fetchSemanticsNode().boundsInRoot
        val words = compose.onNodeWithText("买牛奶", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val density = compose.activity.resources.displayMetrics.density
        assertTrue("The box takes a tap ${box.width / density}dp wide", box.width >= 36 * density)
        capture("stash-todo-box-room")
        assertTrue("The tick's room ends where the words start: $box, $words", box.right <= words.left + density)
        compose.onNodeWithTag("stash-task-${note.id}-0").performClick()
        compose.waitUntil(5_000) { stash.store.note(note.id)?.body == "- [x] 买牛奶\n- [ ] 取快递" }
        compose.runOnIdle { assertEquals("Ticking opens nothing", listOf(note.id), opened) }
    }

    @Test fun aLongPressOnAToDoChoosesItsCardSoAListCanBeDeleted() {
        val stash = fresh()
        val (list, other) = runBlocking { listOf("- [ ] 买牛奶\n- [ ] 取快递", "想法").map { words -> stash.store.save(stash.store.draft().copy(body = words))!! } }
        home(stash)
        compose.onNodeWithTag("stash-task-${list.id}-0").performTouchInput { longClick() }
        compose.onNodeWithText("已选 1 条").assertIsDisplayed()
        assertEquals("A long press ticks nothing", "- [ ] 买牛奶\n- [ ] 取快递", stash.store.note(list.id)?.body)
        // While several are being chosen a tap on a to-do chooses its card too.
        compose.onNodeWithTag("stash-task-${list.id}-1").performClick()
        compose.waitUntil(5_000) { !exists("stash-delete") }
        compose.onNodeWithTag("stash-task-${list.id}-1").performTouchInput { longClick() }
        compose.onNodeWithTag("stash-row-${other.id}").performClick()
        compose.onNodeWithText("已选 2 条").assertIsDisplayed()
        compose.onNodeWithTag("stash-delete").performClick()
        compose.waitUntil(5_000) { exists("stash-undo") && !exists("stash-row-${list.id}") }
    }

    @Test fun aCardShowsItsPicturesAndTimesInsteadOfNamingThem() {
        val stash = fresh()
        val zone = ZoneId.systemDefault()
        val tomorrow = java.time.LocalDateTime.now().plusDays(1).withHour(9).withMinute(0)
        val note = runBlocking {
            val draft = stash.store.draft()
            val picture = stash.store.addAsset(draft.id, java.io.ByteArrayInputStream(png()), "a.png")
            val voice = stash.store.addAsset(draft.id, java.io.ByteArrayInputStream(ByteArray(64)), "voice.m4a")
            stash.store.save(draft.copy(body = StashText.remind("- [ ] 你见开始\n![a.png]($picture)\n[录音 0:12]($voice)\n- [ ] ", 0, tomorrow),
                remind = tomorrow.plusDays(30).atZone(zone).toInstant().toEpochMilli()))!!
        }
        home(stash)
        compose.waitUntil(5_000) { compose.onAllNodesWithTag("stash-kept-${note.id}", useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("[图片]", substring = true).assertDoesNotExist()
        compose.onNodeWithText("☐", substring = true).assertDoesNotExist()
        compose.onNodeWithText("录音 0:12").assertIsDisplayed()
        compose.onNodeWithTag("stash-task-due-${note.id}-0", useUnmergedTree = true).assertIsDisplayed()
        compose.onNodeWithText("明天 9:00", useUnmergedTree = true).assertIsDisplayed()
        compose.onNodeWithTag("stash-due-${note.id}", useUnmergedTree = true).assertIsDisplayed()
        capture("stash-card-kept-light")
    }

    private fun png(): ByteArray = java.io.ByteArrayOutputStream().also { out ->
        android.graphics.Bitmap.createBitmap(40, 30, android.graphics.Bitmap.Config.ARGB_8888).apply { eraseColor(android.graphics.Color.rgb(90, 140, 220)) }
            .compress(android.graphics.Bitmap.CompressFormat.PNG, 100, out)
    }.toByteArray()

    @Test fun aNoteShowsWhatItKeepsWhereItStandsAndDrawsItsBoxes() {
        val stash = fresh()
        val note = runBlocking {
            val draft = stash.store.draft()
            val picture = stash.store.addAsset(draft.id, java.io.ByteArrayInputStream(png()), "a.png")
            val voice = stash.store.addAsset(draft.id, java.io.ByteArrayInputStream(ByteArray(64)), "voice.m4a")
            stash.store.save(draft.copy(body = "- [x] 你见开始\n![a.png]($picture)\n- [ ] 第二件\n[录音 0:12]($voice)"))!!
        }
        val picture = StashText.attachments(note.body)[0].path
        val voice = StashText.attachments(note.body)[1].path
        show { PocketBackdrop { StashEditor(stash, PocketState(), note, {}, {}, {}, { _, _ -> }, { emptyList() }, aiAvailable = false) } }
        // The words are in fields of their own; the picture and the recording stand between them, not as Markdown.
        compose.onNodeWithTag("stash-body").assertTextEquals("- [x] 你见开始")
        compose.onNodeWithTag("stash-picture:$picture").assertIsDisplayed()
        compose.onNodeWithTag("stash-body-2").assertTextEquals("- [ ] 第二件")
        compose.onNodeWithTag("stash-audio:$voice").assertIsDisplayed()
        compose.onNodeWithText("录音 0:12").assertIsDisplayed()
        compose.onAllNodesWithText(picture, substring = true).assertCountEquals(0)
        capture("stash-editor-blocks-light")
        // Writing after the last thing kept adds a line to the note.
        compose.onNodeWithTag("stash-body-4").performTextInput("结尾")
        compose.waitUntil(5_000) { stash.store.note(note.id)?.body == note.body + "\n结尾" }
        // The box of the second to-do is ticked where it stands.
        compose.onNodeWithTag("stash-body-2").performTouchInput { click(androidx.compose.ui.geometry.Offset(30f, 30f)) }
        compose.waitUntil(5_000) { stash.store.note(note.id)?.body?.contains("- [x] 第二件") == true }
        // Taking the picture out takes its line.
        compose.onNodeWithTag("stash-remove:$picture").performClick()
        // (The file goes too; a desktop test host may still hold it open, so only the note is checked here.)
        compose.waitUntil(5_000) { stash.store.note(note.id)?.body == "- [x] 你见开始\n- [x] 第二件\n[录音 0:12]($voice)\n结尾" }
        compose.onNodeWithTag("stash-picture:$picture").assertDoesNotExist()
    }

    @Test fun aToDoIsGivenATimeFromTheNoteAndTheNoteItselfCanHaveOne() {
        org.robolectric.Shadows.shadowOf(compose.activity.application).grantPermissions(android.Manifest.permission.POST_NOTIFICATIONS)
        val stash = fresh()
        val note = runBlocking { stash.store.save(stash.store.draft().copy(body = "想法\n- [ ] 买牛奶"))!! }
        show { PocketBackdrop { StashEditor(stash, PocketState(), note, {}, {}, {}, { _, _ -> }, { emptyList() }, aiAvailable = false) } }
        // With the caret on a to-do the time is that to-do's.
        compose.onNodeWithTag("stash-body").performTextInputSelection(androidx.compose.ui.text.TextRange(note.body.length))
        compose.onNodeWithTag("stash-remind-open").performClick()
        compose.onNodeWithText("待办：买牛奶").assertIsDisplayed()
        compose.onNodeWithTag("stash-remind:明天 9:00").performClick()
        compose.waitUntil(5_000) { StashText.tasks(stash.store.note(note.id)?.body.orEmpty()).singleOrNull()?.due?.let { it.hour == 9 && it.minute == 0 } == true }
        // Anywhere else it is the note's own, and it can be taken away again.
        compose.onNodeWithTag("stash-body").performTextInputSelection(androidx.compose.ui.text.TextRange(1))
        compose.onNodeWithTag("stash-remind-open").performClick()
        compose.onNodeWithText("这条灵感").assertIsDisplayed()
        compose.onNodeWithTag("stash-remind-custom").performClick()
        compose.onNodeWithTag("stash-remind-day:2").performClick()
        compose.onNodeWithTag("stash-remind-hour-up").performClick()
        compose.onNodeWithTag("stash-remind-set").performScrollTo().performClick()
        compose.waitUntil(5_000) { stash.store.note(note.id)?.remind?.let { StashRemind.local(it).hour == 10 } == true }
        compose.onNodeWithText("提醒 后天 10:00", substring = true).assertIsDisplayed()
        compose.onNodeWithTag("stash-remind-open").performClick()
        compose.onNodeWithTag("stash-remind-clear").performScrollTo().performClick()
        compose.waitUntil(5_000) { stash.store.note(note.id)?.remind == null }
    }
}
