package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * A conversation's team, on the page: the dock of its members above the composer, a round of several as it parts and
 * comes together in the conversation, a member's turn in full and in brief, a review and what it came to, and the
 * team's sheet: seating a team, the team at a glance, the rules it works by, and all there is to do about a member.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class TeamUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val codexRuntime = RuntimeInfo("codex-rt", "cli", "0.172.0", "store", true, setOf("c"), setOf("thread/read", "turn/start"))
    private val claudeRuntime = RuntimeInfo("claude-rt", "cli", "unknown", "claude-store", true, setOf("a"), setOf("thread/start", "thread/read", "turn/start"),
        role = "agentHost", agent = "claude", agentName = "Claude Code")
    private val lead = ChatEntity(ThreadKey("pc", "store", "c"), "codex-rt", "cli", "修复登录页", "", "D:/work", 0, "idle", false)
    private fun member(name: String, agent: String = "claude", thread: String = "a", status: String = "idle", error: String? = null, waiting: Int = 0, brief: String = "只改 web/ 目录",
        asked: TeamAsked? = null, said: TeamSaid? = null, queued: List<TeamQueued> = emptyList()) =
        TeamMember(name, agent, if (agent == "claude") "Claude Code" else "Codex", null, brief, if (thread.isEmpty()) "" else "claude-store", thread, status, null, error,
            if (queued.isEmpty()) waiting else queued.size, asked, said, queued)
    private fun room(vararg members: TeamMember, notice: String? = null, rules: TeamRules = TeamRules(), held: List<TeamHeld> = emptyList()) =
        TeamRoom("r1", "store", "c", "codex", "Codex", "D:/work", "修复登录页", members.toList(), notice, rules = rules, held = held)
    private fun state(rooms: List<TeamRoom> = emptyList(), templates: List<TeamTemplate> = emptyList(), ops: Boolean = true) = PocketState(initialized = true, paired = true, online = true,
        computerId = "pc", computerName = "工作电脑", runtimes = listOf(codexRuntime, claudeRuntime),
        capabilities = setOfNotNull(AgentsCapability, CollabCapability, TeamCapability, TeamOpsCapability.takeIf { ops }),
        chats = listOf(lead), selected = lead, conversationLoadState = ConversationLoadState.Ready, draft = DraftEntity(lead.key), teamRooms = rooms, teamTemplates = templates,
        agents = listOf(AgentInfo("claude", "Claude Code", installed = true, online = true, runtimeId = "claude-rt", configStoreId = "claude-store"),
            AgentInfo("goose", "Goose", installed = false, online = false)))
    private lateinit var view: android.view.View
    private var motion = false

    private fun content(block: @Composable () -> Unit) {
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            view = LocalView.current
            CompositionLocalProvider(LocalPocketGlass provides false, LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, motion)) {
                PocketBackdrop { ProvideMarkdownRendering { Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) { block() } } }
            }
        } } }
        compose.waitForIdle()
    }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
    private fun said(text: String) = compose.onAllNodesWithText(text, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
    /** [text] is on the page: as the app's own text, or in the view an answer is written in once it has been rendered. */
    private fun written(text: String): Boolean = said(text) || compose.runOnIdle {
        fun holds(view: android.view.View): Boolean = (view as? android.widget.TextView)?.text?.contains(text) == true ||
            (view as? android.view.ViewGroup)?.let { group -> (0 until group.childCount).any { holds(group.getChildAt(it)) } } == true
        holds(compose.activity.window.decorView)
    }
    private fun stated(text: String) = SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, text)
    private fun pixels(tag: String): IntArray {
        val b = compose.onNodeWithTag(tag, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        return compose.runOnIdle {
            val bitmap = android.graphics.Bitmap.createBitmap(view.width, view.height, android.graphics.Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            val width = b.right.toInt() - b.left.toInt(); val height = b.bottom.toInt() - b.top.toInt()
            IntArray(width * height).also { bitmap.getPixels(it, 0, width, b.left.toInt(), b.top.toInt(), width, height); bitmap.recycle() }
        }
    }
    private fun frames(count: Int) = repeat(count) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }

    @Test fun aMemberSaysHowItStandsInAWordAndWhyItCouldNotBegin() {
        assertEquals(listOf("空闲", "正在开始", "进行中", "等你确认", "没有启动"), listOf("idle", "starting", "running", "waiting", "failed").map { teamStatus(member("前端", status = it)) })
        assertNull(teamFailure(member("前端")))
        assertEquals("电脑上未安装 Claude Code", teamFailure(member("前端", error = "agent_not_installed")))
        assertEquals("Claude Code 还没有登录，请先在电脑上登录", teamFailure(member("前端", error = "agent_auth_required")))
        assertEquals("上一轮没有完成", teamFailure(member("前端", error = "turn_failed"))); assertEquals("没能开始", teamFailure(member("前端", error = "whatever")))
        assertEquals("主持叫的", teamAsker("lead")); assertEquals("后端 叫的", teamAsker("后端"))
        assertEquals(listOf("8 秒", "1 分", "2 分 5 秒", "1 小时 2 分"), listOf(8_900L, 60_000L, 125_000L, 3_725_000L).map(::teamTook))
        assertEquals(listOf("成员互相叫已关闭", "主持派活已关闭", "接力到了上限"), listOf("relay_off", "delegate_off", "chain_limit").map(::teamHeldReason))
    }

    @Test fun aConversationWithATeamSaysSoWhereItIsListedAndWhoIsAtWork() {
        assertNull(teamHomeState(room(member("前端"), member("后端", "codex"))))
        assertEquals("前端 在做", teamHomeState(room(member("前端", status = "running"), member("后端", "codex"))))
        assertEquals("the reader is waited for before anything else", "后端 等你确认",
            teamHomeState(room(member("前端", status = "running"), member("后端", "codex", status = "waiting"))))
        assertEquals("1 个请求等你决定", teamHomeState(room(member("前端"), held = listOf(TeamHeld("h1", "lead", "前端", "改标题", "delegate_off")))))
        val team = room(member("前端", status = "running"), member("后端", "codex"))
        content { ChatHomeRow(lead, "idle", false, true, {}, {}, {}, team = team) }
        compose.onNodeWithTag("home-team-${lead.key.encoded}", useUnmergedTree = true).assertIsDisplayed().assertContentDescriptionEquals("小组：前端、后端").assert(stated("前端 在做"))
        assertTrue("members at work are said where the conversation's own state would be", said("前端 在做"))
        // The conversation's own state comes first; one without a team has no mark.
        content { ChatHomeRow(lead, "inProgress", false, true, {}, {}, {}, team = team) }
        assertFalse(said("前端 在做"))
        content { ChatHomeRow(lead, "idle", false, true, {}, {}, {}) }
        assertFalse(exists("home-team-${lead.key.encoded}"))
    }

    @Test fun theDockHasADropForTheTeamAndACapsuleForEachMember() {
        var opened: String? = null
        var managed = 0
        val team = room(member("前端", status = "running", waiting = 2), member("后端", "codex", thread = "", status = "waiting"), member("评审", status = "failed", error = "agent_not_installed"))
        content { TeamDock(team, lead, onOpen = { opened = it.name }, onManage = { managed++ }) }
        listOf("前端", "后端", "评审").forEach { compose.onNodeWithTag("team-chip:$it").assertIsDisplayed().assertContentDescriptionEquals(it) }
        compose.onNodeWithTag("team-chip:前端").assert(stated("进行中"))
        compose.onNodeWithTag("team-chip:后端").assert(stated("等你确认"))
        assertTrue("what waits for a member at work is counted beside it", said("+2"))
        compose.onNodeWithTag("team-chip:后端").performClick()
        compose.runOnIdle { assertEquals("后端", opened) }
        // The team's own drop says how many are at it, and opens the team.
        compose.onNodeWithTag("team-manage").assertHasClickAction().assertContentDescriptionEquals("小组").assert(stated("2 位成员在做")).performClick()
        compose.runOnIdle { assertEquals(1, managed) }
        content { TeamDock(room(member("前端"), member("后端", "codex")), lead, onOpen = {}, onManage = {}) }
        compose.onNodeWithTag("team-manage").assert(stated("都空闲"))
    }

    @Test fun theDockFoldsIntoOneCapsuleWhenNothingIsUnderWayAndOpensAtATap() {
        var opened: String? = null
        var managed = 0
        var team by mutableStateOf(room(member("前端"), member("后端", "codex")))
        content { TeamDock(team, lead, onOpen = { opened = it.name }, onManage = { managed++ }) }
        // Folded: one thing to tap, which says what it is; the members under it answer no tap of their own.
        compose.onNodeWithTag("team-unfold").assertIsDisplayed().assertHasClickAction().assertContentDescriptionEquals("展开小组成员")
        compose.onNodeWithTag("team-chip:前端").assertIsNotEnabled()
        val folded = compose.onNodeWithTag("team-unfold").fetchSemanticsNode().boundsInRoot.width
        assertTrue("it is small: $folded", folded < compose.onNodeWithTag("team-strip").fetchSemanticsNode().boundsInRoot.width / 2)
        compose.onNodeWithTag("team-unfold").performClick()
        assertFalse(exists("team-unfold"))
        compose.onNodeWithTag("team-chip:后端").assertIsEnabled().performClick()
        compose.onNodeWithTag("team-manage").performClick()
        compose.runOnIdle { assertEquals("后端" to 1, opened to managed) }
        // Opened by the reader it stays open; it is folded again from the end of the row.
        compose.onNodeWithTag("team-shut").assertContentDescriptionEquals("收起小组成员").performClick()
        compose.onNodeWithTag("team-unfold").assertIsDisplayed()
        // It opens by itself when a member goes to work, and says who is at it if the reader folds it meanwhile.
        compose.runOnIdle { team = room(member("前端", status = "running"), member("后端", "codex")) }
        compose.waitForIdle()
        assertFalse(exists("team-unfold")); compose.onNodeWithTag("team-chip:前端").assertIsEnabled()
        compose.onNodeWithTag("team-shut").performClick()
        compose.onNodeWithTag("team-unfold").assert(stated("前端 在做"))
        // Something that waits to be decided keeps it open too.
        content { TeamDock(room(member("前端"), held = listOf(TeamHeld("h1", "lead", "前端", "改标题", "delegate_off"))), lead, onOpen = {}, onManage = {}) }
        assertFalse(exists("team-unfold"))
    }

    @Test fun whatIsAskedIsSeenToTravelInTheDockAndNothingMovesWithMotionOff() {
        compose.mainClock.autoAdvance = false
        motion = true
        val back = member("后端", "codex")
        var team by mutableStateOf(room(member("前端"), back))
        content { TeamDock(team, lead, onOpen = {}, onManage = {}) }
        frames(30)
        val rest = pixels("team-strip")
        frames(10)
        assertArrayEquals("with nobody at work the dock is still", rest, pixels("team-strip"))
        // 前端 is started by the lead: a droplet leaves the team's drop for it, and its own drop goes to work.
        compose.runOnIdle { team = room(member("前端", status = "running", asked = TeamAsked("d1", "lead", "做登录页", 1)), back) }
        frames(12)
        val flying = pixels("team-strip")
        assertTrue("something is on its way", flying.indices.count { flying[it] != rest[it] } > 150)
        frames(90)
        assertFalse("it opened out while a member works", exists("team-unfold"))
        // It ends; a droplet goes back to the pool, and a moment later the dock is folded and at rest as it was.
        compose.runOnIdle { team = room(member("前端", asked = TeamAsked("d1", "lead", "做登录页", 1)), back) }
        frames(60)
        assertFalse("it is not put away the instant the work ends", exists("team-unfold"))
        frames(260)
        assertTrue(exists("team-unfold"))
        assertArrayEquals("at rest again", rest, pixels("team-strip"))
        // With motion off the same change is told without anything flying or moving.
        motion = false
        team = room(member("前端"), back)
        content { TeamDock(team, lead, onOpen = {}, onManage = {}) }
        frames(6)
        compose.runOnIdle { team = room(member("前端", status = "running", asked = TeamAsked("d2", "后端", "接一下", 2)), back) }
        frames(6)
        val still = pixels("team-strip")
        frames(30)
        assertArrayEquals(still, pixels("team-strip"))
        compose.onNodeWithTag("team-chip:前端").assert(stated("进行中"))
    }

    private fun item(turn: String, id: String, type: String, text: String) = TimelineItem(turn, id, type, text, complete = true,
        raw = buildJsonObject { put("type", JsonPrimitive(type)); put("id", JsonPrimitive(id)); put("text", JsonPrimitive(text)) })
    private fun answer(key: String, text: String) = TranscriptRow(key, TranscriptKind.Answer, listOf(item("t1", key, "agentMessage", text)))
    private fun block(member: TeamMember, turn: String, ask: TeamAsk?, vararg rows: TranscriptRow, running: Boolean = false, status: String = "completed", at: Long = 1, took: Long? = 30_000) =
        TeamBlock("team:${member.name}:$turn", member, member.key("pc"), turn, at, ask, false, null, rows.toList(), running, if (running) "" else status, took.takeUnless { running })

    @Test fun aMembersTurnReadsInTheConversationWithWhoIsSpeakingAndWhoAsked() {
        val front = member("前端", status = "running")
        var tapped: String? = null
        val done = block(front, "t1", TeamAsk("d1", "后端", "前端", "@前端 接一下"), answer("answer", "登录页做好了"))
        content { TeamBlockView(done, NativeTimeline(), emptySet(), true, {}, {}, onMember = { tapped = it.name }) }
        compose.onNodeWithTag(done.key).assertIsDisplayed()
        assertTrue(said("前端")); assertTrue(said("Claude Code")); assertTrue(said("后端 叫的")); assertTrue("how long it took", said("30 秒"))
        assertFalse("an ordinary turn says nothing of reviewing", exists("team-review:前端"))
        // What it answered is rendered off the main thread, and is on the page a moment after its row is.
        compose.waitUntil(5_000) { written("登录页做好了") }
        assertTrue(exists("team-row:answer"))
        assertFalse("it has answered: nothing says it is still at it", exists("team-working:前端"))
        compose.onNodeWithTag("team-speaker:前端").assert(stated("已完成")).performClick()
        compose.runOnIdle { assertEquals("前端", tapped) }
        // At work with nothing to show yet, it says so; waiting on the reader, it says that instead.
        content { TeamBlockView(done.copy(rows = emptyList(), running = true, ask = null), NativeTimeline(), emptySet(), true, {}, {}, onMember = {}) }
        compose.onNodeWithTag("team-working:前端").assertIsDisplayed()
        compose.onNodeWithTag("team-speaker:前端").assert(stated("进行中"))
        assertTrue(said("正在工作")); assertFalse(said("后端 叫的"))
        content { TeamBlockView(done.copy(rows = emptyList(), running = true, member = member("前端", status = "waiting")), NativeTimeline(), emptySet(), true, {}, {}, onMember = {}) }
        assertTrue(said("等你确认"))
        // Stopped before it answered, it says so; so does one that failed.
        content { TeamBlockView(done.copy(rows = emptyList(), status = "interrupted"), NativeTimeline(), emptySet(), true, {}, {}, onMember = {}) }
        compose.onNodeWithTag("team-ended:前端").assertIsDisplayed()
        assertTrue(said("已停止")); assertFalse(exists("team-working:前端"))
        content { TeamBlockView(done.copy(rows = emptyList(), status = "failed"), NativeTimeline(), emptySet(), true, {}, {}, onMember = {}) }
        assertTrue(said("没有完成"))
        content { TeamBlockView(done.copy(status = "interrupted"), NativeTimeline(), emptySet(), true, {}, {}, onMember = {}) }
        assertFalse("it answered before it was stopped", exists("team-ended:前端"))
        // What was just said to members stands where a message of the reader's does, with whom it is for.
        content { TeamSendingView(TeamOutgoing("o1", lead.key, "@前端 @后端 开始", 1, listOf("前端", "后端")), room(front, member("后端", "codex"))) }
        compose.onNodeWithTag("team-sending:o1").assertIsDisplayed()
        assertTrue(said("@前端 @后端 开始")); assertTrue(said("正在叫 前端、后端"))
        assertFalse(exists("team-sending-failed:o1"))
        // None of them could be started: it says so, and is said again or taken back from where it stands.
        val asked = mutableListOf<String>()
        content { TeamSendingView(TeamOutgoing("o2", lead.key, "@后端 出接口", 1, listOf("后端"), failed = true), room(front, member("后端", "codex")),
            onRetry = { asked += "retry" }, onForget = { asked += "forget" }) }
        assertTrue(said("@后端 出接口")); assertTrue(said("没有叫到 后端")); assertFalse(said("正在叫 后端"))
        compose.onNodeWithTag("team-sending-retry:o2").performClick()
        compose.onNodeWithTag("team-sending-forget:o2").performClick()
        compose.runOnIdle { assertEquals(listOf("retry", "forget"), asked.toList()) }
    }

    @Test fun aTurnIsReadInBriefWhileOthersWorkBesideItAndInFullWhenTheReaderOpensIt() {
        val front = member("前端", status = "running")
        val step = TranscriptRow("step", TranscriptKind.Commentary, listOf(item("t1", "s1", "agentMessage", "先看一下现有页面")))
        val latest = TranscriptRow("latest", TranscriptKind.Commentary, listOf(item("t1", "s2", "agentMessage", "正在改按钮")))
        val working = block(front, "t1", TeamAsk("d1", "user", "前端", "@前端 @后端 开始", chain = "c1"), step, latest, running = true)
        val round = TeamRound("c1", listOf(working, block(member("后端", "codex"), "t2", TeamAsk("d1", "user", "后端", "@前端 @后端 开始", chain = "c1"), running = true)))
        // Beside others, a turn under way shows only what it is at now; alone it shows all of it.
        assertTrue(teamFolded(working, round, emptySet())); assertFalse(teamFolded(working, null, emptySet()))
        assertFalse("one that is over is read in full", teamFolded(working.copy(running = false), round, emptySet()))
        var expansions by mutableStateOf(emptySet<String>())
        val toggle: (String) -> Unit = { key -> expansions = if (key in expansions) expansions - key else expansions + key }
        content { TeamBlockView(working, NativeTimeline(), expansions, true, toggle, {}, onMember = {}, round = round) }
        compose.waitUntil(5_000) { exists("team-row:latest") }
        assertFalse(exists("team-row:step"))
        compose.onNodeWithTag("team-fold:前端").assertContentDescriptionEquals("展开").performClick()
        compose.waitUntil(5_000) { exists("team-row:step") }
        compose.runOnIdle { assertEquals(setOf("team-open:${working.key}"), expansions) }
        compose.onNodeWithTag("team-fold:前端").assertContentDescriptionEquals("收起").performClick()
        compose.runOnIdle { assertEquals("back to how it is usually shown: nothing is kept", emptySet<String>(), expansions) }
        // Over, it is in full; shut by the reader it is how its answer begins, and opens again.
        val over = working.copy(running = false, rows = listOf(step, answer("done", "按钮改好了，登录页可以用了")), status = "completed", elapsedMs = 42_000)
        compose.runOnIdle { expansions = emptySet() }
        content { TeamBlockView(over, NativeTimeline(), expansions, true, toggle, {}, onMember = {}, round = round) }
        compose.waitUntil(5_000) { exists("team-row:done") }
        assertFalse(exists("team-brief:前端"))
        compose.onNodeWithTag("team-fold:前端").performClick()
        compose.runOnIdle { assertEquals(setOf("team-shut:${over.key}"), expansions) }
        compose.waitUntil(5_000) { exists("team-brief:前端") }
        compose.onNodeWithTag("team-brief:前端").assertTextEquals("按钮改好了，登录页可以用了")
        compose.onNodeWithTag("team-fold:前端").performClick()
        compose.runOnIdle { assertEquals(emptySet<String>(), expansions) }
    }

    @Test fun aRoundOfSeveralPartsWhereItBeginsAndComesTogetherWhereItEnds() {
        val front = member("前端", status = "running"); val back = member("后端", "codex")
        val ask = { name: String -> TeamAsk("d1", "user", name, "@前端 @后端 开始", chain = "c1") }
        val a = block(front, "t1", ask("前端"), answer("a", "页面好了"), at = 1_000, took = 20_000)
        val b = block(back, "t2", ask("后端"), running = true, at = 2_000)
        var round by mutableStateOf(TeamRound("c1", listOf(a, b)))
        var folded = 0; var stopped = 0
        content { TeamRoundHead(round, "Codex", false, false, null, true, {}, onFold = { folded++ }, onStop = { stopped++ }) }
        compose.onNodeWithTag("team-round:c1").assertIsDisplayed()
        assertTrue(said("前端、后端")); assertTrue(said("1 位在做，1 位做完了"))
        compose.onNodeWithTag("team-round-fold:c1").assert(stated("已展开")).performClick()
        compose.onNodeWithTag("team-round-stop:c1").assertContentDescriptionEquals("停止这一轮").performClick()
        compose.runOnIdle { assertEquals(1 to 1, folded to stopped) }
        compose.runOnIdle { round = TeamRound("c1", listOf(a.copy(running = true), b)) }
        compose.waitUntil(5_000) { said("2 位都在做") }
        // Over and folded away, the head says how many took part and how long it all took.
        val done = TeamRound("c1", listOf(a, b.copy(running = false, status = "completed", elapsedMs = 40_000)))
        content { TeamRoundHead(done, "Codex", true, false, null, true, {}, onFold = {}, onStop = {}) }
        compose.onNodeWithTag("team-round-fold:c1").assert(stated("已收起"))
        assertTrue(said("2 位成员 · 用时 41 秒")); assertFalse("nothing is at work: there is nothing to stop", exists("team-round-stop:c1"))
        // One the lead gave out says so.
        content { TeamRoundHead(TeamRound("c2", listOf(a.copy(ask = TeamAsk("d2", "lead", "前端", "做", chain = "c2")), b.copy(ask = TeamAsk("d2", "lead", "后端", "做", chain = "c2")))),
            "Claude Code", false, false, null, true, {}, onFold = {}, onStop = {}) }
        assertTrue(said("Claude Code 派给 前端、后端"))

        // Where it ends: how it went, and what can be done next while nothing has been said since.
        val asked = mutableListOf<String>()
        content { TeamRoundTail(done, false, listOf(TeamNext("让 评审 评审", PocketIcons.Checklist, "team-next-review", false) { asked += "review" },
            TeamNext("让 Codex 汇总", PocketIcons.AutoAwesome, "team-next-sum", false) { asked += "sum" })) }
        compose.onNodeWithTag("team-round-result:c1").assertTextEquals("2 位都做完了 · 用时 41 秒")
        compose.onNodeWithTag("team-next-review").assertHasClickAction().performClick()
        compose.onNodeWithTag("team-next-sum").performClick()
        compose.runOnIdle { assertEquals(listOf("review", "sum"), asked.toList()) }
        content { TeamRoundTail(TeamRound("c1", listOf(a, b.copy(running = false, status = "failed", elapsedMs = 5_000))), false, emptyList()) }
        compose.onNodeWithTag("team-round-result:c1").assertTextEquals("后端 没有做完 · 用时 20 秒")
        assertFalse(exists("team-next-review"))
        // Where the lead's members hand back to it, nobody wrote anything: it is said, not shown as a message.
        content { TeamConcludeMark(room(front, back), "Codex", "codex", false) }
        compose.onNodeWithTag("team-conclude").assertIsDisplayed()
        assertTrue(said("成员做完了，交回给 Codex 汇总"))
    }

    @Test fun whatCanBeDoneNextDependsOnHowTheRoundWent() {
        val repo = (compose.activity.application as dev.codexpocket.app.PocketApplication).repository
        val front = member("前端"); val back = member("后端", "codex"); val reviewer = member("评审", brief = "负责审阅改动")
        val team = room(front, back, reviewer)
        val ask = { name: String -> TeamAsk("d1", "user", name, "开始", chain = "c1") }
        val both = TeamRound("c1", listOf(block(front, "t1", ask("前端"), answer("a", "好了")), block(back, "t2", ask("后端"), answer("b", "好了"))))
        fun tags(round: TeamRound, s: PocketState = state(listOf(team)), of: TeamRoom = team) = compose.runOnIdle { teamNext(s, of, round, "Codex", repo).map { it.tag } }
        fun labels(round: TeamRound) = compose.runOnIdle { teamNext(state(listOf(team)), team, round, "Codex", repo).map { it.label } }
        assertEquals(listOf("team-next-review", "team-next-sum"), tags(both))
        assertEquals(listOf("让 评审 审一下", "让 Codex 汇总"), labels(both))
        // One that did not finish can be tried again; a computer that takes neither offers only what the reader can send themselves.
        val broken = TeamRound("c1", listOf(both.blocks[0], both.blocks[1].copy(status = "failed")))
        assertEquals(listOf("team-next-again:后端", "team-next-review", "team-next-sum"), tags(broken))
        assertEquals(listOf("team-next-sum"), tags(both, state(listOf(team), ops = false)))
        // Nobody is there to review but those whose work it is: no review is offered. What the lead gave out, it sums up itself.
        assertEquals(listOf("team-next-sum"), tags(both, of = room(front, back)))
        val given = TeamRound("c2", both.blocks.map { it.copy(ask = it.ask!!.copy(by = "lead")) })
        assertEquals(listOf("team-next-review"), tags(given))
        // A review that found something to fix: whose work it was is asked to put it right; one that passed asks nothing more.
        val finding = "::code-comment{title=\"按钮不发请求\" body=\"加上 fetch\" file=\"index.html\" start=3 priority=1}"
        fun reviewed(verdict: String) = TeamRound("c3", listOf(block(reviewer, "t3", TeamAsk("d3", "user", "评审", "审一下", chain = "c3", intent = "review", of = listOf("前端", "后端")),
            answer("r", "$finding\n\n::review{verdict=\"$verdict\"}"))))
        assertEquals(listOf("team-next-fix:前端", "team-next-fix:后端"), tags(reviewed("changes")))
        assertEquals(listOf("让 前端 按意见改", "让 后端 按意见改"), labels(reviewed("changes")))
        assertEquals("passed, with something still worth doing", listOf("team-next-fix:前端", "team-next-fix:后端"), tags(reviewed("pass")))
        val clean = TeamRound("c4", listOf(block(reviewer, "t4", TeamAsk("d4", "user", "评审", "审一下", chain = "c4", intent = "review", of = listOf("前端")), answer("p", "没有问题。\n\n::review{verdict=\"pass\"}"))))
        assertEquals(emptyList<String>(), tags(clean))
    }

    @Test fun aReviewSaysWhatItCameToBesideWhoGaveIt() {
        val reviewer = member("评审", brief = "负责审阅改动")
        val finding = "::code-comment{title=\"按钮不发请求\" body=\"加上 fetch\" file=\"index.html\" start=3 priority=1}"
        val ask = TeamAsk("d3", "user", "评审", "审一下", chain = "c3", intent = "review", of = listOf("前端"))
        content { TeamBlockView(block(reviewer, "t3", ask, answer("r", "看过了。\n\n$finding\n\n::review{verdict=\"changes\"}")), NativeTimeline(), emptySet(), true, {}, {}, onMember = {}) }
        compose.onNodeWithTag("team-review:评审", useUnmergedTree = true).assertIsDisplayed()
        compose.onNodeWithTag("team-verdict:评审", useUnmergedTree = true).assertIsDisplayed()
        assertTrue(said("要改 1 处")); assertTrue("whose work it is of", said("前端 的改动"))
        // Its findings are the cards a review's are, and the line that says its verdict is not shown as words.
        compose.waitUntil(5_000) { exists("code-comment-group") }
        assertTrue(said("按钮不发请求")); assertFalse(compose.onAllNodesWithText("::review", substring = true, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty())
        content { TeamBlockView(block(reviewer, "t4", ask, answer("p", "没有问题。\n\n::review{verdict=\"pass\"}")), NativeTimeline(), emptySet(), true, {}, {}, onMember = {}) }
        assertTrue(said("通过"))
        // Under way, nothing is said of how it will come out.
        content { TeamBlockView(block(reviewer, "t5", ask.copy(of = emptyList()), running = true), NativeTimeline(), emptySet(), true, {}, {}, onMember = {}) }
        assertFalse(exists("team-verdict:评审")); assertTrue(said("正在评审")); assertTrue(said("大家的改动"))
    }

    private fun model(id: String, name: String) = NativeModel(id, id, name, "", emptyList(), "", false, false)
    private fun picture(name: String) = compose.runOnIdle {
        val image = android.graphics.Bitmap.createBitmap(view.width, view.height, android.graphics.Bitmap.Config.ARGB_8888)
        view.draw(android.graphics.Canvas(image))
        java.io.File("build/reports/team/$name.png").also { it.parentFile.mkdirs() }.outputStream().use {
            image.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)
        }
        image.recycle()
    }

    @Test fun aNewMemberChoosesFromItsOwnAgentsModelsAndSwitchingAgentDropsThePin() {
        var saved: List<TeamRole>? = null
        val asked = mutableListOf<String>()
        val s = state().let { it.copy(capabilities = it.capabilities + TeamModelsCapability) }
        content { TeamPanel(s, null, {}, TeamActions(save = { roles, _ -> saved = roles }, models = { agent, name ->
            assertNull(name); asked += agent
            if (agent == CodexAgent) listOf(model("gpt", "Codex model")) else listOf(model("opus", "Opus"))
        })) }
        fun tap(tag: String) = compose.onNodeWithTag(tag).performScrollTo().performClick()
        tap("team-quick:前端"); tap("team-role:前端")
        compose.runOnIdle { assertTrue(asked.isEmpty()) }
        tap("team-role-model"); tap("team-model:gpt")
        compose.onNodeWithTag("team-role-model").assertTextContains("gpt")
        tap("team-role-agent:claude")
        compose.onNodeWithTag("team-role-model").assertTextContains("默认模型")
        tap("team-role-model"); assertFalse(exists("team-model:gpt")); tap("team-model:opus")
        picture("editor")
        tap("team-role-done"); tap("team-save")
        compose.runOnIdle {
            assertEquals(listOf("codex", "claude"), asked)
            assertEquals(TeamRole("前端", "claude", "opus", TeamPresets.first().brief), saved?.single())
        }
    }

    @Test fun changingAWorkingMembersModelCanBeRetriedAndDoesNotTouchOtherMembers() {
        val front = member("前端", status = "running").copy(model = "sonnet")
        val other = member("后端", "codex", "b").copy(model = "gpt")
        val original = state(listOf(room(front, other)))
        var s by mutableStateOf(original.copy(capabilities = original.capabilities + TeamModelsCapability))
        var reads = 0
        val saved = mutableListOf<List<TeamRole>>()
        content { TeamPanel(s, "前端", {}, TeamActions(save = { roles, _ -> saved += roles }, models = { agent, name ->
            assertEquals("claude", agent); assertEquals("前端", name)
            if (++reads == 1) throw AgentUnavailableException("Claude Code", AgentUnavailableException.AuthRequired)
            listOf(model("sonnet", "Sonnet"), model("opus", "Opus"))
        })) }
        fun tap(tag: String) = compose.onNodeWithTag(tag).performScrollTo().performClick()
        tap("team-member-model")
        compose.onNodeWithTag("team-model-retry").assertTextContains("Claude Code 还没有登录，请先在电脑上登录")
        assertTrue(saved.isEmpty()); tap("team-model-retry")
        compose.onNodeWithTag("team-model:sonnet").assertIsSelected().assertIsDisplayed()
        assertTrue(said("下一轮生效")); picture("member-menu")
        tap("team-model:opus")
        compose.runOnIdle { assertEquals(listOf(front.role.copy(model = "opus"), other.role), saved.single()) }
        tap("team-member-model"); tap("team-model-auto")
        compose.runOnIdle { assertEquals(listOf(front.role.copy(model = null), other.role), saved.last()); s = s.copy(online = false) }
        compose.onNodeWithTag("team-member-model").assertIsNotEnabled()
        compose.runOnIdle { s = original }
        compose.onNodeWithTag("team-member-model").assertIsNotEnabled()
        assertEquals(3, reads)
    }

    @Test fun aMemberBeingEditedIsFollowedByNameWhileTheRosterChangesElsewhere() {
        val front = member("前端"); val back = member("后端", "codex", "b")
        var s by mutableStateOf(state(listOf(room(front, back))))
        val saved = mutableListOf<List<TeamRole>>()
        content { TeamPanel(s, "后端", {}, TeamActions(save = { roles, _ -> saved += roles })) }
        compose.onNodeWithTag("team-member-part").performScrollTo().performClick()
        compose.onNodeWithTag("team-role-brief").performScrollTo().performTextReplacement("出接口")
        // Another phone puts someone ahead of it: what is saved is still 后端's, and 前端 is left as it was.
        compose.runOnIdle { s = state(listOf(room(member("测试", "codex", ""), front, back))) }
        compose.onNodeWithTag("team-role-done").performScrollTo().performClick()
        compose.runOnIdle { assertEquals(listOf(TeamRole("测试", "codex", null, "只改 web/ 目录"), front.role, back.role.copy(brief = "出接口")), saved.single()) }
        // Taken out elsewhere while it is being edited, there is nothing left to change, and nothing is saved over the roster.
        compose.onNodeWithTag("team-member-part").performScrollTo().performClick()
        compose.onNodeWithTag("team-role-editor").assertIsDisplayed()
        compose.runOnIdle { s = state(listOf(room(front))) }
        compose.waitUntil(5_000) { !exists("team-role-editor") }
        assertEquals(1, saved.size)
    }

    @Test fun aTeamIsSeatedFromThePartsATeamOftenHasOrNamedFreely() {
        var saved: List<TeamRole>? = null
        var forgotten: String? = null
        val kit = TeamTemplate("t1", "全栈小组", "D:/work", listOf(TeamRole("前端", "claude"), TeamRole("测试")))
        content { TeamPanel(state(templates = listOf(kit)), null, {}, TeamActions(save = { members, _ -> saved = members }, forget = { forgotten = it })) }
        compose.onNodeWithTag("team-sheet").assertIsDisplayed()
        compose.onNodeWithTag("team-save").performScrollTo().assertIsNotEnabled()
        // A part a team often has is in at a tap, played by whoever leads here, and out again at another.
        compose.onNodeWithTag("team-quick:前端").performClick()
        compose.onNodeWithTag("team-role:前端").assertIsDisplayed()
        compose.onNodeWithTag("team-quick:后端").performClick()
        compose.onNodeWithTag("team-quick:后端").performClick()
        assertFalse(exists("team-role:后端"))
        // One named freely: its name is checked before the computer is asked.
        compose.onNodeWithTag("team-add").performScrollTo().performClick()
        compose.onNodeWithTag("team-role-editor").assertIsDisplayed()
        compose.onNodeWithTag("team-role-done").performScrollTo().assertIsNotEnabled()
        compose.onNodeWithTag("team-role-name").performTextInput("前端")
        compose.onNodeWithTag("team-role-problem").assertTextEquals("已经有叫这个名字的成员")
        compose.onNodeWithTag("team-role-name").performTextReplacement("后 端")
        compose.onNodeWithTag("team-role-problem").assertTextEquals("名字里不能有空格、@ 和标点")
        compose.onNodeWithTag("team-role-name").performTextReplacement("数据")
        compose.onNodeWithTag("team-role-agent:claude").performScrollTo().performClick()
        compose.onNodeWithTag("team-role-done").performScrollTo().assertIsEnabled().performClick()
        compose.onNodeWithTag("team-role:数据").assertIsDisplayed()
        // A tap on one seated changes it; a part's own words come with its name.
        compose.onNodeWithTag("team-role:数据").performClick()
        compose.onNodeWithTag("team-preset:测试").performClick()
        compose.onNodeWithTag("team-role-name").assertTextContains("测试")
        compose.onNodeWithTag("team-role-done").performScrollTo().performClick()
        compose.onNodeWithTag("team-save").performScrollTo().assertIsEnabled().performClick()
        compose.runOnIdle {
            assertEquals(listOf("前端" to "codex", "测试" to "claude"), saved?.map { it.name to it.agent })
            assertEquals(TeamPresets.first().brief, saved?.first()?.brief); assertEquals(TeamPresets[2].brief, saved?.last()?.brief)
        }
        // A team kept before is taken as it is, and can be forgotten.
        compose.onNodeWithTag("team-template:t1").performScrollTo().performClick()
        compose.onNodeWithTag("team-save").performScrollTo().performClick()
        compose.runOnIdle { assertEquals(listOf("前端" to "claude", "测试" to "codex"), saved?.map { it.name to it.agent }) }
        compose.onNodeWithContentDescription("删除常用小组 全栈小组").performScrollTo().performClick()
        compose.runOnIdle { assertEquals("t1", forgotten) }
    }

    @Test fun theSheetShowsTheTeamAtAGlanceWithWhatWaitsToBeDecidedAndTheRulesItWorksBy() {
        val team = room(member("前端", status = "running", asked = TeamAsked("d1", "lead", "把登录按钮接到 POST /login", 1), queued = listOf(TeamQueued("q1", "后端", "再接一下"))),
            member("后端", "codex", said = TeamSaid("接口写好了，在 api.txt", 2)), member("评审", thread = "", brief = ""),
            held = listOf(TeamHeld("h1", "后端", "前端", "顺手把样式也改了", "relay_off")), rules = TeamRules(relay = false))
        val asked = mutableListOf<String>()
        var rules: TeamRules? = null
        var kept: Triple<String, List<String>, String?>? = null
        var saved: List<TeamRole>? = null
        var s by mutableStateOf(state(listOf(team)))
        content { TeamPanel(s, null, { asked += "dismiss" }, TeamActions(save = { members, _ -> saved = members }, rules = { rules = it; null },
            keep = { name, roles, cwd -> kept = Triple(name, roles.map { it.name }, cwd) }, stop = { asked += "stop:$it" }, held = { id, start -> asked += "held:$id:$start" })) }
        compose.onNodeWithTag("team-sheet").assertIsDisplayed()
        // Each member says what it is at: what it was asked, what it last said, or that it has not been called.
        listOf("前端", "后端", "评审").forEach { compose.onNodeWithTag("team-role:$it").assertIsDisplayed() }
        assertTrue(said("把登录按钮接到 POST /login")); assertTrue(said("接口写好了，在 api.txt")); assertTrue(said("还没有叫过它")); assertTrue(said("+1"))
        compose.onNodeWithTag("team-lane-stop:前端").assertContentDescriptionEquals("停止 前端").performClick()
        compose.runOnIdle { assertEquals(listOf("stop:前端"), asked.toList()) }
        assertFalse("one at work is not all of them", exists("team-stop-all"))
        // What one of the team asked and was not started is the reader's to decide.
        compose.onNodeWithTag("team-held:h1").performScrollTo().assertIsDisplayed()
        assertTrue(said("后端 想叫 前端")); assertTrue(said("顺手把样式也改了")); assertTrue(said("成员互相叫已关闭"))
        compose.onNodeWithTag("team-held-start:h1").performClick()
        compose.onNodeWithTag("team-held-drop:h1").performClick()
        compose.runOnIdle { assertEquals(listOf("stop:前端", "held:h1:true", "held:h1:false"), asked.toList()) }
        // The rules are kept the moment they are changed.
        compose.onNodeWithTag("team-rule-relay").performScrollTo().assertIsOff().performClick()
        compose.runOnIdle { assertEquals(TeamRules(relay = true), rules) }
        compose.onNodeWithTag("team-rule-delegate").assertIsOn(); compose.onNodeWithTag("team-rule-conclude").assertIsOn()
        compose.onNodeWithTag("team-depth:3").performScrollTo().performClick()
        compose.runOnIdle { assertEquals(TeamRules(relay = true, depth = 3), rules) }
        // Kept as it stands, under a name, for the project it is in.
        compose.onNodeWithTag("team-keep").performScrollTo().performClick()
        compose.onNodeWithTag("team-keep-name").performTextInput("登录页小组")
        compose.onNodeWithTag("team-keep-save").performClick()
        compose.runOnIdle { assertEquals(Triple("登录页小组", listOf("前端", "后端", "评审"), "D:/work"), kept) }
        // Taken out of its conversation only after it is asked again.
        compose.onNodeWithTag("team-leave").performScrollTo().performClick()
        compose.runOnIdle { assertNull(saved) }
        compose.onNodeWithText("解散").performClick()
        compose.runOnIdle { assertEquals(emptyList<TeamRole>(), saved); assertEquals("dismiss", asked.last()) }
        // A computer that keeps no rules shows none; two at work can be stopped together.
        compose.runOnIdle { s = state(listOf(room(member("前端", status = "running"), member("后端", "codex", status = "starting"))), ops = false) }
        compose.waitForIdle()
        assertFalse(exists("team-rules"))
        compose.onNodeWithTag("team-stop-all").performScrollTo().performClick()
        compose.runOnIdle { assertEquals("stop:null", asked.last()) }
    }

    @Test fun aMembersPageHasAllThereIsToDoAboutItAndTheMembersAreSwitchedBetweenAtTheTop() {
        val front = member("前端", status = "running", asked = TeamAsked("d1", "user", "@前端 做登录页", 1), said = TeamSaid("上次把首页做完了", 0),
            queued = listOf(TeamQueued("q1", "后端", "再接一下"), TeamQueued("q2", "lead", "改标题")))
        val back = member("后端", "codex", thread = "b", status = "failed", error = "turn_failed", asked = TeamAsked("d2", "前端", "出接口", 2))
        val reviewer = member("评审", thread = "", brief = "")
        val done = mutableListOf<String>()
        var s by mutableStateOf(state(listOf(room(front, back, reviewer))))
        content { TeamPanel(s, "前端", { done += "dismiss" }, TeamActions(mention = { done += "mention:$it" }, stop = { done += "stop:$it" }, again = { done += "again:$it" },
            unqueue = { name, id -> done += "unqueue:$name:$id" }, reset = { done += "reset:$it" }, review = { who, of -> done += "review:$who:$of" }, open = { done += "open:${it.name}" },
            save = { members, _ -> done += "save:${members.map { it.name }}" })) }
        compose.onNodeWithTag("team-member").assertIsDisplayed()
        compose.onNodeWithTag("team-switch:前端").assertIsSelected()
        assertTrue(said("Claude Code")); assertTrue(said("进行中")); assertTrue(said("只改 web/ 目录"))
        // What it is at and what it last said, in the words they were said in.
        assertTrue(said("你 让它做")); assertTrue(said("@前端 做登录页")); assertTrue(said("它上次说")); assertTrue(said("上次把首页做完了"))
        compose.onNodeWithTag("team-member-stop").performScrollTo().performClick()
        compose.onNodeWithTag("team-member-mention").performScrollTo().performClick()
        compose.runOnIdle { assertEquals(listOf("stop:前端", "mention:前端", "dismiss"), done.toList()); done.clear() }
        // What waits for it can be dropped, one thing or all of it.
        assertTrue(said("排着队的 2 件")); assertTrue(said("后端 叫的")); assertTrue(said("Codex 叫的"))
        compose.onNodeWithTag("team-queued-drop:q1").performScrollTo().performClick()
        compose.onNodeWithTag("team-queue-clear").performScrollTo().performClick()
        compose.runOnIdle { assertEquals(listOf("unqueue:前端:q1", "unqueue:前端:null"), done.toList()); done.clear() }
        // Its work is reviewed by whoever is there to review; at work it cannot be given a new conversation.
        compose.onNodeWithTag("team-member-review").performScrollTo().assertIsEnabled().performClick()
        compose.runOnIdle { assertEquals(listOf("review:评审:[前端]", "dismiss"), done.toList()); done.clear() }
        compose.onNodeWithTag("team-member-reset").performScrollTo().assertIsNotEnabled()
        compose.onNodeWithTag("team-member-open").performScrollTo().assertIsEnabled().performClick()
        compose.runOnIdle { assertEquals(listOf("open:前端", "dismiss"), done.toList()); done.clear() }

        // Another member is a tap away: one that failed says why, and can be tried again or given a new conversation.
        compose.onNodeWithTag("team-switch:后端").performScrollTo().assert(stated("没有启动")).performClick()
        compose.waitUntil(5_000) { said("上一轮没有完成") }
        compose.onNodeWithTag("team-switch:后端").assertIsSelected()
        compose.onNodeWithTag("team-member-failure").assertTextEquals("上一轮没有完成")
        assertFalse(exists("team-member-stop")); assertTrue(said("上次 前端 让它做"))
        compose.onNodeWithTag("team-member-again").assertTextContains("重试").performClick()
        compose.onNodeWithTag("team-member-reset").performScrollTo().assertIsEnabled().performClick()
        compose.runOnIdle { assertEquals("asked again before anything is done", listOf("again:后端"), done.toList()) }
        compose.onNodeWithText("换新对话").performClick()
        compose.runOnIdle { assertEquals(listOf("again:后端", "reset:后端"), done.toList()); done.clear() }
        // The one that reviews is asked to review everyone's; never called, it has no conversation to open.
        compose.onNodeWithTag("team-switch:评审").performScrollTo().performClick()
        compose.waitUntil(5_000) { said("让 评审 评审大家的改动") }
        compose.onNodeWithTag("team-member-open").performScrollTo().assertIsNotEnabled()
        assertFalse(exists("team-member-again"))
        compose.onNodeWithTag("team-member-review").performScrollTo().performClick()
        compose.runOnIdle { assertEquals(listOf("review:评审:[]", "dismiss"), done.toList()); done.clear() }
        // Its part is changed where it stands, and it is taken out of the team from there.
        compose.onNodeWithTag("team-member-part").performScrollTo().performClick()
        compose.onNodeWithTag("team-role-editor").assertIsDisplayed()
        compose.onNodeWithTag("team-role-brief").performScrollTo().performTextInput("只读代码")
        compose.onNodeWithTag("team-role-done").performScrollTo().performClick()
        compose.runOnIdle { assertEquals(listOf("save:[前端, 后端, 评审]"), done.toList()); done.clear() }
        compose.onNodeWithTag("team-member-part").performScrollTo().performClick()
        compose.onNodeWithTag("team-role-remove").performScrollTo().performClick()
        compose.runOnIdle { assertEquals(listOf("save:[前端, 后端]"), done.toList()); done.clear() }
        // Back at the team as a whole; a member is added from the end of the row.
        compose.onNodeWithTag("team-switch-all").performScrollTo().performClick()
        compose.waitUntil(5_000) { exists("team-sheet") }
        compose.onNodeWithTag("team-add").performScrollTo().performClick()
        compose.onNodeWithTag("team-role-editor").assertIsDisplayed()
        // A computer that takes none of the rest offers only what it always did.
        compose.runOnIdle { s = state(listOf(room(front.copy(status = "idle"), back)), ops = false) }
        content { TeamPanel(s, "前端", {}, TeamActions()) }
        assertFalse(exists("team-member-again")); assertFalse(exists("team-member-reset")); assertFalse(exists("team-member-review"))
        assertTrue(exists("team-member-mention")); assertTrue(exists("team-member-open"))
    }

    @Test fun theConversationMenuLeadsToTheTeamWhereTheComputerKeepsTeams() {
        var s by mutableStateOf(state())
        var asked = 0
        content { ConversationPanel(s, (compose.activity.application as dev.codexpocket.app.PocketApplication).repository, null, {}, {}, onCollab = {}, onTeam = { asked++ }) }
        compose.onNodeWithTag("conversation-menu-team").performScrollTo().assertIsEnabled().performClick()
        compose.runOnIdle { assertEquals(1, asked) }
        assertTrue(said("加几个成员，在这条对话里用 @ 叫他们干活"))
        assertFalse("a task is given to a member, in this conversation", exists("conversation-menu-delegate")); assertTrue(exists("conversation-menu-handoff"))
        // Seated, the entry names who is in it.
        compose.runOnIdle { s = state(listOf(room(member("前端"), member("后端", "codex", thread = "")))) }
        compose.waitForIdle()
        assertTrue(said("前端、后端"))
        // Not reached, it waits and says why; an older computer keeps no teams and has the task given out instead.
        compose.runOnIdle { s = state().copy(online = false) }
        compose.waitForIdle()
        compose.onNodeWithTag("conversation-menu-team").performScrollTo().assertIsNotEnabled()
        compose.runOnIdle { s = state().copy(capabilities = setOf(AgentsCapability, CollabCapability)) }
        compose.waitForIdle()
        assertFalse(exists("conversation-menu-team")); assertTrue(exists("conversation-menu-delegate"))
    }

    private fun native(turn: String, id: String, type: String, body: kotlinx.serialization.json.JsonObjectBuilder.() -> Unit) =
        TimelineItem.from(turn, buildJsonObject { put("id", JsonPrimitive(id)); put("type", JsonPrimitive(type)); body() }, true)
    private fun words(turn: String, id: String, text: String) = native(turn, id, "userMessage") { put("content", kotlinx.serialization.json.buildJsonArray { add(buildJsonObject {
        put("type", JsonPrimitive("text")); put("text", JsonPrimitive(text)) }) }) }
    private fun chat(s: PocketState) {
        val repo = (compose.activity.application as dev.codexpocket.app.PocketApplication).repository
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            view = LocalView.current
            CompositionLocalProvider(LocalPocketGlass provides false, LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) {
                PocketBackdrop { ProvideMarkdownRendering { key(s.selected?.key) { ChatScreen(s, repo, {}, {}, {}, header = { ConversationHeader(s, {}, {}, {}) }) } } }
            }
        } } }
        compose.waitForIdle()
    }

    @Test fun aConversationInWhichOnlyMembersHaveSpokenShowsWhatTheySaid() {
        // A new conversation, a team seated in it, and a member addressed before anything was said to the lead itself.
        val front = member("前端")
        val asked = "<pocket-context kind=\"team\" dispatch=\"d1\" by=\"user\" member=\"前端\" from=\"x\" agent=\"user\" title=\"修复登录页\">\nYou are 「前端」.\n</pocket-context>\n\n@前端 做登录页"
        val said = listOf(words("t1", "u1", asked), native("t1", "m1", "agentMessage") { put("text", JsonPrimitive("登录页做好了")) })
        val own = NativeTimeline(said.associateByTo(linkedMapOf()) { it.key }, completedTurns = setOf("t1"), turns = mapOf("t1" to NativeTurnInfo("t1", status = "completed", startedAtMs = 5)))
        chat(state(listOf(room(front))).copy(conversationCached = true, memberTimelines = mapOf(front.key("pc") to own)))
        // Rows are projected off the main thread and shown once their layout has come to rest.
        compose.waitUntil(10_000) { exists("team-speaker:前端") }
        repeat(120) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
        assertTrue(exists("team-row:[\"t1\",\"m1\"]")); assertTrue(said("@前端 做登录页"))
        assertFalse("it is not an empty conversation", said("接下来做点什么？"))
        assertFalse("one member alone is no round: there is nothing to part or to come together", exists("team-round:d1"))
        // Shown, not only laid out: the member's mark is painted in its agent's colour.
        val drawn = pixels("team-speaker:前端").count { it == AgentLooks.Claude.toArgb() }
        assertTrue("the member's mark is on the page ($drawn)", drawn > 20)
    }

    @Test fun aRoundOfTwoIsReadInTheConversationUnderOneHeadAndFoldsAway() {
        val front = member("前端"); val back = member("后端", "codex", thread = "b").copy(store = "store")
        fun asked(name: String) = "<pocket-context kind=\"team\" dispatch=\"d1\" by=\"user\" member=\"$name\" from=\"x\" agent=\"user\" title=\"修复登录页\" chain=\"c1\" depth=\"0\">\nYou are 「$name」.\n</pocket-context>\n\n@前端 @后端 开始"
        fun own(turn: String, name: String, answer: String, at: Long) = NativeTimeline(listOf(words(turn, "u", asked(name)), native(turn, "m", "agentMessage") { put("text", JsonPrimitive(answer)) })
            .associateByTo(linkedMapOf()) { it.key }, completedTurns = setOf(turn), turns = mapOf(turn to NativeTurnInfo(turn, status = "completed", startedAtMs = at, completedAtMs = at + 20_000)))
        val s = state(listOf(room(front, back))).copy(conversationCached = true,
            memberTimelines = mapOf(front.key("pc") to own("ta", "前端", "页面好了", 1_000), back.key("pc") to own("tb", "后端", "接口好了", 2_000)))
        chat(s)
        compose.waitUntil(10_000) { exists("team-round:c1") && exists("team-speaker:后端") }
        repeat(120) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
        // The reader's words stand once, at the head; each member's turn under it; and where it ends says how it went.
        assertEquals(1, compose.onAllNodesWithText("@前端 @后端 开始", useUnmergedTree = true).fetchSemanticsNodes().size)
        assertTrue(exists("team-speaker:前端")); assertTrue(exists("team-row:[\"ta\",\"m\"]")); assertTrue(exists("team-row:[\"tb\",\"m\"]"))
        compose.onNodeWithTag("team-round-result:c1", useUnmergedTree = true).assertTextEquals("2 位都做完了 · 用时 21 秒")
        // Nothing has been said since: the lead can be asked to sum up, from where the round ends.
        assertTrue(exists("team-next-sum"))
        // Folded away (which is kept with the conversation's other folds), the round is its head.
        compose.onNodeWithTag("team-round-fold:c1").assertHasClickAction()
        chat(s.copy(draft = DraftEntity(lead.key, expansions = "[\"team-round-shut:c1\"]")))
        compose.waitUntil(10_000) { exists("team-round:c1") }
        repeat(60) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
        assertFalse(exists("team-speaker:前端")); assertFalse(exists("team-round-end:c1"))
        assertEquals(1, compose.onAllNodesWithText("@前端 @后端 开始", useUnmergedTree = true).fetchSemanticsNodes().size)
    }
}
