package dev.codexpocket.app.ui

import android.content.ClipboardManager
import android.graphics.Bitmap
import android.graphics.Canvas
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.R
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class CodeCommentsUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    private val line = """::code-comment{title="[P2] 评审交接使用了当前页面" body="旧截图被标成另一页。" file="D:/codex2/android/PreviewScreen.kt" start=389 end=396 priority=2}"""
    private fun content(theme: String = "light", onFile: ((String) -> Unit)? = null, body: @Composable () -> Unit) {
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme(theme) {
                CompositionLocalProvider(LocalPocketGlass provides false, LocalCodeCommentFileOpen provides onFile) {
                    ProvideMarkdownRendering { PocketBackdrop { body() } }
                }
            }
        } }
        compose.waitForIdle()
    }
    private fun waitForGroup() {
        compose.waitUntil(5_000) { compose.onAllNodesWithTag("code-comment-group").fetchSemanticsNodes().isNotEmpty() }
    }
    private fun waitForComment() {
        waitForGroup()
        compose.onNodeWithText("1 条评论").assertIsDisplayed()
        compose.onNodeWithText("P2").assertIsDisplayed()
        compose.onNodeWithText("评审交接使用了当前页面").assertIsDisplayed()
        compose.onNodeWithText("旧截图被标成另一页。").assertDoesNotExist()
    }

    @Test fun transcriptAnswerRendersDesktopCodeCommentAsAnExpandableGroup() {
        val answer = TimelineItem("turn", "review", "agentMessage", "审查结果\n\n$line", complete = true)
        content {
            Column(Modifier.fillMaxSize().padding(16.dp)) {
                TranscriptRowView(TranscriptRow("review", TranscriptKind.Answer, listOf(answer)), "thread", false, {}, {})
            }
        }
        waitForComment()
        compose.onNodeWithText("评审交接使用了当前页面").performClick()
        compose.onNodeWithText("旧截图被标成另一页。").assertIsDisplayed()
        val clipboard = compose.activity.getSystemService(ClipboardManager::class.java)
        compose.onNodeWithContentDescription(compose.activity.getString(R.string.copy)).performClick()
        compose.runOnIdle {
            assertEquals("审查结果\n\n[P2] 评审交接使用了当前页面\nD:/codex2/android/PreviewScreen.kt:389–396\n旧截图被标成另一页。",
                clipboard.primaryClip!!.getItemAt(0).text.toString())
        }
    }

    @Test fun originalChildDetailsUsesTheSameCommentCard() {
        val item = TimelineItem.from("turn", buildJsonObject {
            put("id", "spawn"); put("type", "collabAgentToolCall"); put("tool", "spawnAgent"); put("status", "completed")
            putJsonArray("receiverThreadIds") { add("child") }
            putJsonObject("agentsStates") { putJsonObject("child") {
                put("status", "completed"); put("message", line)
            } }
        })
        content { AgentDetailsScreen(item, {}, setOf("child"), {}) }
        waitForComment()
        compose.onNodeWithTag("code-comment-file").assertHasNoClickAction()
    }

    @Test fun transcriptCommentaryAndAssistantMessagesKeepReviewBlocks() {
        val commentary = TimelineItem("turn", "commentary", "agentMessage", line, complete = true)
        content {
            Column(Modifier.fillMaxSize().padding(16.dp)) {
                TranscriptRowView(TranscriptRow("commentary", TranscriptKind.Commentary, listOf(commentary)), "thread", false, {}, {})
                AssistantMessageRow(AssistantChatMessage("assistant", "Assistant", line), "scope", showAuthor = false)
            }
        }
        compose.waitUntil(5_000) { compose.onAllNodesWithTag("code-comment-group").fetchSemanticsNodes().size == 2 }
        compose.onAllNodesWithText("1 条评论").assertCountEquals(2)
        compose.onAllNodesWithTag("code-comment-file").fetchSemanticsNodes().forEachIndexed { i, _ ->
            compose.onAllNodesWithTag("code-comment-file")[i].assertHasNoClickAction()
        }
    }

    @Test fun nativeToolOutputKeepsPlainTextAroundCommentCards() {
        val item = TimelineItem.from("turn", buildJsonObject {
            put("id", "command"); put("type", "commandExecution"); put("command", "review-fixture"); put("status", "completed")
            put("aggregatedOutput", "输出开头\n$line\n输出结尾")
        })
        content {
            Column(Modifier.fillMaxSize().padding(16.dp)) {
                NativeActivityTrace(TranscriptRow("tool", TranscriptKind.Activity, listOf(item)), "trace", false, {}, {})
            }
        }
        compose.waitUntil(5_000) { compose.onAllNodesWithTag("activity-toggle:" + item.key).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("activity-toggle:" + item.key).performClick()
        waitForComment()
        compose.onNodeWithText("输出开头").assertIsDisplayed()
        compose.onNodeWithText("输出结尾").assertIsDisplayed()
    }

    private fun review(title: String, body: String, file: String, priority: Int) =
        """::code-comment{title="[P$priority] $title" body="$body" file="$file" start=389 end=396 priority=$priority}"""

    private val four get() = listOf(
        line,
        review("历史恢复后终端不再输出", "命令仍在运行，但快照把它标成了已完成。", "D:/codex2/android/app/main/dev/ui/NativeModels.kt", 1),
        review("分清两个同名预览文件", "从另一处读取的是测试夹具。", "D:/codex2/test/fixture/another/very-long-parent-directory/PreviewScreen.kt", 0),
        review("等待账本确认停止", "确认成功后补记状态，不重新发送。", "D:/codex2/android/app/main/dev/data/PocketRepository.kt", 3),
    ).joinToString("\n")

    private fun capture(name: String) = compose.runOnIdle {
        val view = compose.activity.window.decorView
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        view.draw(Canvas(bitmap))
        java.io.File("build/reports/code-comments/$name.png").also { it.parentFile?.mkdirs() }.outputStream().use {
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)
        }
        bitmap.recycle()
    }

    @Test fun fourCommentsShowThreeThenExpandAndCollapseWithIndependentFileAction() {
        val opened = mutableListOf<String>()
        content(onFile = { opened += it }) {
            PSurface(color = Pocket.colors.bg) {
                Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp)) {
                    MarkdownText("审查发现\n\n$four\n\n验证完成。", "four")
                }
            }
        }
        waitForGroup()
        compose.onNodeWithText("4 条评论").assertIsDisplayed()
        compose.onAllNodesWithTag("code-comment-toggle").assertCountEquals(3)
        compose.onNodeWithText("P0").assertIsDisplayed()
        compose.onNodeWithText("P1").assertIsDisplayed()
        compose.onNodeWithText("P2").assertIsDisplayed()
        compose.onNodeWithText("再显示 1 条评论").assertIsDisplayed()
        compose.onNodeWithText("android").assertIsDisplayed()
        compose.onAllNodesWithText("PreviewScreen.kt").assertCountEquals(2)
        compose.onAllNodesWithText("389–396").assertCountEquals(3)
        capture("light-412-collapsed")
        compose.onAllNodesWithTag("code-comment-file")[0].performClick()
        compose.runOnIdle { assertEquals(listOf("D:/codex2/android/PreviewScreen.kt"), opened) }
        compose.onNodeWithText("旧截图被标成另一页。").assertDoesNotExist()
        compose.onAllNodesWithTag("code-comment-toggle")[0].performClick()
        compose.onNodeWithText("旧截图被标成另一页。").assertIsDisplayed()
        capture("light-412-expanded")
        compose.onNodeWithTag("code-comment-more").performScrollTo().performClick()
        compose.onNodeWithText("P3").assertExists()
        compose.onAllNodesWithTag("code-comment-toggle").assertCountEquals(4)
        compose.onNodeWithText("等待账本确认停止").assertExists()
        compose.onNodeWithText("收起评论").performScrollTo().performClick()
        compose.onAllNodesWithTag("code-comment-toggle").assertCountEquals(3)
    }

    @Test @Config(qualifiers = "zh-rCN-w320dp-h915dp-xxhdpi")
    fun darkNarrowAndLargeTextKeepsTheFileRangeAndExpansionVisible() {
        RuntimeEnvironment.setFontScale(1.45f)
        content(theme = "dark") {
            PSurface(color = Pocket.colors.bg) {
                Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(14.dp)) {
                    MarkdownText("评审结果\n\n$four\n\n检查已完成。", "narrow")
                }
            }
        }
        waitForGroup()
        val root = compose.onRoot().fetchSemanticsNode().boundsInRoot
        val file = compose.onAllNodesWithTag("code-comment-file")[2]
        file.assertIsDisplayed().assertHasNoClickAction()
        compose.onAllNodesWithText("PreviewScreen.kt").assertCountEquals(2)
        val range = compose.onAllNodesWithText("389–396")[2].fetchSemanticsNode().boundsInRoot
        assertTrue(range.width > 0 && range.right <= root.right)
        compose.onNodeWithTag("code-comment-more").assertIsDisplayed()
        compose.onAllNodesWithTag("code-comment-toggle")[0].performClick()
        compose.onNodeWithText("旧截图被标成另一页。").assertIsDisplayed()
        capture("dark-320-large-text")
    }

    @Test fun expandedBodyNeverParsesASecondComment() {
        val quoted = line.replace("\\", "\\\\").replace("\"", "\\\"")
        val outer = review("正文包含语法示例", "只是引用：\n$quoted".replace("\n", "\\n"), "src/Example.kt", 2)
        content { Column(Modifier.fillMaxSize().padding(12.dp)) { MarkdownText(outer, "literal") } }
        waitForGroup()
        compose.onNodeWithTag("code-comment-toggle").performClick()
        compose.onNodeWithTag("code-comment-body").assertTextContains(line, substring = true)
        compose.onAllNodesWithTag("code-comment-group").assertCountEquals(1)
    }
}
