package dev.codexpocket.app.ui

import android.graphics.Bitmap
import androidx.activity.compose.setContent
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h800dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class LocalProviderModelsUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private lateinit var view: android.view.View
    private var saved: LocalProviderDraft? = null
    private val provider = LocalProviderSummary("saved", "我的服务", "https://relay.example/v1", "old-model", "sk-…test")

    private fun content(access: LocalAccess = LocalAccess(), actions: ThisPhoneProviderActions = ThisPhoneProviderActions(),
        loader: LocalProviderModelLoader = { LocalProviderModelResult.Models(emptyList()) }) {
        compose.mainClock.autoAdvance = false
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            view = LocalView.current
            CompositionLocalProvider(LocalPocketGlass provides false,
                LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) { PocketOverlayHost {
                ThisPhoneSheet(true, LocalAccount.SignedOut, null, {}, {}, {}, {}, {}, access = access,
                    onSaveProvider = { saved = it; true }, onFetchModels = loader, providerActions = actions)
            } }
        } } }
        settle()
    }
    private fun settle() { repeat(3) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() } }
    private fun scroll(tag: String, unmerged: Boolean = false): SemanticsNodeInteraction {
        // Check presence without Compose's full error-tree dump, then let semanticsScrollBy finish.
        // Its internal loop cannot make progress with a frozen clock. All kit motion is disabled above.
        compose.waitUntil(5_000) { settle(); compose.onAllNodesWithTag(tag, useUnmergedTree = unmerged).fetchSemanticsNodes().isNotEmpty() }
        val node = compose.onNodeWithTag(tag, useUnmergedTree = unmerged)
        compose.mainClock.autoAdvance = true
        try { node.performScrollTo(); compose.waitForIdle() } finally { compose.mainClock.autoAdvance = false }
        settle()
        return node
    }
    private fun select(id: String) {
        val list = scroll("this-phone-provider-model-list")
        compose.mainClock.autoAdvance = true
        try { list.performScrollToNode(hasTestTag("this-phone-provider-model-option:$id")); compose.waitForIdle() }
        finally { compose.mainClock.autoAdvance = false }
        settle()
        compose.onNodeWithTag("this-phone-provider-model-option:$id").performClick()
        settle()
    }
    private fun add() { scroll("this-phone-add-provider").performClick(); settle() }
    private fun fill() {
        scroll("this-phone-provider-name").performTextReplacement("我的服务"); settle()
        scroll("this-phone-provider-url").performTextReplacement("https://relay.example/v1"); settle()
        scroll("this-phone-provider-key").performTextReplacement("sk-test-key-12345678"); settle()
    }
    private fun fetch() { scroll("this-phone-provider-fetch-models").performClick(); settle() }
    private fun screenshot(name: String) = compose.runOnIdle {
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        try {
            view.draw(android.graphics.Canvas(bitmap))
            java.io.File("build/reports/provider-models/$name.png").also { it.parentFile.mkdirs() }.outputStream().use {
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)
            }
        } finally { bitmap.recycle() }
    }

    @Test fun modelDiscoveryIsOfferedAlongsideManualModelInput() {
        content()
        add()
        compose.onNodeWithTag("this-phone-provider-model").assertExists()
        scroll("this-phone-provider-fetch-models").assertTextContains("获取模型列表")
        compose.onNodeWithTag("this-phone-provider-fetch-models").assertIsNotEnabled()
    }

    @Test fun aLargeCatalogCanBeSearchedSelectedAndThenOverriddenManually() {
        content(loader = { LocalProviderModelResult.Models((1..200).map { "vendor/model-$it" } + "ccs-aggit/gpt-6.1-sol") })
        add(); fill(); fetch()
        scroll("this-phone-provider-model-search").performTextInput("AGGIT")
        settle()
        select("ccs-aggit/gpt-6.1-sol")
        compose.onNodeWithTag("this-phone-provider-model").assertTextContains("ccs-aggit/gpt-6.1-sol")
        scroll("this-phone-provider-model-search")
        screenshot("search-and-selection")
        scroll("this-phone-provider-model").performTextReplacement("manual/model"); settle()
        scroll("this-phone-provider-save").performClick()
        assertEquals("manual/model", saved?.model)
    }

    @Test fun savedProviderRequestsItsOwnKeyWithoutPuttingTheKeyInTheField() {
        var request: LocalProviderModelRequest? = null
        content(LocalAccess(listOf(provider), provider.id)) { request = it; LocalProviderModelResult.Models(listOf("new-model")) }
        scroll("this-phone-provider-edit:saved", unmerged = true).performClick()
        settle(); fetch()
        assertEquals("saved", request?.providerId)
        assertEquals("", request?.apiKey)
        compose.onNodeWithTag("this-phone-provider-key").assertTextContains("留空则继续使用 sk-…test")
        compose.onNodeWithTag("this-phone-provider-model").assertTextContains("old-model")
    }

    @Test fun changingTheAddressCancelsLoadingAndIgnoresALateResult() {
        val gate = CompletableDeferred<LocalProviderModelResult>()
        content { withContext(NonCancellable) { gate.await() } }
        add(); fill(); fetch()
        compose.onNodeWithTag("this-phone-provider-models-loading").assertExists()
        scroll("this-phone-provider-url").performTextReplacement("https://other.example/v1")
        settle()
        compose.onNodeWithTag("this-phone-provider-models-loading").assertDoesNotExist()
        compose.runOnIdle { gate.complete(LocalProviderModelResult.Models(listOf("stale-model"))) }
        settle()
        compose.onNodeWithTag("this-phone-provider-model-search").assertDoesNotExist()
        compose.onNodeWithTag("this-phone-provider-model-option:stale-model").assertDoesNotExist()
    }

    @Test fun changingTheKeyClearsTheOldCatalogAndSearch() {
        content { LocalProviderModelResult.Models(listOf("old-model")) }
        add(); fill(); fetch()
        scroll("this-phone-provider-model-search").performTextInput("no match")
        settle()
        compose.onNodeWithTag("this-phone-provider-models-no-match").assertExists()
        scroll("this-phone-provider-key").performTextReplacement("sk-other-key-12345678")
        settle()
        compose.onNodeWithTag("this-phone-provider-model-search").assertDoesNotExist()
        fetch()
        compose.onNodeWithTag("this-phone-provider-model-option:old-model").assertExists()
    }

    @Test fun closingAndReopeningDoesNotAdoptTheOldFormsRequest() {
        val gate = CompletableDeferred<LocalProviderModelResult>()
        var calls = 0
        content { if (calls++ == 0) withContext(NonCancellable) { gate.await() } else LocalProviderModelResult.Models(listOf("current-model")) }
        add(); fill(); fetch()
        scroll("this-phone-provider-cancel").performClick()
        settle(); add(); fill(); fetch()
        compose.runOnIdle { gate.complete(LocalProviderModelResult.Models(listOf("stale-model"))) }
        settle()
        compose.onNodeWithTag("this-phone-provider-model-option:current-model").assertExists()
        compose.onNodeWithTag("this-phone-provider-model-option:stale-model").assertDoesNotExist()
    }

    @Test fun emptyAuthenticationAndNetworkResultsExplainRecoveryAndKeepManualEntry() {
        var next: LocalProviderModelResult = LocalProviderModelResult.Models(emptyList())
        content { next }
        add(); fill(); fetch()
        compose.onNodeWithTag("this-phone-provider-models-empty").assertTextContains("手动填写模型", substring = true)
        next = LocalProviderModelResult.Failed(LocalProviderModelProblem.Authentication)
        fetch()
        compose.onNodeWithTag("this-phone-provider-models-problem").assertTextContains("鉴权失败", substring = true)
        scroll("this-phone-provider-models-problem")
        screenshot("authentication-failure")
        next = LocalProviderModelResult.Failed(LocalProviderModelProblem.Network)
        fetch()
        compose.onNodeWithTag("this-phone-provider-models-problem").assertTextContains("网络", substring = true)
        scroll("this-phone-provider-model").performTextReplacement("manual/model"); settle()
        scroll("this-phone-provider-save").performClick()
        assertEquals("manual/model", saved?.model)
    }

    @Test fun aModelTheServiceSaysNothingAboutCanBeToldToTakePicturesAndIsSavedThatWay() {
        // Issue #2: the relay's list has ids only, so pictures stayed off with no way to turn them on.
        content(loader = { LocalProviderModelResult.Models(listOf("relay/vision")) })
        add(); fill(); fetch()
        select("relay/vision")
        scroll("this-phone-enabled:relay/vision").assertTextContains("默认")
        scroll("this-phone-model-images:relay/vision").performClick(); settle()
        scroll("this-phone-enabled:relay/vision").assertTextContains("可发图片", substring = true)
        scroll("this-phone-model-effort:relay/vision:high").performClick(); settle()
        scroll("this-phone-model-effort:relay/vision:low").performClick(); settle()
        scroll("this-phone-model-default-effort:relay/vision:high").performClick(); settle()
        scroll("this-phone-model-name:relay/vision").performTextReplacement("看图模型"); settle()
        scroll("this-phone-model-context:relay/vision").performTextReplacement("400k"); settle()
        scroll("this-phone-model-editor:relay/vision")
        screenshot("model-editor")
        scroll("this-phone-provider-save").performClick()
        assertEquals(listOf(LocalProviderModel("relay/vision", listOf("low", "high"), "high", true, imagesChosen = true, displayName = "看图模型", contextWindow = 400_000)),
            saved?.enabledModels)
        assertEquals("relay/vision", saved?.model)
    }

    @Test fun aModelCanBeAskedForAWordBeforeItIsReliedOn() {
        var asked: Pair<LocalProviderModelRequest, String>? = null
        var answer: LocalProviderCheck = LocalProviderCheck.Answered(321)
        content(actions = ThisPhoneProviderActions(check = { request, model -> asked = request to model; answer }))
        add(); fill()
        scroll("this-phone-provider-model").performTextReplacement("manual/model"); settle()
        scroll("this-phone-provider-add-model").performClick(); settle()
        scroll("this-phone-model-check:manual/model").performClick(); settle()
        scroll("this-phone-model-check-result:manual/model").assertTextContains("321 毫秒", substring = true)
        assertEquals("manual/model", asked?.second)
        assertEquals("https://relay.example/v1", asked?.first?.baseUrl)
        answer = LocalProviderCheck.Failed("这个地址没有 Responses 接口（/responses），Codex 无法使用它。")
        scroll("this-phone-model-check:manual/model").performClick(); settle()
        scroll("this-phone-model-check-result:manual/model").assertTextContains("Responses", substring = true)
        screenshot("model-check")
    }

    @Test fun aServiceCopiedFromCcSwitchIsReadOutOfTheClipboardForThePersonToCheck() {
        content()
        val clipboard = compose.activity.getSystemService(android.content.ClipboardManager::class.java)
        clipboard.setPrimaryClip(android.content.ClipData.newPlainText("x", "nothing to read here"))
        scroll("this-phone-import-provider").performClick(); settle(); settle()
        scroll("this-phone-import-problem").assertTextContains("CC Switch", substring = true)
        clipboard.setPrimaryClip(android.content.ClipData.newPlainText("x",
            "ccswitch://v1/import?resource=provider&app=codex&name=My%20Relay&endpoint=https%3A%2F%2Frelay.example%2Fv1&apiKey=sk-relay-0123456789&model=gpt-5.5&notes=hello"))
        scroll("this-phone-import-provider").performClick(); settle()
        scroll("this-phone-imported").assertExists()
        scroll("this-phone-provider-name").assertTextContains("My Relay")
        scroll("this-phone-provider-url").assertTextContains("https://relay.example/v1")
        scroll("this-phone-provider-save").performClick()
        assertEquals(listOf("My Relay", "https://relay.example/v1", "sk-relay-0123456789", "gpt-5.5", "hello"),
            listOf(saved?.name, saved?.baseUrl, saved?.apiKey, saved?.model, saved?.notes))
    }

    @Test fun aSavedServiceCanBeCopiedMovedAndGivenNotesAndAHeader() {
        val other = provider.copy(id = "other", name = "另一个")
        val calls = mutableListOf<String>()
        content(LocalAccess(listOf(provider, other), provider.id), ThisPhoneProviderActions(
            duplicate = { calls += "duplicate:$it"; null }, move = { id, by -> calls += "move:$id:$by" }))
        scroll("this-phone-official")
        screenshot("service-list")
        scroll("this-phone-provider-edit:saved", unmerged = true).performClick(); settle()
        scroll("this-phone-provider-name")
        screenshot("service-form")
        scroll("this-phone-provider-up").assertIsNotEnabled()
        scroll("this-phone-provider-down").performClick(); settle()
        scroll("this-phone-provider-duplicate").performClick(); settle()
        assertEquals(listOf("move:saved:1", "duplicate:saved"), calls)
        scroll("this-phone-provider-more").performClick(); settle()
        scroll("this-phone-provider-notes").performTextReplacement("每月续费"); settle()
        scroll("this-phone-provider-header-name").performTextReplacement("X-Actor"); settle()
        scroll("this-phone-provider-header-value").performTextReplacement("local image"); settle()
        scroll("this-phone-provider-header-add").performClick(); settle()
        scroll("this-phone-provider-header:X-Actor").assertExists()
        scroll("this-phone-provider-save").performClick()
        assertEquals("每月续费", saved?.notes)
        assertEquals(listOf(LocalProviderHeader("X-Actor", "local image")), saved?.headers)
    }
}
