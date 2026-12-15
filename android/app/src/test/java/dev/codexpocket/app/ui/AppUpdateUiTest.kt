package dev.codexpocket.app.ui

import android.graphics.Bitmap
import androidx.activity.compose.setContent
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Updating is said in the middle of the screen: the look that was asked for, and the one offer that was not. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AppUpdateUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val tag = "v0.7.1-rc.20261202.90"
    private val base = "https://github.com/${AppReleases.REPOSITORY}/releases/download/$tag"
    private val release = """{"tag_name":"$tag","name":"Codex Pocket","draft":false,"html_url":"https://github.com/${AppReleases.REPOSITORY}/releases/tag/$tag",
        "body":"## 这一版\n\n- 更新在屏幕中间说\n- 新版本先下载好再问",
        "assets":[{"name":"codex-pocket.apk","size":2048,"browser_download_url":"$base/codex-pocket.apk"}]}"""
    private fun http(latest: String) = OkHttpClient.Builder().addInterceptor(Interceptor { chain ->
        val url = chain.request().url.toString()
        val body = if (url == AppReleases.LATEST) latest.toByteArray() else ByteArray(2048) { 7 }
        Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("x")
            .body(body.toResponseBody("application/octet-stream".toMediaType())).build()
    }).build()

    private fun show(content: @Composable () -> Unit) {
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") { CompositionLocalProvider(LocalPocketGlass provides false,
                LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) { PocketOverlayHost { content() } } }
        } }
        compose.waitForIdle()
    }
    private fun capture(name: String) = compose.runOnIdle {
        val view = compose.activity.window.decorView
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        view.draw(android.graphics.Canvas(bitmap))
        java.io.File("build/reports/update/$name.png").also { it.parentFile.mkdirs() }.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        bitmap.recycle()
    }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()

    @Test fun lookingForANewerVersionIsADialogInTheMiddleOfTheScreen() {
        val updater = AppUpdater(compose.activity, "0.7.1-rc.20261202.90", http(release))
        show { AppUpdateDialog(updater, "0.7.1-rc.20261202.90") {} }
        compose.waitUntil(10_000) { exists("update-current") }
        compose.onNodeWithText("已经是最新版本").assertIsDisplayed()
        val root = compose.onRoot().fetchSemanticsNode().boundsInRoot
        val shown = compose.onNodeWithTag("update-dialog").fetchSemanticsNode().boundsInRoot
        assertTrue("It stands clear of the bottom edge: $shown in $root", shown.bottom < root.bottom * .8f && shown.top > root.height * .2f)
        capture("dialog-current")
    }

    @Test fun aVersionFetchedByItselfIsOfferedOnceAndLeavesWhenAnswered() {
        compose.activity.getSharedPreferences("app-update", android.content.Context.MODE_PRIVATE).edit().clear().commit()
        val updater = AppUpdater(compose.activity, "0.7.1-rc.20261201.89", http(release), unmetered = { true })
        updater.verify = { found, file -> AppUpdateState.Ready(found, file) }
        show { AppUpdatePrompt(updater) }
        assertFalse(exists("update-prompt"))
        updater.checkQuietly()
        runBlocking { withTimeout(10_000) { updater.offer.first { it != null } } }
        compose.waitUntil(10_000) { exists("update-prompt") }
        compose.onNodeWithText("新版本已下载好").assertIsDisplayed()
        compose.onNodeWithTag("update-prompt-version").assertTextEquals("0.7.1-rc.20261202.90")
        compose.onNodeWithText("新版本先下载好再问").assertIsDisplayed()
        capture("prompt")
        compose.onNodeWithTag("update-prompt-later").performClick()
        compose.waitUntil(10_000) { !exists("update-prompt") }
        assertNull(updater.offer.value)
        // Asked again, the look finds what is already here and keeps quiet about it.
        assertTrue(updater.state.value is AppUpdateState.Ready)
    }
}
