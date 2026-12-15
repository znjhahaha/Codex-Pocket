package dev.codexpocket.app.ui

import android.graphics.Bitmap
import androidx.activity.compose.setContent
import androidx.compose.runtime.*
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import java.io.File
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
class ConnectionGraceUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private fun frames() { repeat(20) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() } }

    @Test fun switchingFromHomeToManagementUsesTheSameDeadlineAndKeepsCachedRows() {
        val base = PocketPreviewStates.home
        val chat = base.chats.first()
        val runtime = base.runtimes.first()
        val initial = base.copy(paired = true, online = false, computerId = chat.key.computerId, selected = chat,
            connectionPhase = "recovering", mediaConnectionEpoch = 0,
            extensions = ExtensionManagementState(computerId = chat.key.computerId, runtimeId = runtime.id,
                phase = ExtensionPhase.Offline, entries = listOf(ManagedExtension("cached", "mcp", "已保存的扩展"))))
        var state by mutableStateOf(initial)
        var grace by mutableStateOf(ConnectionGraceWindow(state.computerId, 0, fault = true, startedAt = 100))
        var management by mutableStateOf(false)
        compose.mainClock.autoAdvance = false
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") { PocketBackdrop {
            ConnectionPresentation(state, grace) { shown ->
                if (management) ExtensionManagementPanel(shown, {}, { _, _ -> }, {})
                else ChatsHome(shown, {}, {}, { _, _, _ -> }, {}, {}, onEnsureDirectory = { _, _ -> })
            }
        } } } }
        frames()
        // The saved conversations stay as they are; a connection coming back by itself adds no row above them.
        compose.onNodeWithTag("home-sync-state").assertDoesNotExist()
        compose.onNodeWithTag("home-chat-${chat.key.encoded}").assertExists()
        compose.runOnIdle { management = true; grace = grace.at(8_099) }
        frames()
        compose.onNodeWithText("正在连接电脑").assertExists()
        compose.onNodeWithText("电脑已离线").assertDoesNotExist()
        compose.onNodeWithText("已保存的扩展").assertExists()
        lateinit var image: Bitmap
        compose.runOnIdle {
            val view = compose.activity.window.decorView
            image = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(image))
        }
        File("build/reports/connection-grace/management-loading.png").apply { parentFile.mkdirs() }
            .outputStream().use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
        compose.runOnIdle { grace = grace.at(8_100) }
        frames()
        compose.onNodeWithText("电脑已离线").assertExists()
        compose.onNodeWithText("已保存的扩展").assertExists()
        compose.runOnIdle { management = false }
        frames()
        compose.onNodeWithText("正在恢复连接 · 已保留本机记录").assertDoesNotExist()
        compose.onNodeWithTag("home-chat-${chat.key.encoded}").assertExists()
        compose.runOnIdle {
            state = initial.afterConnectionRecovery().copy(online = true, connectionPhase = "ready", mediaConnectionEpoch = 1)
            grace = grace.observe(state, 4_000)
        }
        frames()
        compose.onNodeWithTag("home-sync-state").assertDoesNotExist()
        compose.runOnIdle {
            state = state.copy(online = false, connectionPhase = "recovering")
            grace = grace.observe(state, 4_100)
        }
        frames()
        compose.onNodeWithTag("home-sync-state").assertDoesNotExist()
        compose.onNodeWithTag("home-chat-${chat.key.encoded}").assertExists()
    }
}
