package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * A conversation's team, on the page: the strip of its members above the composer, what a tap on one says, the sheet
 * that seats the team, and a member's turn as it reads in the conversation it is a member of.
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
    private fun member(name: String, agent: String = "claude", thread: String = "a", status: String = "idle", error: String? = null, waiting: Int = 0, brief: String = "只改 web/ 目录") =
        TeamMember(name, agent, if (agent == "claude") "Claude Code" else "Codex", null, brief, if (thread.isEmpty()) "" else "claude-store", thread, status, null, error, waiting)
    private fun room(vararg members: TeamMember, notice: String? = null) = TeamRoom("r1", "store", "c", "codex", "Codex", "D:/work", "修复登录页", members.toList(), notice)
    private fun state(rooms: List<TeamRoom> = emptyList(), templates: List<TeamTemplate> = emptyList()) = PocketState(initialized = true, paired = true, online = true,
        computerId = "pc", computerName = "工作电脑", runtimes = listOf(codexRuntime, claudeRuntime), capabilities = setOf(AgentsCapability, CollabCapability, TeamCapability),
        chats = listOf(lead), selected = lead, conversationLoadState = ConversationLoadState.Ready, draft = DraftEntity(lead.key), teamRooms = rooms, teamTemplates = templates,
        agents = listOf(AgentInfo("claude", "Claude Code", installed = true, online = true, runtimeId = "claude-rt", configStoreId = "claude-store"),
            AgentInfo("goose", "Goose", installed = false, online = false)))

    private fun content(block: @Composable () -> Unit) {
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            CompositionLocalProvider(LocalPocketGlass provides false, LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) {
                PocketBackdrop { ProvideMarkdownRendering { Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) { block() } } }
            }
        } } }
        compose.waitForIdle()
    }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
    private fun said(text: String) = compose.onAllNodesWithText(text, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    @Test fun aMemberSaysHowItStandsInAWordAndWhyItCouldNotBegin() {
        assertEquals(listOf("空闲", "正在开始", "进行中", "等你确认", "没有启动"), listOf("idle", "starting", "running", "waiting", "failed").map { teamStatus(member("前端", status = it)) })
        assertNull(teamFailure(member("前端")))
        assertEquals("电脑上未安装 Claude Code", teamFailure(member("前端", error = "agent_not_installed")))
        assertEquals("Claude Code 还没有登录，请先在电脑上登录", teamFailure(member("前端", error = "agent_auth_required")))
        assertEquals("上一轮没有完成", teamFailure(member("前端", error = "turn_failed"))); assertEquals("没能开始", teamFailure(member("前端", error = "whatever")))
        assertEquals("主持叫的", teamAsker("lead")); assertEquals("后端 叫的", teamAsker("后端"))
    }

    @Test fun theStripHasACapsuleForEachMemberAndOneForTheTeamItself() {
        var opened: String? = null
        var managed = 0
        val team = room(member("前端", status = "running", waiting = 2), member("后端", "codex", thread = "", status = "waiting"), member("评审", status = "failed", error = "agent_not_installed"))
        content { TeamStrip(team, lead, onOpen = { opened = it.name }, onManage = { managed++ }) }
        listOf("前端", "后端", "评审").forEach { compose.onNodeWithTag("team-chip:$it").assertIsDisplayed().assertContentDescriptionEquals(it) }
        compose.onNodeWithTag("team-chip:前端").assert(SemanticsMatcher.expectValue(androidx.compose.ui.semantics.SemanticsProperties.StateDescription, "进行中"))
        compose.onNodeWithTag("team-chip:后端").assert(SemanticsMatcher.expectValue(androidx.compose.ui.semantics.SemanticsProperties.StateDescription, "等你确认"))
        assertTrue("what waits for a member at work is counted beside it", said("+2"))
        compose.onNodeWithTag("team-chip:后端").performClick()
        compose.runOnIdle { assertEquals("后端", opened) }
        compose.onNodeWithTag("team-manage").assertHasClickAction().performClick()
        compose.runOnIdle { assertEquals(1, managed) }
    }

    @Test fun aMembersSheetSaysWhoPlaysItAndLetsItBeCalledStoppedOrReadAlone() {
        val done = mutableListOf<String>()
        content { TeamMemberSheet(member("前端", status = "running", waiting = 1), { done += "dismiss" }, { done += "mention" }, { done += "stop" }, { done += "open" }) }
        compose.onNodeWithTag("team-member").assertIsDisplayed()
        assertTrue(said("Claude Code")); assertTrue(said("进行中")); assertTrue(said("只改 web/ 目录")); assertTrue(said("还有 1 件在等"))
        compose.onNodeWithTag("team-member-stop").performScrollTo().performClick()
        compose.runOnIdle { assertEquals(listOf("stop", "dismiss"), done.toList()); done.clear() }
        compose.onNodeWithTag("team-member-mention").performScrollTo().performClick()
        compose.onNodeWithTag("team-member-open").performScrollTo().assertIsEnabled().performClick()
        compose.runOnIdle { assertEquals(listOf("mention", "dismiss", "open", "dismiss"), done.toList()) }
        // One that is free has nothing to stop; one never addressed has no conversation to open; one that failed says why.
        content { TeamMemberSheet(member("评审", thread = "", status = "failed", error = "agent_auth_required", brief = ""), {}, {}, {}, {}) }
        assertFalse(exists("team-member-stop")); assertFalse(exists("team-member-brief"))
        compose.onNodeWithTag("team-member-open").performScrollTo().assertIsNotEnabled()
        compose.onNodeWithTag("team-member-failure").assertTextEquals("Claude Code 还没有登录，请先在电脑上登录")
    }

    @Test fun aTeamIsSeatedMemberByMemberFromThePartsATeamOftenHas() {
        var saved: List<TeamRole>? = null
        content { TeamSheet(state(), {}, onSave = { saved = it }, onKeep = { _, _, _ -> }, onForget = {}) }
        compose.onNodeWithTag("team-sheet").assertIsDisplayed()
        compose.onNodeWithTag("team-save").performScrollTo().assertIsNotEnabled()
        compose.onNodeWithTag("team-add").performScrollTo().performClick()
        compose.onNodeWithTag("team-role-editor").assertIsDisplayed()
        compose.onNodeWithTag("team-role-done").performScrollTo().assertIsNotEnabled()
        // A part's own words come with its name.
        compose.onNodeWithTag("team-preset:前端").performClick()
        compose.onNodeWithTag("team-role-name").assertTextContains("前端")
        compose.onNodeWithTag("team-role-agent:claude").performScrollTo().performClick()
        compose.onNodeWithTag("team-role-done").performScrollTo().assertIsEnabled().performClick()
        compose.onNodeWithTag("team-role:前端").assertIsDisplayed()
        // A second of the same name is refused before the computer is asked.
        compose.onNodeWithTag("team-add").performScrollTo().performClick()
        compose.onNodeWithTag("team-role-name").performTextInput("前端")
        compose.onNodeWithTag("team-role-problem").assertTextEquals("已经有叫这个名字的成员")
        compose.onNodeWithTag("team-role-done").performScrollTo().assertIsNotEnabled()
        compose.onNodeWithTag("team-role-name").performTextReplacement("后 端")
        compose.onNodeWithTag("team-role-problem").assertTextEquals("名字里不能有空格、@ 和标点")
        compose.onNodeWithTag("team-role-name").performTextReplacement("后端")
        compose.onNodeWithTag("team-role-done").performScrollTo().assertIsEnabled().performClick()
        compose.onNodeWithTag("team-save").performScrollTo().assertIsEnabled().performClick()
        compose.runOnIdle {
            assertEquals(listOf("前端" to "claude", "后端" to "codex"), saved?.map { it.name to it.agent })
            assertEquals(TeamPresets.first().brief, saved?.first()?.brief); assertEquals("", saved?.last()?.brief)
        }
    }

    @Test fun aSeatedTeamCanBeChangedKeptToBeUsedAgainAndTakenOutOfItsConversation() {
        var saved: List<TeamRole>? = null
        var kept: Triple<String, List<String>, String?>? = null
        var forgotten: String? = null
        val kit = TeamTemplate("t1", "全栈小组", "D:/work", listOf(TeamRole("前端", "claude"), TeamRole("测试")))
        content { TeamSheet(state(listOf(room(member("前端"), member("后端", "codex", thread = ""))), listOf(kit)), {}, onSave = { saved = it },
            onKeep = { name, roles, cwd -> kept = Triple(name, roles.map { it.name }, cwd) }, onForget = { forgotten = it }) }
        compose.onNodeWithTag("team-role:前端").assertIsDisplayed(); compose.onNodeWithTag("team-role:后端").assertIsDisplayed()
        compose.onNodeWithTag("team-save").performScrollTo().assertIsNotEnabled()
        // Kept as it stands, under a name, for the project it is in.
        compose.onNodeWithTag("team-keep").performScrollTo().performClick()
        compose.onNodeWithTag("team-keep-name").performTextInput("登录页小组")
        compose.onNodeWithTag("team-keep-save").performClick()
        compose.runOnIdle { assertEquals(Triple("登录页小组", listOf("前端", "后端"), "D:/work"), kept) }
        // A team kept before takes the place of the members; removing all of them disbands the team.
        compose.onNodeWithTag("team-template:t1").performScrollTo().performClick()
        compose.onNodeWithTag("team-role:测试").assertIsDisplayed()
        assertFalse(exists("team-role:后端"))
        compose.onNodeWithContentDescription("删除常用小组 全栈小组").performScrollTo().performClick()
        compose.runOnIdle { assertEquals("t1", forgotten) }
        compose.onNodeWithTag("team-role-remove:前端").performClick()
        compose.onNodeWithTag("team-role-remove:测试").performClick()
        compose.onNodeWithTag("team-save").performScrollTo().assertTextContains("解散小组").performClick()
        compose.runOnIdle { assertEquals(emptyList<TeamRole>(), saved) }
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

    @Test fun aConversationInWhichOnlyMembersHaveSpokenShowsWhatTheySaid() {
        // A new conversation, a team seated in it, and a member addressed before anything was said to the lead itself.
        val front = member("前端")
        val asked = "<pocket-context kind=\"team\" dispatch=\"d1\" by=\"user\" member=\"前端\" from=\"x\" agent=\"user\" title=\"修复登录页\">\nYou are 「前端」.\n</pocket-context>\n\n@前端 做登录页"
        fun native(id: String, type: String, body: kotlinx.serialization.json.JsonObjectBuilder.() -> Unit) =
            TimelineItem.from("t1", kotlinx.serialization.json.buildJsonObject { put("id", kotlinx.serialization.json.JsonPrimitive(id)); put("type", kotlinx.serialization.json.JsonPrimitive(type)); body() }, true)
        val said = listOf(
            native("u1", "userMessage") { put("content", kotlinx.serialization.json.buildJsonArray { add(kotlinx.serialization.json.buildJsonObject {
                put("type", kotlinx.serialization.json.JsonPrimitive("text")); put("text", kotlinx.serialization.json.JsonPrimitive(asked)) }) }) },
            native("m1", "agentMessage") { put("text", kotlinx.serialization.json.JsonPrimitive("登录页做好了")) })
        val own = NativeTimeline(said.associateByTo(linkedMapOf()) { it.key }, completedTurns = setOf("t1"), turns = mapOf("t1" to NativeTurnInfo("t1", status = "completed", startedAtMs = 5)))
        val s = state(listOf(room(front))).copy(conversationCached = true, memberTimelines = mapOf(front.key("pc") to own))
        val repo = (compose.activity.application as dev.codexpocket.app.PocketApplication).repository
        lateinit var view: android.view.View
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            view = LocalView.current
            CompositionLocalProvider(LocalPocketGlass provides false, LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) {
                PocketBackdrop { ProvideMarkdownRendering { key(s.selected?.key) { ChatScreen(s, repo, {}, {}, {}, header = { ConversationHeader(s, {}, {}, {}) }) } } }
            }
        } } }
        compose.waitForIdle()
        // Rows are projected off the main thread and shown once their layout has come to rest.
        compose.waitUntil(10_000) { exists("team-speaker:前端") }
        repeat(120) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
        assertTrue(exists("team-row:[\"t1\",\"m1\"]")); assertTrue(said("@前端 做登录页"))
        assertFalse("it is not an empty conversation", said("接下来做点什么？"))
        // Shown, not only laid out: the member's mark is painted in its agent's colour.
        val b = compose.onNodeWithTag("team-speaker:前端", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val drawn = compose.runOnIdle {
            val bitmap = android.graphics.Bitmap.createBitmap(view.width, view.height, android.graphics.Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            val width = b.right.toInt() - b.left.toInt(); val height = b.bottom.toInt() - b.top.toInt()
            IntArray(width * height).also { bitmap.getPixels(it, 0, width, b.left.toInt(), b.top.toInt(), width, height); bitmap.recycle() }.count { it == AgentLooks.Claude.toArgb() }
        }
        assertTrue("the member's mark is on the page ($drawn)", drawn > 20)
    }

    private fun item(turn: String, id: String, type: String, text: String) = TimelineItem(turn, id, type, text, complete = true,
        raw = kotlinx.serialization.json.buildJsonObject { put("type", kotlinx.serialization.json.JsonPrimitive(type)); put("id", kotlinx.serialization.json.JsonPrimitive(id)); put("text", kotlinx.serialization.json.JsonPrimitive(text)) })

    @Test fun aMembersTurnReadsInTheConversationWithWhoIsSpeakingAndWhoAsked() {
        val front = member("前端", status = "running")
        val answer = TranscriptRow("answer", TranscriptKind.Answer, listOf(item("t1", "m1", "agentMessage", "登录页做好了")))
        var tapped: String? = null
        val done = TeamBlock("team:a:t1", front, front.key("pc"), "t1", 1, TeamAsk("d1", "后端", "前端", "@前端 接一下"), false, null, listOf(answer), running = false)
        content { TeamBlockView(done, NativeTimeline(), emptySet(), true, {}, {}, onMember = { tapped = it.name }) }
        compose.onNodeWithTag("team:a:t1").assertIsDisplayed()
        assertTrue(said("前端")); assertTrue(said("Claude Code")); assertTrue(said("后端 叫的"))
        // What it answered is rendered off the main thread, and is on the page a moment after its row is.
        compose.waitUntil(5_000) { said("登录页做好了") }
        assertTrue(exists("team-row:answer"))
        assertFalse("it has answered: nothing says it is still at it", exists("team-working:前端"))
        compose.onNodeWithTag("team-speaker:前端").performClick()
        compose.runOnIdle { assertEquals("前端", tapped) }
        // At work with nothing to show yet, it says so; waiting on the reader, it says that instead.
        content { TeamBlockView(done.copy(rows = emptyList(), running = true, ask = null), NativeTimeline(), emptySet(), true, {}, {}, onMember = {}) }
        compose.onNodeWithTag("team-working:前端").assertIsDisplayed()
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
}
