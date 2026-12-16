package dev.codexpocket.app.ui

import androidx.compose.runtime.*
import androidx.compose.foundation.layout.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.test.*
import dev.codexpocket.app.isolatedComposeRule
import dev.codexpocket.app.ui.kit.*
import org.junit.*

internal class InkDeviceTest {
    @get:Rule val ui = isolatedComposeRule()

    @Test fun simultaneousInk() {
        val sentence = "今天我们要做的，是让每一个新出现的字，像墨水一样慢慢变实。\n\nKeep **bold text** and [links](https://example.org) intact. 🙂\n\n接下来检查换行、标点、重复停顿与结束时的表现。"
        var received by mutableStateOf("今天")
        ui.mainClock.autoAdvance = false
        ui.setContent {
            PocketTheme("light") { ProvideMarkdownRendering {
                PSurface(Modifier.fillMaxSize()) {
                    val shown = rememberStreamedText("ab", received, received != sentence)
                    Column(Modifier.fillMaxSize().padding(18.dp)) {
                        for (style in InkStyle.entries) {
                            Column(Modifier.weight(1f)) {
                                PText("渐显 · ${style.millis} ms", color = Pocket.colors.inkMuted)
                                Spacer(Modifier.height(10.dp))
                                CompositionLocalProvider(LocalInkStyle provides style) {
                                    MarkdownText(shown, "ab:$style", writing = received != sentence)
                                }
                            }
                        }
                    }
                }
            } }
        }
        ui.waitForIdle()
        for (i in 4..sentence.length + 2 step 3) {
            ui.runOnUiThread { received = sentence.take(streamCut(sentence, i)) }
            repeat(6) {
                ui.mainClock.advanceTimeBy(16)
                ui.waitForIdle()
                android.os.SystemClock.sleep(10)
            }
        }
        repeat(35) { ui.mainClock.advanceTimeBy(16); ui.waitForIdle() }
        val root = ui.activity.window.decorView
        fun count(v: android.view.View): Int = when (v) {
            is android.widget.TextView -> if (v.text.endsWith("表现。")) 1 else 0
            is android.view.ViewGroup -> (0 until v.childCount).sumOf { count(v.getChildAt(it)) }
            else -> 0
        }
        ui.waitUntil(5000) {
            ui.mainClock.advanceTimeBy(16)
            ui.runOnUiThread { count(root) == 2 }
        }
        android.os.SystemClock.sleep(700)
    }
}
