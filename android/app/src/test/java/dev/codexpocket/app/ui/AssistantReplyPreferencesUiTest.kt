package dev.codexpocket.app.ui

import android.app.Application
import android.graphics.Bitmap
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.*
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.text.AnnotatedString
import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import org.junit.*
import org.junit.Assert.*
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(application=Application::class,sdk=[35],qualifiers="zh-rCN-w360dp-h800dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AssistantReplyPreferencesUiTest {
    @get:Rule val compose=createEmptyComposeRule()
    private lateinit var activity:ActivityController<ComponentActivity>
    private val original=AssistantSettings("我的角色", "我的语气", "work", "Asia/Shanghai",
        coordinatorModel="chief",effort="low",coordinatorEffort="high",catchphrase="交给我。")
    private var state by mutableStateOf(AssistantUiState(AssistantSnapshot(enabled=true,ready=true,runtimeId="r",scopeId="scope",fresh=true,settings=original),computerId="preferences-ui"))
    private val actions=mutableListOf<AssistantAction>()
    private fun content() {
        compose.mainClock.autoAdvance=false
        compose.runOnUiThread {
            activity=Robolectric.buildActivity(ComponentActivity::class.java).setup()
            activity.get().setContent { AssistantTestTheme { PocketBackdrop {
                AssistantSettingsPage(state,emptyList(),listOf(AssistantRuntimeChoice("r","电脑")),true,{actions+=it()})
            } } }
        }
        frames()
    }
    private fun frames() { repeat(24) {compose.mainClock.advanceTimeBy(16);compose.waitForIdle()} }
    private fun reveal(tag:String):SemanticsNodeInteraction {
        // A frozen frame clock cannot advance ScrollToNode's repeated lazy-list search.
        val index=when(tag) {
            "assistant-personality" -> 4
            "assistant-tone" -> 5
            "assistant-catchphrase" -> 6
            "assistant-save-settings" -> 10
            else -> 3
        }
        compose.onNodeWithTag("assistant-settings-list").performScrollToIndex(index);frames()
        return compose.onNodeWithTag(tag)
    }
    private fun field(tag:String,value:String) = reveal(tag).assert(SemanticsMatcher.expectValue(SemanticsProperties.EditableText,AnnotatedString(value)))
    private fun saved(settings:AssistantSettings) {compose.runOnIdle {state=state.copy(snapshot=state.snapshot!!.copy(settings=settings))};frames()}
    @After fun close() {if(::activity.isInitialized) compose.runOnUiThread {activity.close()} }

    @Test fun presetsOnlyChangeRoleAndToneWhenTappedAndNeverOverwriteCatchphrase() {
        content()
        field("assistant-personality",original.personality)
        field("assistant-tone",original.tone)
        field("assistant-catchphrase",original.catchphrase)
        reveal("assistant-save-settings").assertIsNotEnabled()
        assertTrue(actions.isEmpty())
        reveal("assistant-style:brief").performClick();frames()
        field("assistant-catchphrase",original.catchphrase)
        // A preset remains an editable draft, not an immediate request.
        reveal("assistant-tone").performTextReplacement("重点先说，像平常聊天一样");frames()
        assertTrue(actions.isEmpty())
        reveal("assistant-save-settings").assertIsEnabled().performClick();frames()
        val patch=actions.single().params.obj("patch")
        assertEquals(setOf("personality","tone"),patch.keys)
        assertEquals("重点先说，像平常聊天一样",patch.string("tone"))
        assertNotEquals(original.personality,patch.string("personality"))
        saved(original.copy(personality=patch.string("personality")!!,tone=patch.string("tone")!!))
        reveal("assistant-save-settings").assertIsNotEnabled()
        reveal("assistant-personality")
        compose.runOnIdle {
            val decor=activity.get().window.decorView
            val bitmap=Bitmap.createBitmap(decor.width,decor.height,Bitmap.Config.ARGB_8888)
            decor.draw(android.graphics.Canvas(bitmap))
            val file=File("build/assistant-fixtures/reply-preferences.png");file.parentFile!!.mkdirs()
            file.outputStream().use {bitmap.compress(Bitmap.CompressFormat.PNG,100,it)}
        }
    }

    @Test fun clearingCatchphraseRetainsDraftAndCommandAcrossUnrelatedReadbackUntilConfirmed() {
        content()
        reveal("assistant-catchphrase").performTextReplacement("");frames()
        reveal("assistant-save-settings").performClick();frames()
        val first=actions.single()
        assertNotNull(first.commandId)
        assertEquals(buildJsonObject {put("catchphrase","")},first.params.obj("patch"))
        compose.runOnIdle {state=state.copy(error="保存结果尚未确认")};frames()
        saved(original.copy(model="new-work",coordinatorModel="new-chief",tone="电脑更新的语气"))
        field("assistant-catchphrase","")
        field("assistant-tone","电脑更新的语气")
        reveal("assistant-save-settings").assertIsEnabled().performClick();frames()
        assertEquals(first.commandId,actions.last().commandId)
        assertEquals(first.params,actions.last().params)
        saved(state.snapshot!!.settings!!.copy(catchphrase=""))
        reveal("assistant-save-settings").assertIsNotEnabled()
    }

    @Test fun catchphraseUtf8LimitDisablesSavingWithoutDiscardingTheDraft() {
        content()
        val tooLong="好".repeat(342)
        reveal("assistant-catchphrase").performTextReplacement(tooLong);frames()
        reveal("assistant-save-settings").assertIsNotEnabled()
        field("assistant-catchphrase",tooLong)
        reveal("assistant-catchphrase").performTextReplacement("好".repeat(341));frames()
        reveal("assistant-save-settings").assertIsEnabled().performClick()
        assertEquals(setOf("catchphrase"),actions.single().params.obj("patch").keys)
        assertEquals("好".repeat(341),actions.single().params.obj("patch").string("catchphrase"))
    }
}
