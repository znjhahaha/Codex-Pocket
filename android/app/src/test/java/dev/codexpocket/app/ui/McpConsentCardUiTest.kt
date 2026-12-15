package dev.codexpocket.app.ui

import android.graphics.Bitmap
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** An MCP tool waiting to be allowed: the card says which tool and with what, and gives only the answers the computer will take. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class McpConsentCardUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val answers = mutableListOf<JsonObject>()
    private var approval by mutableStateOf<PendingApproval?>(null)
    private var online by mutableStateOf(true)
    private var helperAnswers by mutableStateOf(true)

    private fun request(schema: String = """{"type":"object","properties":{}}""", persist: String = """["session","always"]""") = PendingApproval("runtime",
        JsonPrimitive("token"), McpConsent.METHOD, pocketJson.parseToJsonElement("""{"threadId":"t","turnId":"u","serverName":"playwright","mode":"form",
            "_meta":{"codex_approval_kind":"mcp_tool_call","persist":$persist,"tool_name":"browser_navigate",
                "tool_annotations":{"destructiveHint":true},"tool_description":"Navigate to a URL",
                "tool_params_display":[{"name":"url","value":"http://localhost:5190/","display_name":"url"}]},
            "message":"Allow the playwright MCP server to run tool \"browser_navigate\"?","requestedSchema":$schema}""").jsonObject)

    private fun show(first: PendingApproval) {
        approval = first
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") { CompositionLocalProvider(LocalPocketGlass provides false, LocalMcpConsentAnswers provides helperAnswers,
                LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) { PocketOverlayHost {
                Box(Modifier.fillMaxSize().background(Pocket.colors.bg).padding(top = 80.dp)) {
                    approval?.let { shown -> key(shown.key) { ApprovalCard(shown, online) { _, answer -> answers += answer } } }
                }
            } } }
        } }
        compose.waitForIdle()
    }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
    private fun capture(name: String) = compose.runOnIdle {
        val view = compose.activity.window.decorView
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        view.draw(android.graphics.Canvas(bitmap))
        java.io.File("build/reports/approval/$name.png").also { it.parentFile.mkdirs() }.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        bitmap.recycle()
    }

    @Test fun aToolCallShowsItsToolAndArgumentsAndIsAllowedForTheConversation() {
        show(request())
        compose.onNodeWithText("允许运行这个工具？").assertIsDisplayed()
        compose.onNodeWithText("playwright · browser_navigate").assertIsDisplayed()
        compose.onNodeWithText("Navigate to a URL").assertIsDisplayed()
        compose.onNodeWithText("这个工具说明自己可能修改或删除内容。").assertIsDisplayed()
        assertFalse(exists("mcp-arguments"))
        compose.onNodeWithTag("mcp-arguments-toggle").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("http://localhost:5190/").assertIsDisplayed()
        capture("mcp-tool-call")
        compose.onNodeWithTag("mcp-allow-session").performClick()
        compose.waitForIdle()
        assertEquals("""{"action":"accept","content":{},"_meta":{"persist":"session"}}""", answers.single().toString())
        compose.onNodeWithText("等待确认").assertIsDisplayed()
        // One answer: the buttons are spent until the computer says the request is still open.
        compose.onNodeWithTag("mcp-allow").performClick()
        compose.onNodeWithTag("mcp-refuse").performClick()
        compose.waitForIdle()
        assertEquals(1, answers.size)
    }

    @Test fun onceIsTheOnlyYesWhereNothingMayBeRememberedAndNoIsAlwaysThere() {
        show(request(persist = "\"always\""))
        assertTrue(exists("mcp-allow")); assertFalse(exists("mcp-allow-session"))
        compose.onNodeWithTag("mcp-allow").performClick()
        compose.waitForIdle()
        assertEquals("""{"action":"accept","content":{}}""", answers.single().toString())
        answers.clear()
        approval = request().copy(requestId = JsonPrimitive("other"))
        compose.waitForIdle()
        compose.onNodeWithTag("mcp-refuse").performClick()
        compose.waitForIdle()
        assertEquals("""{"action":"decline"}""", answers.single().toString())
    }

    @Test fun aHelperThatCannotTakeTheAnswerIsNotOfferedOne() {
        helperAnswers = false
        show(request())
        compose.onNodeWithText("此版本不支持在手机上审批").assertIsDisplayed()
        compose.onNodeWithText("playwright · browser_navigate").assertIsDisplayed()
        assertTrue(exists("mcp-update-helper"))
        assertFalse(exists("mcp-allow")); assertFalse(exists("mcp-allow-session")); assertFalse(exists("mcp-refuse"))
        helperAnswers = true
        compose.waitForIdle()
        assertTrue(exists("mcp-allow")); assertFalse(exists("mcp-update-helper"))
    }

    @Test fun aFormCanOnlyBeTurnedDownAndNothingIsAnsweredOffline() {
        show(request(schema = """{"type":"object","properties":{"password":{"type":"string"}},"required":["password"]}"""))
        compose.onNodeWithText("这项请求无法在手机上完成").assertIsDisplayed()
        compose.onNodeWithText("手机上只能拒绝这项请求。").assertIsDisplayed()
        compose.onNodeWithText("到电脑上处理", substring = true).assertDoesNotExist()
        assertFalse(exists("mcp-allow")); assertFalse(exists("mcp-allow-session"))
        capture("mcp-form")
        online = false
        compose.waitForIdle()
        compose.onNodeWithText("待重新同步 · 确认请求仍有效后可拒绝").assertIsDisplayed()
        compose.onNodeWithTag("mcp-refuse").performClick()
        compose.waitForIdle()
        assertTrue(answers.isEmpty())
        online = true
        compose.waitForIdle()
        compose.onNodeWithTag("mcp-refuse").performClick()
        compose.waitForIdle()
        assertEquals("""{"action":"decline"}""", answers.single().toString())
    }

    @Test fun updatingAnOlderHelperDoesNotPromiseThatThePhoneCanFillAForm() {
        helperAnswers = false
        show(request(schema = """{"type":"object","properties":{"email":{"type":"string"}}}"""))
        compose.onNodeWithText("这项请求无法在手机上完成").assertIsDisplayed()
        compose.onNodeWithText("更新电脑端 Pocket 后，可在手机上拒绝这项请求。").assertIsDisplayed()
        compose.onNodeWithText("请打开电脑查看", substring = true).assertDoesNotExist()
        assertFalse(exists("mcp-refuse")); assertFalse(exists("mcp-allow"))
    }
}
