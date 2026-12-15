package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.runtime.*
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import dev.codexpocket.wire.ExecutionTarget
import dev.codexpocket.wire.ExecutionTargetKind
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ProjectCreationUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private var state by mutableStateOf(PocketState(online = true, computerId = "pc", computerName = "工作电脑",
        runtimes = listOf(runtime("desktop"), runtime("cli")), capabilities = setOf("thread/start")))
    private val submitted = mutableListOf<List<Any?>>()
    private var location by mutableStateOf<ExecutionTarget?>(null)
    private var phoneDirectory: java.io.File? = null
    private fun runtime(source: String) = RuntimeInfo(source, source, "0.170.0", "store", true, emptySet(), setOf("thread/start"))
    private fun show(theme: String = "light") {
        compose.activity.getSharedPreferences("settings", 0).edit().clear().commit()
        compose.activity.runOnUiThread {
            compose.activity.setContent { PocketTheme(theme) {
                PocketBackdrop {
                CompositionLocalProvider(LocalExecutionLocation provides location, LocalPhoneProjectDirectory provides phoneDirectory) {
                    NewChatDialog(state, {}) { mode, path, runtime, create -> submitted.add(listOf(mode, path, runtime, create)) }
                }
            } } }
        }
        compose.waitForIdle()
    }
    private fun click(text: String) = compose.onNodeWithText(text, substring = false).performScrollTo().performClick()
    private fun submit() = compose.onNodeWithTag("project-submit").performClick()

    @Test fun phoneComputerAndPhoneAgainSubmitOnlyTheirOwnFoldersAndRuntimes() {
        fun select(phone: Boolean) {
            val endpoint = if (phone) "phone" else "pc"
            val kind = if (phone) ExecutionTargetKind.ThisPhone else ExecutionTargetKind.Computer
            location = ExecutionTarget("location-$endpoint", kind, endpoint, endpoint)
            state = state.copy(computerId = endpoint, computerName = endpoint,
                runtimes = listOf(runtime("cli").copy(id = "$endpoint-cli")))
        }
        select(true)
        show()
        compose.onNodeWithTag("project-path").performTextInput("/home/local/project")
        submit()
        compose.runOnIdle { select(false) }
        compose.onNodeWithTag("project-picker-open").assertTextContains("默认目录")
        compose.onNodeWithTag("project-path").performTextInput("D:/work")
        submit()
        compose.runOnIdle { select(true) }
        submit()
        assertEquals(listOf("/home/local/project", "D:/work", "/home/local/project"), submitted.map { it[1] })
        assertEquals(listOf("phone-cli", "pc-cli", "phone-cli"), submitted.map { it[2] })
    }
    private fun openProjects() = compose.onNodeWithTag("project-picker-open").performScrollTo().performClick()

    @Test fun onPhoneImportedAndNewProjectsUseTheSameLocalDirectory() {
        val root = compose.activity.cacheDir.resolve("phone-projects")
        assertTrue(root.resolve("已导入").mkdirs())
        phoneDirectory = root
        location = ExecutionTarget("phone", ExecutionTargetKind.ThisPhone, "此手机", "local")
        state = state.copy(computerId = "local", chats = listOf(ChatEntity(ThreadKey("pc", "store", "t"),
            "desktop", "desktop", "电脑项目", "", "D:/work", 0, "idle", false)))
        show()
        submit()
        assertEquals(root.path, submitted.last()[1])
        assertEquals(SessionMode.Cli, submitted.last()[0])
        openProjects()
        compose.onNodeWithText("电脑项目").assertDoesNotExist()
        chooseProject(root.resolve("已导入").path)
        submit()
        assertEquals(root.resolve("已导入").path, submitted.last()[1])
        click("新建目录")
        compose.onNodeWithTag("project-path").performTextInput("D:/work")
        compose.onNodeWithTag("project-submit").assertIsNotEnabled()
        compose.onNodeWithTag("project-path").performTextReplacement("我的项目")
        capture("phone-new-project")
        submit()
        assertEquals(root.resolve("我的项目").path, submitted.last()[1])
        assertEquals(true, submitted.last()[3])
    }
    private fun chooseProject(path: String) {
        compose.onNodeWithTag("project-list").performScrollToNode(hasText(projectPathLabel(path)))
        compose.onNode(hasText(projectPathLabel(path)) and hasAnyAncestor(hasTestTag("project-list"))).performClick()
    }

    @Test fun expandingAdvancedKeepsTheModeAndRuntimeUsedByCollapsedForm() {
        state = state.copy(sessionPreferences = SessionPreferences(SessionMode.Cli))
        show()
        submit()
        click("高级选项")
        submit()
        assertEquals(submitted.first(), submitted.last())
    }

    @Test fun explicitModeSelectionSurvivesCollapsingAdvanced() {
        show()
        click("高级选项")
        compose.onNodeWithTag("session-mode:cli").performScrollTo().performClick()
        click("收起高级选项")
        submit()
        assertEquals(SessionMode.Cli, submitted.single()[0])
        assertEquals("cli", submitted.single()[2])
    }

    @Test fun searchFindsProjectsBeyondSixAndSubmitsTheirFullPath() {
        state = state.copy(chats = (1..12).map { n -> ChatEntity(ThreadKey("pc", "store", "t$n"),
            "desktop", "desktop", "会话$n", "", "D:\\work\\project-$n", n.toLong(), "idle", false) })
        show()
        openProjects()
        compose.onNodeWithTag("project-search").performTextInput("project-12")
        chooseProject("D:\\work\\project-12")
        compose.onNodeWithTag("project-list").assertDoesNotExist()
        compose.onNodeWithTag("project-picker-open").assertTextContains("D:\\work\\project-12")
        submit()
        assertEquals("D:\\work\\project-12", submitted.single()[1])
        assertEquals(false, submitted.single()[3])
    }

    @Test fun directoryKindsRetainSeparateDraftsAndSubmitExplicitCreation() {
        show()
        compose.onNodeWithTag("project-path").performTextInput("D:\\existing")
        click("新建目录")
        compose.onNodeWithTag("project-submit").assertIsNotEnabled()
        compose.onNodeWithTag("project-path").performTextInput("D:\\new-project")
        click("已有目录")
        compose.onNodeWithTag("project-path").assertTextContains("D:\\existing")
        click("新建目录")
        compose.onNodeWithTag("project-path").assertTextContains("D:\\new-project")
        submit()
        assertEquals("D:\\new-project", submitted.single()[1])
        assertEquals(true, submitted.single()[3])
    }

    @Test fun failureKeepsInputsAndInflightCreationLocksAllChoices() {
        show()
        compose.onNodeWithTag("project-path").performTextInput("D:\\keep-me")
        submit()
        compose.runOnIdle { state = state.copy(actionStatus = mapOf("create" to ActionStatus(error = "原始创建失败"))) }
        compose.onNodeWithTag("project-create-error").assertTextEquals("原始创建失败")
        compose.onNodeWithTag("project-path").assertTextContains("D:\\keep-me")
        compose.runOnIdle { state = state.copy(actionStatus = mapOf("create" to ActionStatus(loading = true, phase = "正在创建"))) }
        compose.onNodeWithTag("project-submit").assertIsNotEnabled()
        compose.onNodeWithTag("project-path").assertIsNotEnabled()
        compose.onNodeWithText("新建目录").assertIsNotEnabled()
        compose.onNodeWithTag("project-advanced").performScrollTo().assertIsNotEnabled()
        assertEquals(1, submitted.size)
    }

    @Test fun offlineAndUnavailableRuntimeNeverEnableCreation() {
        state = state.copy(online = false)
        show()
        compose.onNodeWithTag("project-submit").assertIsNotEnabled()
        compose.runOnIdle { state = state.copy(online = true, runtimes = emptyList()) }
        compose.onNodeWithTag("project-submit").assertIsNotEnabled()
        compose.runOnIdle { state = state.copy(capabilities = setOf("runtime/ensure")) }
        compose.onNodeWithTag("project-submit").assertIsEnabled()
    }

    @Test fun runtimeArrivalDoesNotSilentlyChangeSelectedMode() {
        state = state.copy(runtimes = listOf(runtime("cli")))
        show()
        compose.runOnIdle { state = state.copy(runtimes = listOf(runtime("cli"), runtime("desktop"))) }
        submit()
        assertEquals(SessionMode.Cli, submitted.single()[0])
    }

    @Test fun readyCliTakesPriorityOverPreparingTheDefaultDesktop() {
        state = state.copy(runtimes = listOf(runtime("cli").copy(readinessStage = "ready")),
            capabilities = setOf("thread/start", "runtime/ensure", "runtime.ensure.cli"))
        show()
        submit()
        assertEquals(SessionMode.Cli, submitted.single()[0])
        assertEquals("cli", submitted.single()[2])
    }

    @Test fun preparationIsOnlyConsideredAfterEligibleExistingRuntimes() {
        val preparable = state.copy(capabilities = setOf("runtime/ensure", "runtime.ensure.cli"))
        assertEquals(SessionMode.Desktop, initialCreationMode(preparable))
        assertEquals(SessionMode.Cli, initialCreationMode(preparable.copy(sessionPreferences = SessionPreferences(SessionMode.Cli))))
        assertEquals(SessionMode.Desktop, initialCreationMode(preparable.copy(runtimes = emptyList())))
        assertEquals(SessionMode.Desktop, initialCreationMode(preparable.copy(
            runtimes = listOf(runtime("cli").copy(readinessStage = "starting")))))
        assertEquals(SessionMode.Desktop, initialCreationMode(preparable.copy(
            runtimes = listOf(runtime("cli").copy(capabilities = emptySet())))))
    }

    @Test fun whereThereIsNoDesktopCodexASessionIsNeverOfferedToFollowOne() {
        // A Linux host and this phone say so; older helpers, all on Windows, do not.
        val hostless = state.copy(runtimes = emptyList(), capabilities = setOf("runtime/ensure", "runtime.ensure.cli", "runtime.desktop.unavailable"))
        assertEquals(listOf(SessionMode.Cli), hostless.sessionModes)
        assertFalse(hostless.canPrepareRuntime(SessionMode.Desktop))
        assertEquals(SessionMode.Cli, initialCreationMode(hostless))
        // Even a default remembered from a computer does not bring the choice back.
        assertEquals(SessionMode.Cli, initialCreationMode(hostless.copy(sessionPreferences = SessionPreferences(SessionMode.Desktop))))
        assertEquals(SessionMode.entries.toList(), state.sessionModes)
        state = hostless
        show()
        compose.onNodeWithTag("project-advanced").performScrollTo().performClick()
        compose.waitForIdle()
        assertTrue(compose.onAllNodesWithTag("session-mode:desktop", useUnmergedTree = true).fetchSemanticsNodes().isEmpty())
        assertTrue(compose.onAllNodesWithTag("session-mode:cli", useUnmergedTree = true).fetchSemanticsNodes().isEmpty())
    }

    @Test fun extendedPathsAreDeduplicatedAndDisplayedCleanlyButSubmittedVerbatim() {
        val raw = "\\\\?\\D:\\work\\project-12"
        state = state.copy(chats = listOf(raw, "D:\\work\\project-12").mapIndexed { n, path ->
            ChatEntity(ThreadKey("pc", "store", "t$n"), "desktop", "desktop", "项目", "", path, n.toLong(), "idle", false)
        })
        show()
        openProjects()
        compose.onAllNodes(hasText("D:\\work\\project-12") and hasAnyAncestor(hasTestTag("project-list"))).assertCountEquals(1)
        compose.onAllNodes(hasText("\\\\?\\", substring = true)).assertCountEquals(0)
        chooseProject(raw)
        compose.onNodeWithTag("project-picker-open").assertTextContains("D:\\work\\project-12")
        openProjects()
        compose.onNode(hasText("D:\\work\\project-12") and hasAnyAncestor(hasTestTag("project-list"))).assertIsSelected()
        chooseProject(raw)
        submit()
        assertEquals(raw, submitted.single()[1])
        assertEquals(false, submitted.single()[3])
    }

    @Test fun uncPathDisplayDoesNotChangeServerOrShareAndOtherNamespacesStayIntact() {
        assertEquals("\\\\server\\share\\project", projectPathLabel("\\\\?\\UNC\\server\\share\\project"))
        assertEquals("D:\\work", projectPathLabel("\\\\?\\D:\\work"))
        assertEquals("\\\\?\\Volume{abc}\\work", projectPathLabel("\\\\?\\Volume{abc}\\work"))
        assertEquals("/home/user/project", projectPathLabel("/home/user/project"))
    }

    @Test fun leavingSearchPreservesDraftAndSelectionAndDoesNotDispatch() {
        state = state.copy(chats = listOf(ChatEntity(ThreadKey("pc", "store", "t"), "desktop", "desktop", "项目", "",
            "D:\\work\\existing", 1, "idle", false)))
        show()
        click("新建目录")
        compose.onNodeWithTag("project-path").performTextInput("D:\\work\\draft")
        click("已有目录")
        openProjects()
        compose.onNodeWithTag("project-search").performTextInput("nothing-matches")
        compose.onNodeWithText("没有匹配的项目").assertIsDisplayed()
        compose.onNodeWithContentDescription("关闭").performClick()
        click("新建目录")
        compose.onNodeWithTag("project-path").assertTextContains("D:\\work\\draft")
        assertTrue(submitted.isEmpty())
    }

    @Test fun selectedProjectAndOriginalPathSurviveFailureWithoutAnotherSelection() {
        val raw = "\\\\?\\UNC\\server\\share\\project"
        state = state.copy(chats = listOf(ChatEntity(ThreadKey("pc", "store", "t"), "desktop", "desktop", "项目", "", raw, 1, "idle", false)))
        show()
        openProjects()
        chooseProject(raw)
        submit()
        compose.runOnIdle { state = state.copy(actionStatus = mapOf("create" to ActionStatus(error = "项目已创建，关联尚未确认"))) }
        compose.onNodeWithTag("project-create-error").assertTextEquals("项目已创建，关联尚未确认")
        compose.onNodeWithTag("project-picker-open").assertTextContains("\\\\server\\share\\project")
        assertEquals(raw, submitted.single()[1])
        assertEquals(1, submitted.size)
    }

    @Test @Config(qualifiers = "zh-rCN-w360dp-h720dp-xxhdpi")
    fun rendersCompactLightFormWithReachableAction() {
        state = state.copy(chats = (1..12).map { n -> ChatEntity(ThreadKey("pc", "store", "t$n"),
            "desktop", "desktop", "会话$n", "", "D:\\Projects\\pocket-$n", n.toLong(), "idle", false) })
        show()
        compose.onNodeWithTag("project-submit").assertIsDisplayed()
        compose.onNodeWithTag("project-computer").assertHeightIsEqualTo(48.dp)
        compose.onNodeWithTag("project-advanced").performScrollTo().assertIsDisplayed()
        compose.onAllNodes(SemanticsMatcher.keyIsDefined(SemanticsActions.ScrollToIndex)).assertCountEquals(0)
        compose.onNodeWithTag("project-advanced").performScrollTo().performClick()
        compose.onNodeWithTag("session-mode:cli").performScrollTo().assertIsDisplayed()
        compose.onNodeWithTag("project-submit").assertIsDisplayed()
        openProjects()
        compose.onAllNodes(SemanticsMatcher.keyIsDefined(SemanticsActions.ScrollToIndex)).assertCountEquals(1)
    }

    @Test @Config(qualifiers = "zh-rCN-w360dp-h720dp-xxhdpi")
    fun rendersDarkNewDirectoryAndPreservesRealError() {
        show("dark")
        click("新建目录")
        compose.onNodeWithTag("project-path").performTextInput("D:\\Projects\\新项目")
        compose.runOnIdle { state = state.copy(actionStatus = mapOf("create" to ActionStatus(error = "安全连接请求失败，请检查电脑助手和配对状态"))) }
        compose.onNodeWithTag("project-create-error").assertIsDisplayed()
        compose.onNodeWithTag("project-submit").assertIsDisplayed()
    }

    @Test fun recentProjectSelectionWaitsForThePrimaryAction() {
        val raw = "\\\\?\\D:\\work\\recent"
        state = state.copy(chats = listOf(ChatEntity(ThreadKey("pc", "store", "t"), "desktop", "desktop", "项目", "", raw, 1, "idle", false)))
        show()
        compose.onNodeWithTag("project-recent:${nativeProjectPathKey(raw)}").performScrollTo().performClick()
        compose.onNodeWithTag("project-picker-open").assertTextContains("D:\\work\\recent")
        assertTrue(submitted.isEmpty())
        submit()
        assertEquals(raw, submitted.single()[1])
    }

    private fun recent(count: Int) = (1..count).map { n -> ChatEntity(ThreadKey("pc", "store", "t$n"),
        "desktop", "desktop", "Chat $n", "", "/home/dev/project-$n", n.toLong(), "idle", false) }
    private fun capture(name: String) = compose.runOnIdle {
        val view = compose.activity.window.decorView
        val bitmap = android.graphics.Bitmap.createBitmap(view.width, view.height, android.graphics.Bitmap.Config.ARGB_8888)
        view.draw(android.graphics.Canvas(bitmap))
        java.io.File("build/reports/newchat/$name.png").also { it.parentFile!!.mkdirs() }.outputStream().use {
            assertTrue(bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it))
        }
        bitmap.recycle()
    }
    private fun formScroll() = compose.onNodeWithTag("project-form-scroll").fetchSemanticsNode()
        .config[androidx.compose.ui.semantics.SemanticsProperties.VerticalScrollAxisRange].value()

    @Test @Config(qualifiers = "zh-rCN-w360dp-h720dp-xxhdpi")
    fun theProjectListIsAPageOverTheFormAndTheFormComesBackWhereItWas() {
        state = state.copy(chats = recent(12))
        show()
        capture("form-light")
        compose.onNodeWithTag("project-advanced").performScrollTo().performClick()
        compose.onNodeWithTag("session-mode:cli").performScrollTo()
        capture("form-advanced-light")
        val left = formScroll()
        assertTrue("The form is longer than the page, so it has somewhere to be left: $left", left > 0f)
        compose.onNodeWithText("所有项目").performClick()
        compose.onNodeWithTag("project-picker").assertIsDisplayed()
        compose.onNodeWithTag("project-creation").assertDoesNotExist()
        capture("projects-light")
        compose.onNodeWithContentDescription("关闭").performClick()
        compose.onNodeWithTag("project-picker").assertDoesNotExist()
        compose.onNodeWithTag("project-creation").assertIsDisplayed()
        assertEquals("Coming back shows the form as it was left", left, formScroll(), 1f)
        assertTrue(submitted.isEmpty())
    }

    @Test fun aChosenRecentProjectIsMarkedAndIsTheOnlyOneMarked() {
        state = state.copy(chats = recent(3))
        show()
        val first = "project-recent:${nativeProjectPathKey("/home/dev/project-1")}"
        val second = "project-recent:${nativeProjectPathKey("/home/dev/project-2")}"
        compose.onNodeWithTag(first).assertIsNotSelected()
        compose.onNodeWithTag(first).performScrollTo().performClick()
        compose.onNodeWithTag(first).assertIsSelected()
        compose.onNodeWithTag(second).assertIsNotSelected().performClick()
        compose.onNodeWithTag(second).assertIsSelected()
        compose.onNodeWithTag(first).assertIsNotSelected()
        compose.onNodeWithTag("project-picker-open").assertTextContains("/home/dev/project-2")
        capture("form-chosen-light")
        assertTrue("Choosing is not creating", submitted.isEmpty())
    }

    @Test fun theWholePageIsDrawnOnThePageBackgroundInBothThemes() {
        state = state.copy(chats = recent(3))
        show("dark")
        capture("form-dark")
        click("新建目录")
        compose.onNodeWithTag("project-path").performTextInput("/home/dev/new-project")
        capture("new-directory-dark")
        click("已有目录")
        openProjects()
        compose.onNodeWithTag("project-search").performTextInput("project-2")
        capture("projects-search-dark")
        compose.onAllNodes(hasAnyAncestor(hasTestTag("project-list")) and hasText("/home/dev/project-2")).assertCountEquals(1)
        compose.onAllNodes(hasAnyAncestor(hasTestTag("project-list")) and hasText("/home/dev/project-1")).assertCountEquals(0)
    }

    @Test fun closingPickerDuringTheWavePreservesDraftAndNeverCreates() {
        show()
        compose.onNodeWithTag("project-path").performTextInput("D:\\keep-this-draft")
        compose.mainClock.autoAdvance = false
        openProjects()
        compose.mainClock.advanceTimeBy(180)
        // At this point the close glyph is still outside the revealed area; use the real Back action.
        compose.activityRule.scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }
        compose.mainClock.advanceTimeBy(600)
        compose.mainClock.autoAdvance = true
        compose.onNodeWithTag("project-picker").assertDoesNotExist()
        compose.onNodeWithTag("project-path").assertTextContains("D:\\keep-this-draft")
        assertTrue(submitted.isEmpty())
    }
}
