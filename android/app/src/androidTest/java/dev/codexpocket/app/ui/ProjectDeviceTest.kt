package dev.codexpocket.app.ui

import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.test.*
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.isolatedComposeRule
import dev.codexpocket.app.ui.kit.*
import org.junit.*

internal class ProjectDeviceTest {
    @get:Rule val ui = isolatedComposeRule()

    private fun shot(name: String) {
        ui.waitForIdle()
        val bitmap = ui.onRoot().captureToImage().asAndroidBitmap()
        ui.activity.openFileOutput("$name.png",0).use { bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG,100,it) }
    }

    @Test fun adjustAndRestore() {
        val key = ThreadKey("qa-local","qa","animation")
        val repo = PocketRepository(ui.activity,taskLocation = "qa-project")
        val owner = WidgetOwner(repo,key,"demo")
        val text = "试试这段文字的渐显节奏。\n\n```pocket_ui\n" +
            """{"title":"文字渐显效果","type":"animation","sample":"每个字从浅到深，前面的文字保持不动。"}""" + "\n```"
        ui.setContent {
            PocketTheme("light") { PocketBackdrop { ProvideMarkdownRendering {
                PSurface(Modifier.fillMaxSize()) {
                    Column(Modifier.padding(16.dp)) { MarkdownText(text,"demo",widget = owner) }
                }
            } } }
        }
        ui.waitUntil(8000) { ui.onAllNodesWithText("采用").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithContentDescription("渐显时长").performTouchInput { click(percentOffset(.75f,.5f)) }
        ui.onNodeWithText("播放").performClick()
        shot("project-demo")
        val spec = parseWidget(text.substringAfter("pocket_ui\n").substringBefore("\n```"))!!
        Assert.assertTrue(spec.values(ui.activity,owner.key(0)).values.first().toInt() > 400)
    }

    @Test fun compareAndMark() {
        var sent = 0
        ui.setContent {
            PocketTheme("dark") { PocketBackdrop {
                PSurface(Modifier.fillMaxSize()) {
                    Column(Modifier.padding(14.dp)) {
                        val colors = Pocket.colors
                        val images = remember { listOf(colors.fillStrong,colors.accent).map { tint ->
                            android.graphics.Bitmap.createBitmap(640,640,android.graphics.Bitmap.Config.ARGB_8888).apply {
                                eraseColor(colors.sunken.toArgb())
                                android.graphics.Canvas(this).drawRoundRect(50f,120f,590f,380f,36f,36f,android.graphics.Paint().apply { color = tint.toArgb() })
                            }
                        } }
                        PictureCompare(images[0],images[1],true) { _, bytes -> sent = bytes.size }
                    }
                }
            } }
        }
        ui.onNodeWithText("圈选").performClick()
        ui.onRoot().performTouchInput { swipe(percentOffset(.3f,.2f),percentOffset(.7f,.36f)) }
        shot("project-compare")
        ui.onNodeWithText("加入草稿").performClick()
        Assert.assertTrue(sent > 1000)
    }

    @Test fun sharePages() {
        val repo = PocketRepository(ui.activity,taskLocation = "qa-share")
        val chat = ChatEntity(ThreadKey("qa-local","qa","share"),"r","desktop","demo","","D:/Pocket",0L,"idle",false)
        val user = TimelineItem("a","1","userMessage","文字能更丝滑吗？",complete = true)
        val reply = TimelineItem("a","2","agentMessage","把新字的渐显时间调到 180 ms，旧字保持稳定。\n".repeat(60),complete = true)
        val timeline = NativeTimeline(items = listOf(user,reply).associateBy { it.key })
        ui.setContent {
            PocketTheme("light") { PocketBackdrop {
                ShareMessages(repo.projects.location,timeline,user,{},chat)
            } }
        }
        ui.onNode(hasText("把新字",substring = true)).performClick()
        ui.onNodeWithText("预览").performClick()
        ui.waitUntil(15000) { ui.onAllNodesWithContentDescription("预览").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithContentDescription("预览").performTouchInput {
            swipe(percentOffset(.08f,.08f), percentOffset(.66f,.13f))
        }
        ui.onNodeWithText("下一页").assertIsEnabled().performClick()
        ui.onNodeWithText("上一页").assertIsEnabled().performClick()
        ui.onNodeWithText("撤销遮挡").assertIsEnabled()
        val bounds = ui.onNodeWithContentDescription("预览").fetchSemanticsNode().boundsInRoot
        val preview = ui.onRoot().captureToImage().asAndroidBitmap()
        val row = (bounds.top + bounds.height*.105f).toInt()
        val left = (bounds.left + bounds.width/4).toInt()
        val ink = preview.getPixel(left,row)
        Assert.assertTrue(android.graphics.Color.red(ink) < 100)
        Assert.assertTrue((left..bounds.center.x.toInt()).all { preview.getPixel(it,row) == ink })
        shot("project-share")
    }

    @Test fun followAndAccept() {
        val repo = PocketRepository(ui.activity,taskLocation = "qa-accept")
        val key = ThreadKey("qa-project","qa","chat")
        val chat = ChatEntity(key,"r","desktop","demo","","D:/Pocket",0L,"idle",false)
        val item = TimelineItem("a","1","userMessage","优化对话文字渐显效果", complete = true)
        repo.projects.forget(key.computerId)
        repo.projects.follow(chat,item,item.text,NativeTimeline(completedTurns = setOf("a")))
        ui.setContent {
            PocketTheme("light") { PocketBackdrop {
                TaskCenter(remember { TaskActions(repo) },PocketState(chats = listOf(chat),computerId = key.computerId)) {}
            } }
        }
        ui.onNodeWithText("确认完成").assertExists()
        shot("project-tasks")
        ui.onNodeWithText("确认完成").performClick()
        ui.onNodeWithText("重新打开").performClick()
        ui.onNodeWithText("确认完成").assertExists()
    }
}
