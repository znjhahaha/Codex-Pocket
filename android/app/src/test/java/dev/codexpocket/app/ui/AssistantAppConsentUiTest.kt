package dev.codexpocket.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.dp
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
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h800dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AssistantAppConsentUiTest {
    @get:Rule val compose = createComposeRule()
    private lateinit var view: android.view.View
    private val message = "Allow Codex to use Google Chrome?"
    private val actions = mutableListOf<AssistantAction>()
    private fun request(server: String, metadata: Boolean = false) = buildJsonObject {
        put("threadId", "native-thread"); put("turnId", JsonNull)
        put("serverName", server); put("mode", "form"); put("message", message)
        put("requestedSchema", buildJsonObject {
            put("type", "object"); put("properties", buildJsonObject {}); put("required", buildJsonArray {})
        })
        if (metadata) put("_meta", buildJsonObject {
            put("connector_name", "Computer Use")
            put("tool_params_display", buildJsonArray { add(buildJsonObject {
                put("display_name", "App"); put("name", "app"); put("value", "Google Chrome")
            }) })
            put("private", "INTERNAL_DO_NOT_RENDER")
        })
    }.toString()
    private fun operation(id: String, server: String, metadata: Boolean = false) = AssistantOperation(
        "op", "Coordinator", null, AssistantOperationPhase.Waiting, false, "native-thread",
        AssistantQuestion(id, AssistantQuestionKind.Approval, request(server, metadata)), null)
    private var state by mutableStateOf(AssistantUiState(AssistantSnapshot(enabled = true, ready = true, fresh = true,
        runtimeId = "host", operations = listOf(operation("native-request-41", "cua_repl", true)))))

    private fun content() {
        compose.mainClock.autoAdvance = false
        compose.setContent { AssistantTestTheme {
            view = LocalView.current
            Column(Modifier.fillMaxSize().background(Pocket.colors.bg).padding(16.dp)) {
                AssistantHumanQuestion(state.snapshot!!.operations.single(), "host", state, true, { actions += it() })
            }
        } }
        compose.settleAssistantFrames(16)
    }
    private fun update(snapshot: AssistantSnapshot = state.snapshot!!, pending: Set<String> = emptySet()) {
        compose.runOnIdle { state = state.copy(snapshot = snapshot, pendingActions = pending) }
        compose.settleAssistantFrames(8)
    }

    @Test fun appConsentShowsNamedAppAndNativeMessageAndRespondsToEachExactNativeRequest() {
        content()
        compose.onNodeWithText("应用访问 · Google Chrome").assertIsDisplayed()
        compose.onNodeWithText("cua_repl", substring = true).assertDoesNotExist()
        compose.onNodeWithText(message).assertIsDisplayed()
        compose.onNodeWithText(request("cua_repl", true)).assertDoesNotExist()
        compose.onNodeWithText("requestedSchema", substring = true).assertDoesNotExist()
        compose.onNodeWithText("INTERNAL_DO_NOT_RENDER", substring = true).assertDoesNotExist()
        compose.runOnIdle {
            val bitmap = android.graphics.Bitmap.createBitmap(view.width, view.height, android.graphics.Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            File("build/reports/assistant-permissions/app-consent-light.png").also { it.parentFile!!.mkdirs() }.outputStream().use {
                bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)
            }
            bitmap.recycle()
        }
        compose.onNodeWithTag("assistant-approve:op").assertIsEnabled().performClick()
        assertEquals(AssistantActions.approve("host", "op", "native-request-41", true), actions.single())
        update(state.snapshot!!.copy(operations = listOf(operation("native-request-42", "node_repl"))))
        compose.onNodeWithText("应用访问").assertIsDisplayed()
        compose.onNodeWithText("node_repl", substring = true).assertDoesNotExist()
        compose.onNodeWithText(message).assertIsDisplayed()
        compose.onNodeWithTag("assistant-deny:op").assertIsEnabled().performClick()
        assertEquals(AssistantActions.approve("host", "op", "native-request-42", false), actions.last())
        assertEquals(2, actions.size)
        for (value in listOf(JsonPrimitive(" "), JsonPrimitive("a".repeat(129)), JsonPrimitive("Chrome\nOther app"), JsonPrimitive(42))) {
            val raw = Json.parseToJsonElement(request("cua_repl", true)).jsonObject
            val metadata = JsonObject(raw.obj("_meta") + ("tool_params_display" to buildJsonArray {
                add(buildJsonObject { put("name", "app"); put("value", value) })
            }))
            val question = state.snapshot!!.operations.single().question!!.copy(text = JsonObject(raw + ("_meta" to metadata)).toString())
            update(state.snapshot!!.copy(operations = listOf(state.snapshot!!.operations.single().copy(question = question))))
            compose.onNodeWithText("应用访问").assertIsDisplayed()
            compose.onNodeWithText(message).assertIsDisplayed()
            compose.onNodeWithText("cua_repl", substring = true).assertDoesNotExist()
        }
    }

    @Test fun appConsentCannotAnswerStaleSuspendedOrAlreadyPendingRequests() {
        content()
        update(state.snapshot!!.copy(fresh = false))
        compose.onNodeWithTag("assistant-approve:op").assertIsNotEnabled()
        compose.onNodeWithTag("assistant-deny:op").assertIsNotEnabled()
        update(state.snapshot!!.copy(fresh = true), setOf("assistant/respond:op"))
        compose.onNodeWithTag("assistant-approve:op").assertIsNotEnabled()
        compose.onNodeWithTag("assistant-deny:op").assertIsNotEnabled()
        update(state.snapshot!!.copy(operations = listOf(state.snapshot!!.operations.single().copy(suspended = true))))
        compose.onNodeWithTag("assistant-approve:op").assertIsNotEnabled()
        compose.onNodeWithTag("assistant-deny:op").assertIsNotEnabled()
        assertTrue(actions.isEmpty())
    }
}
