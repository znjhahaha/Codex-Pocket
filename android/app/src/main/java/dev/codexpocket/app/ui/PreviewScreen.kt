package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import android.annotation.SuppressLint
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.webkit.ConsoleMessage
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import dev.codexpocket.wire.WireException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlin.coroutines.resume
import kotlin.math.roundToInt

/** How a finger is taken by the page: by the page itself, as pointing at one thing, or as drawing a box round several. */
internal enum class PreviewMode { Browse, Tap, Box }

/** What one preview is showing and what its page has said. It lives as long as the preview is on screen. */
internal class PreviewSession(val port: Int, private val baseline: MutableState<Pair<Int,PageShot>?> = mutableStateOf(null)) {
    var proxy by mutableStateOf<PreviewProxy?>(null)
    var failure by mutableStateOf<String?>(null)
    var attempt by mutableIntStateOf(0)
    var title by mutableStateOf("")
    var path by mutableStateOf("/")
    var loading by mutableStateOf(true)
    var progress by mutableFloatStateOf(0f)
    var desktop by mutableStateOf(false)
    var logs by mutableStateOf(listOf<PreviewLog>())
    var mode by mutableStateOf(PreviewMode.Browse)
    val annotating get() = mode != PreviewMode.Browse
    var pins by mutableStateOf(listOf<PreviewPin>())
    /** The mark being talked about: the one just made, or tapped again on the page, or in the list. */
    var selected by mutableIntStateOf(0)
    /** Counts the times the page said it holds all the marks it can; the screen says so for a moment each time. */
    var full by mutableIntStateOf(0)
    /** The list over the foot of the page is open; closed it is one line, and the page is in full view. */
    var tray by mutableStateOf(true)
    /** Pictures of the marks are being taken for a hand-over. */
    var shooting by mutableStateOf(false)
    /** How much of the page's height nothing of ours covers; what is pointed out is brought into that part. */
    var room = 1f
    var web: WebView? = null
    var before: PageShot?
        get() = baseline.value?.takeIf { it.first == port }?.second
        set(value) { baseline.value = value?.let { port to it } }
    var comparing by mutableStateOf(false)
    private var numbered = 0
    /** Which of the two lists is open: what the reader pointed at, or what Codex found. */
    enum class Panel { Pins, Review }
    var panel by mutableStateOf(Panel.Pins)
    var review by mutableStateOf<PreviewEvaluation?>(null)
    var reviewing by mutableStateOf(false)
    var reviewFailure by mutableStateOf<String?>(null)
    /** The popover that chooses which model looks, and the capsule or action it opens from. */
    var modelMenu by mutableStateOf(false)
    var modelAnchor: androidx.compose.ui.geometry.Rect? = null
    /** The issues the reader agrees with. Nothing Codex found goes anywhere until it is ticked. */
    var chosen by mutableStateOf(setOf<Int>())
    /** The issue last pointed out on the page. */
    var pointed by mutableIntStateOf(0)
    /** The page as Codex was shown it, and how big it was then: what goes with its findings, whatever the page looks like later. */
    var reviewPicture: ByteArray? = null
    var reviewViewport: Pair<Int, Int> = 0 to 0
    var reviewPath: String = "/"
    var reviewDesktop: Boolean = false
    /** How many documents this preview has loaded: a page loaded again has whatever was changed meanwhile. */
    var loads by mutableIntStateOf(0)
    /** The document on screen is the browser's own word that the page could not be had: nothing of the page to keep a picture of. */
    var unreachable by mutableStateOf(false)
    private fun inspect(call: String) { web?.evaluateJavascript("window.__pocketInspect&&__pocketInspect.$call", null) }
    private fun open() = String.format(java.util.Locale.ROOT, "%.2f", room.coerceIn(.2f, 1f))
    fun choose(id: Int, on: Boolean) { chosen = if (on) chosen + id else chosen - id }
    fun show(issue: PreviewIssue) {
        pointed = issue.id
        if (issue.selector.isNotBlank()) inspect("show(${JsonPrimitive(issue.selector)},${open()})")
    }

    fun report(kind: PreviewLog.Kind, message: String, source: String = "") {
        PreviewReport.log(kind, message, source, proxy?.origin.orEmpty())?.let { logs = PreviewReport.add(logs, it) }
    }
    fun failed(method: String, path: String, status: Int) {
        PreviewReport.failedRequest(method, path, status)?.let { logs = PreviewReport.add(logs, it) }
    }
    /** The page made a mark. It numbers its own, so the list and the page cannot come to disagree. */
    fun picked(json: String) {
        val pin = PreviewReport.pin(json, numbered + 1) ?: return
        if (pins.any { it.number == pin.number }) return
        if (pins.size >= PreviewReport.MAX_PINS) { inspect("remove(${pin.number})"); full++; return }
        // The first mark leaves the page in full view: more are usually pointed at before anything is written.
        if (pins.isEmpty()) tray = false
        numbered = maxOf(numbered, pin.number)
        pins = pins + pin
        selected = pin.number
        panel = Panel.Pins
    }
    /** The page says something about its marks: one was tapped again, or there is no room for another. */
    fun marked(kind: String, number: Int) {
        when (kind) {
            "select" -> if (pins.any { it.number == number }) { selected = number; panel = Panel.Pins; tray = true }
            "full" -> full++
        }
    }
    /** A mark picked out in the list is shown on the page. */
    fun select(number: Int) { selected = number; inspect("select($number,${open()})") }
    fun note(number: Int, text: String) { pins = pins.map { if (it.number == number) it.copy(note = text.take(500)) else it } }
    fun remove(number: Int) { pins = pins.filterNot { it.number == number }; if (selected == number) selected = 0; inspect("remove($number)") }
    fun clear() { pins = emptyList(); numbered = 0; selected = 0; inspect("clear()") }
    /** A new document has no marks on it: the page's pins went with the page. */
    fun navigated() { pins = emptyList(); numbered = 0; selected = 0; loads++; unreachable = false }
    fun annotate(next: PreviewMode) {
        mode = next
        if (next != PreviewMode.Browse) panel = Panel.Pins
        inspect(when (next) { PreviewMode.Browse -> "disable()"; PreviewMode.Tap -> "enable('tap')"; PreviewMode.Box -> "enable('box')" })
    }
    fun annotate(on: Boolean) = annotate(if (on) PreviewMode.Tap else PreviewMode.Browse)
}

/**
 * What a preview may ask of the conversation it was opened from. Nothing leaves a preview any other way, and
 * nothing is sent that the reader did not write, point at or tick.
 */
internal class PreviewLink(
    /** Words, and the pictures that show what they are about, left in the draft for the reader to finish and send. */
    val onDraft: (String, List<ByteArray>) -> Unit,
    /** The same, sent as a message of its own while the preview stays open. Null where that is never offered. */
    val onSend: ((String, List<ByteArray>) -> Unit)? = null,
    /** Why it cannot be sent right now, in the reader's words; null when it can. */
    val blocked: String? = null,
    val work: PreviewWork = PreviewWork(),
    /** What Codex is waiting for the reader to allow or answer in this conversation. */
    val approvals: List<PendingApproval> = emptyList(),
    val answerable: Boolean = false,
    val onRespond: (PendingApproval, JsonObject) -> Unit = { _, _ -> },
    /** Has a separate, read-only Codex look the page over. Null when the computer cannot. */
    val evaluate: (suspend (page: String, picture: ByteArray?, choice: PreviewModelChoice) -> PreviewEvaluation)? = null,
    /**
     * The models that look can be made with; what the next look is made with ([choice]) and what the reader set for
     * looks ([saved], which is what [onChoice] takes: with no model of its own a look follows the conversation's,
     * [conversation], when it can be shown pictures); whether the computer takes an effort too, and whether it can
     * have the evaluator read the conversation's project ([code]).
     */
    val models: List<NativeModel> = emptyList(),
    val choice: PreviewModelChoice = PreviewModelChoice(),
    val efforts: Boolean = false,
    val onChoice: (PreviewModelChoice) -> Unit = {},
    val saved: PreviewModelChoice = choice,
    val conversation: String? = null,
    val code: Boolean = false,
    val baseline: MutableState<Pair<Int,PageShot>?> = mutableStateOf(null),
    /** The conversation's pictures of this page across its turns. Null where none are kept. */
    val timeline: PageTimelineLink? = null,
)

/** What the page can measure of itself, asked of the inspector. Null from a page that does not answer in time. */
private suspend fun previewAudit(web: WebView): JsonObject? = withTimeoutOrNull(4_000) {
    suspendCancellableCoroutine { continuation ->
        web.evaluateJavascript("window.__pocketInspect?__pocketInspect.audit():null") { continuation.resume(PreviewReview.audit(it)) }
    }
}

/** Calls from the page arrive on a thread of the WebView's; what they say is handed to the main thread as plain strings. */
private class PreviewBridge(private val session: PreviewSession) {
    private val main = Handler(Looper.getMainLooper())
    @JavascriptInterface fun log(kind: String?, message: String?, source: String?) {
        val level = when (kind) { "error" -> PreviewLog.Kind.Error; "warn" -> PreviewLog.Kind.Warning; "request" -> PreviewLog.Kind.Request; else -> return }
        main.post { session.report(level, message.orEmpty(), source.orEmpty()) }
    }
    @JavascriptInterface fun pick(json: String?) { main.post { session.picked(json.orEmpty()) } }
    @JavascriptInterface fun mark(kind: String?, number: Int) { main.post { session.marked(kind.orEmpty(), number) } }
}

private const val DESKTOP_WIDTH = 1280
private const val DESKTOP_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"

@SuppressLint("SetJavaScriptEnabled")
private fun previewWebView(context: android.content.Context, session: PreviewSession, proxy: PreviewProxy): WebView = WebView(context).apply {
    val phoneAgent = settings.userAgentString
    settings.javaScriptEnabled = true
    settings.domStorageEnabled = true
    settings.allowFileAccess = false
    settings.allowContentAccess = false
    settings.setSupportZoom(true)
    settings.builtInZoomControls = true
    settings.displayZoomControls = false
    settings.userAgentString = phoneAgent + proxy.agentSuffix
    tag = phoneAgent
    setBackgroundColor(android.graphics.Color.WHITE)
    addJavascriptInterface(PreviewBridge(session), PreviewScripts.BRIDGE)
    fun own(uri: Uri?) = uri != null && uri.scheme == "http" && uri.host == proxy.localHost && uri.port == proxy.localPort
    fun shown(url: String?) = runCatching { Uri.parse(url) }.getOrNull()?.takeIf(::own)?.let {
        (it.encodedPath ?: "/") + (it.encodedQuery?.let { q -> "?$q" } ?: "") + (it.encodedFragment?.let { f -> "#$f" } ?: "")
    } ?: session.path
    fun prepare(view: WebView) {
        view.evaluateJavascript(PreviewScripts.INSPECT, null)
        if (session.desktop) view.evaluateJavascript("window.__pocketInspect&&__pocketInspect.viewport($DESKTOP_WIDTH)", null)
        when (session.mode) {
            PreviewMode.Browse -> Unit
            PreviewMode.Tap -> view.evaluateJavascript("window.__pocketInspect&&__pocketInspect.enable('tap')", null)
            PreviewMode.Box -> view.evaluateJavascript("window.__pocketInspect&&__pocketInspect.enable('box')", null)
        }
    }
    webViewClient = object : WebViewClient() {
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            if (own(request.url)) return false
            // A link that leaves the computer's page is the browser's business, not the preview's.
            runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, request.url).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            return true
        }
        override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) { session.loading = true; session.path = shown(url); session.navigated(); prepare(view) }
        override fun onPageFinished(view: WebView, url: String?) { session.loading = false; session.path = shown(url); session.title = view.title.orEmpty(); prepare(view) }
        override fun doUpdateVisitedHistory(view: WebView, url: String?, isReload: Boolean) { session.path = shown(url) }
        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (request.isForMainFrame) { session.loading = false; session.unreachable = true; session.report(PreviewLog.Kind.Request, "页面打不开：${error.description}", request.url.encodedPath.orEmpty()) }
        }
        override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) {
            if (request.isForMainFrame) session.unreachable = true
            if (own(request.url)) session.failed(request.method, request.url.encodedPath.orEmpty(), response.statusCode)
        }
    }
    webChromeClient = object : WebChromeClient() {
        override fun onProgressChanged(view: WebView, newProgress: Int) { session.progress = newProgress / 100f }
        override fun onReceivedTitle(view: WebView, title: String?) { session.title = title.orEmpty() }
        override fun onConsoleMessage(message: ConsoleMessage): Boolean {
            val kind = when (message.messageLevel()) {
                ConsoleMessage.MessageLevel.ERROR -> PreviewLog.Kind.Error
                ConsoleMessage.MessageLevel.WARNING -> PreviewLog.Kind.Warning
                else -> return true
            }
            session.report(kind, message.message().orEmpty(), runCatching { Uri.parse(message.sourceId()).encodedPath }.getOrNull().orEmpty() + ":" + message.lineNumber())
            return true
        }
    }
    session.web = this
    loadUrl(proxy.origin + session.path)
}

/** The page as wide as a desk, or as wide as the phone. */
private fun applyViewport(session: PreviewSession, proxy: PreviewProxy) {
    val web = session.web ?: return
    val phoneAgent = web.tag as? String ?: return
    web.settings.useWideViewPort = session.desktop
    web.settings.loadWithOverviewMode = session.desktop
    web.settings.userAgentString = (if (session.desktop) DESKTOP_AGENT else phoneAgent) + proxy.agentSuffix
    web.reload()
}

/** What is on the WebView now, pins and all, drawn no wider than is worth sending. */
internal fun previewFrame(web: WebView): Bitmap? {
    if (web.width <= 0 || web.height <= 0) return null
    val scale = minOf(1f, 1440f / web.width)
    return runCatching {
        val bitmap = Bitmap.createBitmap((web.width * scale).toInt().coerceAtLeast(1), (web.height * scale).toInt().coerceAtLeast(1), Bitmap.Config.ARGB_8888)
        val canvas = android.graphics.Canvas(bitmap)
        canvas.scale(scale, scale)
        canvas.translate(-web.scrollX.toFloat(), -web.scrollY.toFloat())
        web.draw(canvas)
        bitmap
    }.getOrNull()
}

/** The same, small enough to send. */
internal fun previewPicture(web: WebView): ByteArray? = previewFrame(web)?.let { bitmap ->
    runCatching {
        val out = java.io.ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, 86, out)
        out.toByteArray()
    }.also { bitmap.recycle() }.getOrNull()
}

/**
 * Pictures of the page for a hand-over, with which marks each one shows. Marks a screen apart cannot be in one
 * picture, so the page is put back where each mark was made and photographed there; marks that share a screen share a
 * picture. Afterwards the page is where the reader left it. No WebView (a test's stand-in), no pictures.
 */
internal suspend fun previewShots(session: PreviewSession): List<Pair<ByteArray, List<Int>>> {
    val web = session.web ?: return emptyList()
    val order = session.pins.map { it.number }
    if (order.isEmpty()) return emptyList()
    suspend fun ask(call: String): String? = withTimeoutOrNull(1_500) {
        suspendCancellableCoroutine { continuation -> web.evaluateJavascript("window.__pocketInspect?__pocketInspect.$call:null") { continuation.resume(it) } }
    }
    val home = PreviewReport.scrolled(ask("where()"))
    // A picture is of the marks as they are for Codex: none of them drawn as the one being talked about.
    ask("rest()")
    val shots = mutableListOf<Pair<ByteArray, List<Int>>>()
    val left = order.toMutableList()
    try {
        while (left.isNotEmpty() && shots.size < PreviewReport.MAX_SHOTS) {
            val first = left.first()
            ask("reveal($first)")
            // The page draws where it now is, and the marks settle on their elements, before it is photographed.
            repeat(2) { withFrameNanos { } }
            pocketPause(140)
            val shown = (listOf(first) + PreviewReport.numbers(ask("inView()"))).filter { it in left }.distinct().sortedBy(order::indexOf)
            val picture = previewPicture(web) ?: break
            shots += picture to shown
            left.removeAll(shown)
        }
    } finally {
        home?.let { (x, y) -> web.evaluateJavascript("window.__pocketInspect&&__pocketInspect.back($x,$y)", null) }
    }
    return shots
}

/**
 * A page from the computer, a page of its own over the conversation it belongs to: it arrives and leaves the way
 * every standalone page of the app does, and follows the back gesture. [link] is the only way anything leaves it.
 */
@Composable
internal fun PreviewHost(port: Int?, open: suspend (Int) -> PreviewProxy, onClose: () -> Unit, link: PreviewLink,
    path: String? = null,
    content: @Composable (PreviewSession, PreviewProxy) -> Unit = { session, proxy -> PreviewWeb(session, proxy) }) {
    if (port == null) return
    PocketPageOverlay("预览 localhost:$port", onClose) { key(port, path) { PreviewScreen(port, open, onClose, link, path, content = content) } }
}

@Composable
private fun PreviewWeb(session: PreviewSession, proxy: PreviewProxy) {
    AndroidView(factory = { previewWebView(it, session, proxy) }, modifier = Modifier.fillMaxSize().testTag("preview-web"),
        onRelease = { web -> session.web = null; web.stopLoading(); web.destroy() })
}

@Composable
internal fun PreviewScreen(port: Int, open: suspend (Int) -> PreviewProxy, onClose: () -> Unit, link: PreviewLink,
    path: String? = null,
    camera: (PreviewSession) -> PageShot? = { it.frame() },
    content: @Composable (PreviewSession, PreviewProxy) -> Unit) {
    val c = Pocket.colors
    val session = remember(port) { PreviewSession(port,link.baseline) }
    val scope = rememberCoroutineScope()
    var problems by remember { mutableStateOf(false) }
    var asking by remember { mutableStateOf(false) }
    var reviewJob by remember { mutableStateOf<Job?>(null) }
    // Codex has just finished in this conversation: said for a moment, with the way to see the result.
    var finished by remember { mutableStateOf(false) }
    var lastPhase by remember { mutableStateOf(link.work.phase) }
    LaunchedEffect(link.work.phase) {
        val before = lastPhase
        lastPhase = link.work.phase
        if (link.work.busy) finished = false
        else if (before == PreviewWork.Phase.Working || before == PreviewWork.Phase.Asking) { finished = true; pocketPause(45_000); finished = false }
    }
    // Loaded again, by the reader, by hot reload or from the capsule, the page shows the change: nothing is left to say.
    LaunchedEffect(session.loads) { finished = false }
    // A question from Codex is put in front of the reader where they are, once; put aside, it is reopened from the capsule.
    LaunchedEffect(link.approvals.isNotEmpty()) { asking = link.approvals.isNotEmpty() }
    val density = androidx.compose.ui.platform.LocalDensity.current.density
    LaunchedEffect(session, session.attempt) {
        session.failure = null
        try { session.proxy = open(port).also {
            session.title = it.title.orEmpty()
            session.path = path?.let(PreviewReport::relativePath) ?: it.startPath
        } }
        catch (cancelled: kotlinx.coroutines.CancellationException) { throw cancelled }
        catch (failure: Exception) { session.failure = PreviewReport.refusal((failure as? WireException)?.code, port) }
    }
    DisposableEffect(session) { onDispose { session.proxy?.close(); session.proxy = null } }
    BackHandler {
        val web = session.web
        when {
            session.annotating -> session.annotate(PreviewMode.Browse)
            web != null && web.canGoBack() -> web.goBack()
            else -> onClose()
        }
    }
    fun viewport(): Pair<Int, Int> {
        val web = session.web ?: return 0 to 0
        val width = (web.width / density).roundToInt().coerceAtLeast(1)
        val height = (web.height / density).roundToInt().coerceAtLeast(1)
        return if (session.desktop) DESKTOP_WIDTH to (DESKTOP_WIDTH.toFloat() * height / width).roundToInt() else width to height
    }
    /** Sent now, with the page left open to watch the change arrive; or left in the draft, and back to the conversation. */
    fun handOver(text: String, pictures: List<ByteArray>, send: Boolean): Boolean {
        val direct = link.onSend
        if (send && direct != null && link.blocked == null) { direct(text, pictures); return true }
        link.onDraft(text, pictures)
        onClose()
        return false
    }
    if (session.comparing) ComparePicker(session, { session.comparing = false }, link.timeline) { text, pictures ->
        handOver(text, pictures, false)
    }
    link.timeline?.let { timeline -> if (session.proxy != null) PageTimelineWatch(session, timeline, camera) }
    fun evaluate() {
        val run = link.evaluate ?: return
        if (session.reviewing) return
        if (session.annotating) session.annotate(PreviewMode.Browse)
        session.panel = PreviewSession.Panel.Review
        session.tray = true
        session.reviewing = true
        session.reviewFailure = null
        reviewJob = scope.launch {
            try {
                val web = session.web
                val reviewedPath = session.path
                val reviewedDesktop = session.desktop
                val document = session.loads
                val audit = web?.let { previewAudit(it) }
                // An audit may yield while a navigation or viewport reload replaces the document.
                if (document != session.loads || reviewedPath != session.path || reviewedDesktop != session.desktop) {
                    session.reviewFailure = "页面刚刚切换，请在当前页面重新检查。"
                    return@launch
                }
                val picture = web?.let(::previewPicture)
                val size = viewport()
                val result = run(PreviewReview.page(port, reviewedPath, reviewedDesktop, audit, session.logs), picture, link.choice)
                session.review = result
                session.reviewPicture = picture
                session.reviewViewport = size
                session.reviewPath = reviewedPath
                session.reviewDesktop = reviewedDesktop
                session.chosen = emptySet()
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (failure: Exception) { session.reviewFailure = PreviewReview.refusal((failure as? WireException)?.code, failure.message) }
            finally { session.reviewing = false }
        }
    }
    /** The marks go with pictures of where they are: taken first, which takes a moment when they are screens apart. */
    fun handOverPins(send: Boolean) {
        if (session.shooting || session.pins.isEmpty()) return
        session.shooting = true
        scope.launch {
            try {
                val shots = previewShots(session)
                val (width, height) = viewport()
                val text = PreviewReport.annotations(port, session.path, width, height, session.desktop, session.pins, shots.map { it.second })
                if (handOver(text, shots.map { it.first }, send)) {
                    session.clear()
                    session.annotate(PreviewMode.Browse)
                }
            } finally { session.shooting = false }
        }
    }
    // The whole page takes what touches it: a tap between two controls is not a tap on what lies behind the page.
    Column(Modifier.fillMaxSize().background(c.bg).pointerInput(Unit) { }.testTag("preview-screen")) {
        PreviewBar(session, onClose, onProblems = { problems = true }, onViewport = {
            session.desktop = !session.desktop
            session.proxy?.let { applyViewport(session, it) }
        })
        val loadingAlpha by animateFloatAsState(if (session.proxy != null && session.loading) 1f else 0f, tween<Float>(180).orSnap(rememberPocketMotion()), label = "preview-loading")
        PLinearProgress(session.progress.takeIf { session.loading }, Modifier.fillMaxWidth().height(2.dp).graphicsLayer { alpha = loadingAlpha })
        var roomHeight by remember { mutableIntStateOf(0) }
        var trayHeight by remember { mutableIntStateOf(0) }
        // What is pointed out on the page is brought into the part of it the open list leaves in view.
        session.room = if (roomHeight > 0) (1f - trayHeight.toFloat() / roomHeight).coerceIn(.3f, 1f) else 1f
        Box(Modifier.weight(1f).fillMaxWidth().onSizeChanged { roomHeight = it.height }) {
            val proxy = session.proxy
            val motion = rememberPocketMotion()
            // The page comes up out of the wait for it, and the wait gives way to it or to the reason it cannot be opened.
            if (proxy != null) {
                val arrived = remember(proxy) { Animatable(if (motion) 0f else 1f) }
                LaunchedEffect(arrived) { arrived.animateTo(1f, PocketMotion.enter()) }
                Box(Modifier.fillMaxSize().graphicsLayer {
                    val shown = arrived.value
                    if (shown < 1f) { alpha = shown; val size = .985f + .015f * shown; scaleX = size; scaleY = size }
                }) { content(session, proxy) }
            }
            val failure = session.failure
            var refusal by remember { mutableStateOf("") }
            failure?.let { refusal = it }
            PSwap(if (proxy != null) PreviewStage.Page else if (failure != null) PreviewStage.Refused else PreviewStage.Opening,
                Modifier.fillMaxSize(), label = "preview-stage") { stage ->
                when (stage) {
                    PreviewStage.Page -> Unit
                    PreviewStage.Refused -> PreviewNotice("preview-failure", refusal, "再试一次", { session.attempt++ }) {
                        PIcon(PocketIcons.Unplug, null, Modifier.size(26.dp), tint = c.inkMuted)
                    }
                    PreviewStage.Opening -> PreviewNotice("preview-opening", "正在打开电脑上的 localhost:$port") { PBrandLoader(Modifier.size(28.dp)) }
                }
            }
            PreviewWorkCapsule(link.work, finished, Modifier.align(Alignment.TopCenter).padding(top = 10.dp)) {
                when {
                    link.approvals.isNotEmpty() -> asking = true
                    finished -> { finished = false; session.web?.reload() }
                    else -> Unit
                }
            }
            // The lists lie over the foot of the page and never change its size: a page that was measured, pointed at
            // or photographed is the same page with a list open.
            if (proxy != null) Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                PreviewHint(session)
                PreviewTray(session, link, Modifier.onSizeChanged { trayHeight = it.height }, maxHeight = with(androidx.compose.ui.platform.LocalDensity.current) { (roomHeight * .62f).toDp() },
                    onEvaluate = ::evaluate, onCancelEvaluate = { reviewJob?.cancel() }, onModel = { session.modelMenu = true },
                    onPins = ::handOverPins,
                    onReview = { send ->
                        val review = session.review
                        val issues = review?.issues.orEmpty().filter { it.id in session.chosen }
                        if (issues.isNotEmpty()) {
                            // The picture and the size are the ones Codex was given, whatever the page shows now.
                            val (width, height) = session.reviewViewport
                            val picture = session.reviewPicture
                            if (handOver(PreviewReview.request(port, session.reviewPath, width, height, session.reviewDesktop, issues, picture != null), listOfNotNull(picture), send)) {
                                // What was sent is no longer waiting to be chosen; the rest stays to be looked at again.
                                session.review = review?.copy(issues = review.issues.filterNot { it.id in session.chosen })
                                session.chosen = emptySet()
                                session.panel = PreviewSession.Panel.Pins
                            }
                        }
                    })
            }
        }
        if (session.proxy != null) PreviewTools(session, link)
    }
    if (problems) PreviewProblems(session, link, onDismiss = { problems = false }, onHandOver = { send ->
        problems = false
        handOver(PreviewReport.problems(port, session.path, session.logs), emptyList(), send)
    })
    if (asking && link.approvals.isNotEmpty()) PreviewAsking(link, onDismiss = { asking = false })
    // The conversation's own popover, opening out of whatever asked for it.
    if (session.modelMenu) PocketAnchoredMenu("检查用的模型", { session.modelMenu = false }, session.modelAnchor, widthDp = 320f, alignStart = true) { PreviewModelMenu(link) }
}

/**
 * Takes the pictures the conversation keeps of this page, one for each turn that changed files. Only the page on
 * screen is photographed, as it stands: nothing is opened, loaded again or scrolled for it, and the reader's place
 * and marks are left alone. It waits for a page that is still (loaded, nothing marked, no finger pointing) and then
 * for [PageTimelines.SETTLE_MILLIS] more. [PageTimelines.order] says which turn, if any, is photographed.
 */
@Composable
private fun PageTimelineWatch(session: PreviewSession, timeline: PageTimelineLink, camera: (PreviewSession) -> PageShot?) {
    // The turn that was due as the preview opened: its end was not seen from here.
    val arrived = remember(session) { timeline.due?.id }
    val due by rememberUpdatedState(timeline.due)
    // The turn that was due as the document on screen was loaded: a page loaded since a turn ended shows what it changed.
    var document by remember(session) { mutableStateOf<String?>(null) }
    var loaded by remember(session) { mutableStateOf(false) }
    LaunchedEffect(session, session.loads, session.loading) { if (!session.loading) { document = due?.id; loaded = true } }
    val order = if (loaded) PageTimelines.order(timeline.due, arrived, document, timeline.captures, session.port, session.path) else null
    val still = !session.loading && !session.unreachable && session.pins.isEmpty() && !session.shooting && session.mode == PreviewMode.Browse
    val keep by rememberUpdatedState(timeline.onCapture)
    LaunchedEffect(session, order, still, session.loads) {
        if (order == null || !still) return@LaunchedEffect
        pocketPause(PageTimelines.SETTLE_MILLIS)
        camera(session)?.let { keep(order, it) }
    }
}

/** What fills the room under the bar: the wait, the page, or why there is no page. */
private enum class PreviewStage { Opening, Page, Refused }

/** The capsule's mark: one for each thing it can be saying, and for a tool at work, which tool. */
private data class PreviewMark(val kind: Kind, val tool: ActivityKind? = null, val web: WebAction? = null) {
    enum class Kind { Done, Asking, Sending, Tool }
}

/**
 * What the conversation behind the page is doing, over the top of the page: sending, the tool at work, waiting for the
 * reader, and for a moment that it has finished. It is tapped to answer Codex, or to load the page again once it is done.
 */
@Composable
internal fun PreviewWorkCapsule(work: PreviewWork, finished: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val motion = rememberPocketMotion()
    val c = Pocket.colors
    val visible = work.busy || finished
    // What it last said stays on it while it leaves.
    var shown by remember { mutableStateOf(work to finished) }
    if (visible) shown = work to finished
    AnimatedVisibility(visible, modifier,
        enter = if (motion) fadeIn(tween(180)) + slideInVertically(tween(260, easing = PocketMotion.EaseOut)) { -it } else fadeIn(tween(0)),
        exit = if (motion) fadeOut(tween(160)) + slideOutVertically(tween(200)) { -it / 2 } else fadeOut(tween(0))) {
        val (state, done) = shown
        val over = done && !state.busy
        val label = if (over) "$conversationAgent 改完了 · 点这里刷新" else state.label
        // The page under it can be any colour: it is opaque, outlined and lifted, so it reads over all of them.
        PSurface(Modifier.shadow(10.dp, PocketRadii.capsule, clip = false).testTag("preview-work").semantics { contentDescription = tr(label) },
            shape = PocketRadii.capsule, color = c.surface, border = BorderStroke(1.dp, c.line.copy(alpha = .7f))) {
            Row(Modifier.clickable(onClick = onClick).heightIn(min = 38.dp).widthIn(max = 320.dp).padding(start = 12.dp, end = 14.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                ProvidePInk(c.ink) {
                    // The mark is replaced as the work changes kind; the same tool at work keeps its own loop running.
                    val mark = when {
                        over -> PreviewMark(PreviewMark.Kind.Done)
                        state.phase == PreviewWork.Phase.Asking -> PreviewMark(PreviewMark.Kind.Asking)
                        state.phase == PreviewWork.Phase.Sending -> PreviewMark(PreviewMark.Kind.Sending)
                        else -> PreviewMark(PreviewMark.Kind.Tool, state.kind, state.web)
                    }
                    PSwap(mark, Modifier.size(18.dp), blur = 3.dp, scale = .7f, label = "preview-work-mark") { shown ->
                        when (shown.kind) {
                            PreviewMark.Kind.Done -> PIcon(PocketIcons.CheckCircle, null, Modifier.size(17.dp).pocketBubblePop(TransformOrigin.Center), tint = c.positive)
                            PreviewMark.Kind.Asking -> PIcon(PocketIcons.ShieldCheck, null, Modifier.size(17.dp), tint = c.warning)
                            PreviewMark.Kind.Sending -> PSpinner(Modifier.size(14.dp), stroke = 1.6.dp)
                            PreviewMark.Kind.Tool -> NativeActivityIcon(kindIcon(shown.tool, shown.web), running = true, tint = c.ink)
                        }
                    }
                    PSwapText(label, style = Pocket.type.label, maxLines = 1)
                }
            }
        }
    }
}

/** What Codex wants allowed or answered before it goes on, answered without leaving the page it is changing. */
@Composable
private fun PreviewAsking(link: PreviewLink, onDismiss: () -> Unit) {
    PSheet("$conversationAgent 在等你确认", onDismiss, subtitle = "确认后它继续，改好的页面会自己刷新", maxHeightFraction = .7f) {
        Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(bottom = 12.dp).testTag("preview-asking")) {
            link.approvals.forEach { approval -> key(approval.key) { ApprovalCard(approval, link.answerable, link.onRespond) } }
        }
    }
}

/** The two ways out of a preview: sent now while the page stays, or left in the draft for the reader to finish. */
@Composable
private fun PreviewHandOver(link: PreviewLink, enabled: Boolean, tag: String, busy: Boolean = false, onDraft: () -> Unit, onSend: () -> Unit) {
    val direct = link.onSend != null && link.blocked == null
    Column {
        // Codex starting or finishing work changes what is offered while the reader is looking at it.
        PSwap(direct, Modifier.fillMaxWidth(), blur = 4.dp, scale = .97f, label = "preview-hand-over") { both ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (both) {
                    PButton("放入草稿", onDraft, Modifier.weight(1f).testTag("$tag-to-draft"), kind = PButtonKind.Secondary, enabled = enabled && !busy)
                    PButton("发给 $conversationAgent", onSend, Modifier.weight(1f).testTag("$tag-send"), enabled = enabled, busy = busy, leading = PocketIcons.ArrowUpward)
                } else PButton("放入草稿", onDraft, Modifier.fillMaxWidth().testTag("$tag-to-draft"), enabled = enabled, busy = busy, leading = PocketIcons.ArrowForward)
            }
        }
        // What it last said stays on it while it folds away.
        var reason by remember { mutableStateOf(link.blocked.orEmpty()) }
        link.blocked?.let { reason = it }
        PExpand(link.onSend != null && link.blocked != null) {
            PText("$reason，先放进草稿。", Modifier.padding(top = 6.dp).testTag("$tag-blocked"), style = Pocket.type.caption, color = Pocket.colors.inkFaint)
        }
    }
}

/**
 * What stands in the page's place while there is no page: the wait for it, or why it cannot be opened, with the way to
 * try again. Both fill the room and are laid out alike, the wait keeping the room of the button it does not have, so
 * they sit in the middle and one takes the other's place where it stands. (A swap places content smaller than itself
 * by the content's own size, in the corner: whatever goes in one must fill it.)
 */
@Composable
private fun PreviewNotice(tag: String, text: String, action: String? = null, onAction: () -> Unit = {}, mark: @Composable () -> Unit) {
    val c = Pocket.colors
    Column(Modifier.fillMaxSize().padding(horizontal = 36.dp).testTag(tag), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically)) {
        Box(Modifier.size(56.dp).clip(CircleShape).background(c.sunken), contentAlignment = Alignment.Center) { mark() }
        PText(text, style = Pocket.type.body, color = if (action != null) c.ink else c.inkMuted, textAlign = TextAlign.Center)
        Box(Modifier.heightIn(min = 50.dp), contentAlignment = Alignment.Center) {
            if (action != null) PButton(action, onAction, kind = PButtonKind.Secondary, leading = PocketIcons.Refresh)
        }
    }
}

/** Close, where the page is, how wide it is drawn, again, and what it has complained of. */
@Composable
private fun PreviewBar(session: PreviewSession, onClose: () -> Unit, onProblems: () -> Unit, onViewport: () -> Unit) {
    val c = Pocket.colors
    Row(Modifier.fillMaxWidth().padding(start = 6.dp, end = 6.dp, top = 4.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        PIconButton(PocketIcons.Close, "关闭预览", onClose, Modifier.testTag("preview-close"))
        Row(Modifier.weight(1f).padding(horizontal = 4.dp).clip(PocketRadii.capsule).background(c.sunken).heightIn(min = 38.dp).padding(horizontal = 12.dp)
            .testTag("preview-address"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            PSwap(session.proxy != null && session.loading, Modifier.size(16.dp), blur = 3.dp, scale = .7f, label = "preview-address-mark") { loading ->
                if (loading) PSpinner(Modifier.size(14.dp), stroke = 1.6.dp) else PIcon(PocketIcons.Globe, null, Modifier.size(15.dp), tint = c.inkMuted)
            }
            Column(Modifier.weight(1f)) {
                PSwapText(session.title.ifBlank { "localhost:${session.port}" }, style = Pocket.type.label, color = c.ink)
                PText(PreviewReport.address(session.port, session.path), style = Pocket.type.caption, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (session.proxy != null) {
            PIconButton(if (session.desktop) PocketIcons.Monitor else PocketIcons.Smartphone, if (session.desktop) "换成手机宽度" else "换成桌面宽度", onViewport,
                Modifier.testTag("preview-viewport"))
            PIconButton(PocketIcons.Refresh, "刷新", { session.web?.reload() }, Modifier.testTag("preview-reload"))
            Box {
                PIconButton(PocketIcons.ErrorOutline, "页面报告的问题", onProblems, Modifier.testTag("preview-problems"),
                    tint = if (session.logs.any { it.kind != PreviewLog.Kind.Warning }) c.danger else androidx.compose.ui.graphics.Color.Unspecified)
                val count = session.logs.size
                val motion = rememberPocketMotion()
                // The number it last showed stays on it while it leaves.
                var counted by remember { mutableIntStateOf(count) }
                if (count > 0) counted = count
                androidx.compose.animation.AnimatedVisibility(count > 0, Modifier.align(Alignment.TopEnd).padding(top = 5.dp, end = 3.dp),
                    enter = if (motion) scaleIn(PocketSprings.bouncy(.36f), initialScale = .4f) + fadeIn(PocketMotion.enter()) else EnterTransition.None,
                    exit = if (motion) scaleOut(PocketMotion.exit(), targetScale = .5f) + fadeOut(PocketMotion.exit()) else ExitTransition.None) {
                    Box(Modifier.pocketBounce(counted, depth = .2f).defaultMinSize(minWidth = 16.dp).height(16.dp).clip(CircleShape).background(c.danger).padding(horizontal = 4.dp)
                        .semantics { contentDescription = tr("$counted 条") }, contentAlignment = Alignment.Center) {
                        PText(if (counted > 99) "99+" else "$counted", style = Pocket.type.caption.copy(fontFeatureSettings = "tnum"), color = c.onDanger, maxLines = 1)
                    }
                }
            }
        }
    }
}

/**
 * The bar under the page: how a finger is taken (by the page, as pointing at one thing, as a box round several), and
 * having Codex look the page over. Its height never changes, so the page above it is never resized by what is chosen.
 */
@Composable
private fun PreviewTools(session: PreviewSession, link: PreviewLink) {
    val c = Pocket.colors
    Column(Modifier.fillMaxWidth().background(c.surface).testTag("preview-dock")) {
        PDivider(color = c.line.copy(alpha = .5f))
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val roomy = maxWidth >= 380.dp
            Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PSegmented(listOf("浏览", "点选", "框选"), session.mode.ordinal, { session.annotate(PreviewMode.entries[it]) }, Modifier.weight(1f).testTag("preview-mode"),
                    icons = if (roomy) listOf(PocketIcons.Globe, PocketIcons.PointerFrame, PocketIcons.Marquee) else null)
                PIconButton(PocketIcons.Marquee, "前后对比", { session.comparing = true })
                if (link.evaluate != null) {
                    val reviewShown = session.panel == PreviewSession.Panel.Review
                    PPill(when {
                        session.reviewing -> "正在看"
                        session.review != null -> "评价 ${session.review?.issues?.size ?: 0}"
                        else -> "让 Codex 看看"
                    }, reviewShown, {
                        when {
                            // Tapped again, the list is put away; what Codex found stays to be opened again.
                            reviewShown && session.tray -> session.panel = PreviewSession.Panel.Pins
                            else -> { if (session.annotating) session.annotate(PreviewMode.Browse); session.panel = PreviewSession.Panel.Review; session.tray = true }
                        }
                    }, Modifier.testTag("preview-evaluate"), leading = PocketIcons.Sparkle)
                }
            }
        }
    }
}

/** A word over the foot of the page about what a finger does now. It is drawn over the page and takes no room from it. */
@Composable
private fun PreviewHint(session: PreviewSession) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    // The page holds a dozen marks: one more says so for a moment.
    var crowded by remember { mutableStateOf(false) }
    LaunchedEffect(session.full) { if (session.full > 0) { crowded = true; pocketPause(2_200); crowded = false } }
    val text = when {
        crowded -> "最多标 ${PreviewReport.MAX_PINS} 处"
        session.panel != PreviewSession.Panel.Pins || session.pins.isNotEmpty() -> ""
        session.mode == PreviewMode.Tap -> "点页面上要改的地方"
        session.mode == PreviewMode.Box -> "拖一个框，圈住要改的地方"
        else -> ""
    }
    var shown by remember { mutableStateOf(text) }
    if (text.isNotBlank()) shown = text
    AnimatedVisibility(text.isNotBlank(),
        enter = if (motion) fadeIn(tween(180)) + slideInVertically(tween(240, easing = PocketMotion.EaseOut)) { it / 2 } else fadeIn(tween(0)),
        exit = if (motion) fadeOut(tween(140)) + slideOutVertically(tween(160)) { it / 2 } else fadeOut(tween(0))) {
        PSurface(Modifier.padding(bottom = 10.dp).shadow(8.dp, PocketRadii.capsule, clip = false).testTag("preview-hint"), shape = PocketRadii.capsule, color = c.solid) {
            ProvidePInk(c.onSolid) {
                Row(Modifier.heightIn(min = 32.dp).padding(horizontal = 14.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                    PIcon(if (session.mode == PreviewMode.Box && !crowded) PocketIcons.Marquee else PocketIcons.PointerFrame, null, Modifier.size(15.dp))
                    PSwapText(shown, style = Pocket.type.labelSmall)
                }
            }
        }
    }
}

/**
 * What the reader pointed at, or what Codex found, with what to do about it: a card over the foot of the page. Shut it
 * is one line and the page is in full view; open it lists the marks or the findings and the two ways to hand them over.
 */
@Composable
private fun PreviewTray(session: PreviewSession, link: PreviewLink, modifier: Modifier, maxHeight: androidx.compose.ui.unit.Dp,
    onEvaluate: () -> Unit, onCancelEvaluate: () -> Unit, onModel: () -> Unit, onPins: (send: Boolean) -> Unit, onReview: (send: Boolean) -> Unit) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val kind = when {
        session.panel == PreviewSession.Panel.Review && link.evaluate != null -> PreviewSession.Panel.Review
        session.pins.isNotEmpty() -> PreviewSession.Panel.Pins
        else -> null
    }
    // What it last held stays in it while it leaves.
    var held by remember { mutableStateOf(kind ?: PreviewSession.Panel.Pins) }
    if (kind != null) held = kind
    val shape = RoundedCornerShape(22.dp)
    AnimatedVisibility(kind != null, modifier,
        enter = if (motion) fadeIn(tween(180)) + slideInVertically(PocketSprings.snappy(.3f)) { it / 3 } else fadeIn(tween(0)),
        exit = if (motion) fadeOut(tween(140)) + slideOutVertically(tween(180, easing = PocketMotion.EaseOut)) { it / 3 } else fadeOut(tween(0))) {
        PSurface(Modifier.padding(start = 10.dp, end = 10.dp, bottom = 8.dp).widthIn(max = 560.dp).fillMaxWidth().shadow(14.dp, shape, clip = false).testTag("preview-tray"),
            shape = shape, color = c.surface, border = BorderStroke(1.dp, c.line.copy(alpha = .6f))) {
            PSwap(held, Modifier.fillMaxWidth().pocketResize(), contentAlignment = Alignment.TopStart, blur = 5.dp, scale = .98f, label = "preview-tray") { panel ->
                Column(Modifier.fillMaxWidth().heightIn(max = maxHeight.coerceAtLeast(160.dp)).padding(start = 12.dp, end = 8.dp, top = 6.dp, bottom = 10.dp)) {
                    if (panel == PreviewSession.Panel.Review) PreviewReviewTray(session, link, onEvaluate, onCancelEvaluate, onModel, onReview)
                    else PreviewPinsTray(session, link, onPins)
                }
            }
        }
    }
}

/** The line a tray is when it is shut, and the head of it when it is open: what it holds, and the way to open or shut it. */
@Composable
private fun PreviewTrayHead(session: PreviewSession, shut: String, content: @Composable RowScope.() -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        content()
        PTextAction({ session.tray = !session.tray }, Modifier.testTag("preview-tray-toggle").semantics { contentDescription = tr(if (session.tray) "收起" else shut) }) {
            PSwapText(if (session.tray) "收起" else shut, style = Pocket.type.label)
            PToggleChevron(session.tray)
        }
    }
}

/** A chevron that points down while its list is open (tap to shut) and up while it is shut. */
@Composable
private fun PToggleChevron(open: Boolean) {
    val turn by animateFloatAsState(if (open) 0f else 180f, PocketSprings.snappy<Float>(.3f).orSnap(rememberPocketMotion()), label = "tray-chevron")
    PIcon(PocketIcons.ExpandMore, null, Modifier.padding(start = 4.dp).size(16.dp).graphicsLayer { rotationZ = turn })
}

@Composable
private fun PreviewPinsTray(session: PreviewSession, link: PreviewLink, onPins: (send: Boolean) -> Unit) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    PreviewTrayHead(session, shut = "写说明") {
        Box(Modifier.size(22.dp).pocketBounce(session.pins.size).clip(CircleShape).background(c.danger), contentAlignment = Alignment.Center) {
            PText("${session.pins.size}", style = Pocket.type.caption.copy(fontFeatureSettings = "tnum"), color = c.onDanger)
        }
        PText("已标 ${session.pins.size} 处", Modifier.weight(1f), style = Pocket.type.label, maxLines = 1, overflow = TextOverflow.Ellipsis)
        PTextAction("清除", { session.clear() }, Modifier.testTag("preview-clear"))
    }
    PExpand(session.tray) {
        Column(Modifier.padding(end = 4.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val list = rememberLazyListState()
            // The mark being talked about is brought into the list's view: tapped on the page, its note is here to write.
            LaunchedEffect(session.selected) {
                val index = session.pins.indexOfFirst { it.number == session.selected }
                if (index >= 0 && list.layoutInfo.visibleItemsInfo.none { it.index == index }) { if (motion) list.animateScrollToItem(index) else list.scrollToItem(index) }
            }
            LazyColumn(Modifier.weight(1f, fill = false).heightIn(max = 208.dp).testTag("preview-pins"), state = list, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                items(session.pins, key = { it.number }) { pin ->
                    val on = session.selected == pin.number
                    val ring by animateColorAsState(if (on) c.accent else androidx.compose.ui.graphics.Color.Transparent, PocketMotion.color<androidx.compose.ui.graphics.Color>().orSnap(motion), label = "pin-ring")
                    Row(Modifier.animateItem().fillMaxWidth().testTag("preview-pin-${pin.number}"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        // The number is the mark's own: tapped, the page shows where it is.
                        Box(Modifier.size(36.dp).clip(CircleShape).clickable(onClickLabel = tr("在页面上指出")) { session.select(pin.number) }
                            .semantics { contentDescription = tr("第 ${pin.number} 处") }, contentAlignment = Alignment.Center) {
                            Box(Modifier.size(28.dp).border(2.dp, ring, CircleShape))
                            Box(Modifier.size(22.dp).pocketBubblePop(TransformOrigin.Center).pocketBounce(on).clip(CircleShape).background(c.danger), contentAlignment = Alignment.Center) {
                                PText("${pin.number}", style = Pocket.type.caption.copy(fontFeatureSettings = "tnum"), color = c.onDanger)
                            }
                        }
                        PTextField(pin.note, { session.note(pin.number, it) }, Modifier.weight(1f).testTag("preview-note-${pin.number}"),
                            placeholder = pin.label, singleLine = true)
                        PIconButton(PocketIcons.Close, "去掉第 ${pin.number} 处", { session.remove(pin.number) }, Modifier.size(36.dp))
                    }
                }
            }
            PreviewHandOver(link, true, "preview", busy = session.shooting, onDraft = { onPins(false) }, onSend = { onPins(true) })
        }
    }
}

/** What Codex found: which model looks, a sentence of its own, then each thing, to be pointed out on the page and ticked or left. */
@Composable
private fun PreviewReviewTray(session: PreviewSession, link: PreviewLink, onEvaluate: () -> Unit, onCancel: () -> Unit, onModel: () -> Unit, onHandOver: (send: Boolean) -> Unit) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val current = session.review
    PreviewTrayHead(session, shut = "展开") {
        PIcon(PocketIcons.Sparkle, null, Modifier.size(17.dp), tint = c.accent)
        PText(if (current == null || session.reviewing) "让 Codex 看看" else if (current.issues.isEmpty()) "Codex 看过了" else "Codex 找到 ${current.issues.size} 处", Modifier.weight(1f), style = Pocket.type.label, maxLines = 1,
            overflow = TextOverflow.Ellipsis)
    }
    PExpand(session.tray) {
    val stage = when { session.reviewing -> "looking"; current != null -> "found"; session.reviewFailure != null -> "failed"; else -> "ready" }
    // Whether the next look also reads the conversation's project: the computer must be able to, and the reader not have said no.
    val reading = link.code && link.choice.code
    // Not asked yet, looking, not managed, and what was found take one another's place; the tray eases to each one's height.
    PSwap(stage, Modifier.fillMaxWidth().padding(end = 4.dp).testTag("preview-review"), contentAlignment = Alignment.TopStart, blur = 5.dp, scale = .98f, label = "preview-review") { shown ->
    // What Codex found last stays to be drawn while a new look takes its place.
    val review = if (shown == "found") current ?: return@PSwap else current
    // Once for each list Codex returns: the rows of a list being ticked or sent do not arrive again.
    val entrance = rememberPocketEntrance(review?.issues?.firstOrNull()?.id to review?.summary)
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        when {
            shown == "ready" -> {
                PText(if (reading) "一个单独的 Codex 看这一屏页面，并对照这个对话的项目代码；不占用你的对话，它找到的问题，你勾选后才交给对话。"
                    else "一个单独的 Codex 只看这一屏页面，不占用你的对话；它找到的问题，你勾选后才交给对话。", Modifier.testTag("preview-review-ready"),
                    style = Pocket.type.bodySmall, color = c.inkMuted)
                if (link.code) PreviewCodeSwitch(link)
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) { PreviewModelChip(session, link, onModel) }
                    PButton("开始检查", onEvaluate, Modifier.testTag("preview-review-start"), leading = PocketIcons.Sparkle)
                }
            }
            shown == "looking" -> Row(Modifier.fillMaxWidth().testTag("preview-reviewing"), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                PBrandLoader(Modifier.size(22.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    PText("Codex 正在看这个页面", style = Pocket.type.label)
                    PText(PreviewReview.modelLabel(link.choice.model, link.choice.effort, link.models) + if (reading) " · 在对照项目代码，通常要一到三分钟" else " · 通常要半分钟到一分钟",
                        style = Pocket.type.caption, color = c.inkMuted)
                }
                PTextAction("停止等待", onCancel, Modifier.testTag("preview-review-cancel"))
            }
            shown == "failed" || review == null -> {
                PText(session.reviewFailure ?: "Codex 这次没有看成，稍后再试。", Modifier.testTag("preview-review-failure"), style = Pocket.type.bodySmall, color = c.inkMuted)
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) { PreviewModelChip(session, link, onModel) }
                    PButton("再试一次", onEvaluate, kind = PButtonKind.Secondary, leading = PocketIcons.Refresh)
                }
            }
            else -> {
                if (review.summary.isNotBlank()) PText(review.summary, Modifier.testTag("preview-review-summary"), style = Pocket.type.bodySmall, color = c.inkMuted,
                    maxLines = 4, overflow = TextOverflow.Ellipsis)
                if (review.issues.isEmpty()) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    PIcon(PocketIcons.CheckCircle, null, Modifier.size(18.dp).pocketBubblePop(TransformOrigin.Center), tint = c.positive)
                    PText("没有别的要改的地方了", style = Pocket.type.label)
                } else LazyColumn(Modifier.weight(1f, fill = false).heightIn(max = 236.dp).testTag("preview-issues"), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    itemsIndexed(review.issues, key = { _, issue -> issue.id }) { index, issue ->
                        val pointed = session.pointed == issue.id
                        val ground by animateColorAsState(if (pointed) c.accentSoft else c.sunken, PocketMotion.color<androidx.compose.ui.graphics.Color>().orSnap(motion), label = "issue-ground")
                        val mark by animateColorAsState(if (pointed) c.accent else c.inkFaint, PocketMotion.color<androidx.compose.ui.graphics.Color>().orSnap(motion), label = "issue-mark")
                        Row(Modifier.animateItem().pocketEntrance(entrance, index).fillMaxWidth().clip(PocketRadii.control).background(ground).clickable(onClickLabel = tr("在页面上指出")) { session.show(issue) }
                            .padding(end = 10.dp, bottom = 8.dp).testTag("preview-issue-${issue.id}"), verticalAlignment = Alignment.Top) {
                            PCheck(issue.id in session.chosen, { session.choose(issue.id, it) }, Modifier.testTag("preview-issue-check-${issue.id}"), touch = 40.dp)
                            Column(Modifier.weight(1f).padding(top = 9.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    PBadge(issue.category.label, tone = when (issue.severity) {
                                        PreviewIssue.Severity.High -> PTone.Danger
                                        PreviewIssue.Severity.Medium -> PTone.Warning
                                        PreviewIssue.Severity.Low -> PTone.Neutral
                                    })
                                    PText(issue.title, Modifier.weight(1f), style = Pocket.type.label, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                }
                                if (issue.detail.isNotBlank()) PText(issue.detail, style = Pocket.type.caption, color = c.inkMuted, maxLines = 4, overflow = TextOverflow.Ellipsis)
                                // What to change, and where in the project Codex read the cause.
                                if (issue.fix.isNotBlank()) Row(Modifier.testTag("preview-issue-fix-${issue.id}"), horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                                    PIcon(PocketIcons.Wrench, null, Modifier.padding(top = 2.dp).size(12.dp), tint = c.inkMuted)
                                    PText(issue.fix, Modifier.weight(1f), style = Pocket.type.caption, color = c.ink, maxLines = 6, overflow = TextOverflow.Ellipsis)
                                }
                                if (issue.source.isNotBlank()) Row(Modifier.testTag("preview-issue-source-${issue.id}").semantics { contentDescription = tr("源码 ${issue.source}") },
                                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                                    PIcon(PocketIcons.Code, null, Modifier.size(12.dp), tint = c.accent)
                                    PText(issue.place, Modifier.weight(1f), style = Pocket.type.mono.copy(fontSize = Pocket.type.caption.fontSize, lineHeight = Pocket.type.caption.lineHeight),
                                        color = c.accent, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                }
                            }
                            if (issue.selector.isNotBlank()) PIcon(PocketIcons.PointerFrame, null, Modifier.padding(top = 11.dp).size(16.dp).pocketBounce(pointed), tint = mark)
                        }
                    }
                }
                Column {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        PSwapText(when {
                            review.issues.isEmpty() -> ""
                            session.chosen.isEmpty() -> "点一条看它在哪，勾选你认同的"
                            else -> "已选 ${session.chosen.size} 条"
                        }, Modifier.weight(1f), style = Pocket.type.caption, color = c.inkFaint)
                        PTextAction("重新检查", onEvaluate, Modifier.testTag("preview-review-again"), leading = PocketIcons.Refresh)
                    }
                    // Which model looked, as the computer said: the reader asked, and may want another.
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        // Said as the computer said it: whether the project was read is not assumed from having asked.
                        val read = when (review.code) { true -> "对照了项目代码"; false -> "没读到项目代码，只看了页面"; null -> null }
                        PText(listOfNotNull(if (review.model.isNotBlank()) "由 ${PreviewReview.modelLabel(review.model, review.effort, link.models)} 检查" else null, read).joinToString(" · "),
                            Modifier.weight(1f).testTag("preview-review-model"), style = Pocket.type.caption, color = c.inkFaint, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        Box(Modifier.onGloballyPositioned { session.modelAnchor = it.boundsInRoot() }) { PTextAction("换模型", onModel, Modifier.testTag("preview-review-model-change")) }
                    }
                }
                if (review.issues.isNotEmpty()) PreviewHandOver(link, session.chosen.isNotEmpty(), "preview-review", onDraft = { onHandOver(false) }, onSend = { onHandOver(true) })
            }
        }
    }
    }
    }
}

/** Which model will look, said where the look is asked for with the conversation's own capsule; tapped, it opens the conversation's own popover. */
@Composable
private fun PreviewModelChip(session: PreviewSession, link: PreviewLink, onModel: () -> Unit) {
    val context = LocalContext.current
    val name = PreviewReview.modelLabel(link.choice.model, null, link.models)
    val effort = link.choice.effort?.let(context::effortLabel).orEmpty()
    val chevron by animateFloatAsState(if (session.modelMenu) 180f else 0f, pocketPressSpring(), label = "preview-model-chevron")
    Box(Modifier.onGloballyPositioned { session.modelAnchor = it.boundsInRoot() }) {
        ComposerModelChip(name, effort, session.modelMenu, chevron, "检查用的模型：" + listOf(name, effort).filter(String::isNotBlank).joinToString("，"), "preview-model", onClick = onModel)
    }
}

/** Whether the look reads the conversation's project besides the page. The reader's to say: it is slower and costs more. */
@Composable
private fun PreviewCodeSwitch(link: PreviewLink) {
    val c = Pocket.colors
    val on = link.choice.code
    Row(Modifier.fillMaxWidth().clip(PocketRadii.control).background(c.sunken)
        .pocketToggleable(on, role = androidx.compose.ui.semantics.Role.Switch, pressedScale = .985f) { link.onChoice(link.saved.copy(code = !on)) }
        .padding(start = 12.dp, end = 8.dp, top = 8.dp, bottom = 8.dp).testTag("preview-review-code"), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        PIcon(PocketIcons.Code, null, Modifier.size(17.dp), tint = if (on) c.accent else c.inkMuted)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            PText("对照项目代码", style = Pocket.type.label)
            PText("说出问题在哪个文件、该怎么改；更慢，也多用些额度", style = Pocket.type.caption, color = c.inkMuted)
        }
        PSwitch(on, null)
    }
}

/**
 * The models a page can be looked over with, in the conversation's own popover. The choice is for looks and is not
 * the conversation's model; left alone, a look is made with whatever the conversation runs on.
 */
@Composable
private fun PreviewModelMenu(link: PreviewLink) {
    val own = link.saved.model != null && link.saved.model == link.choice.model
    ModelChoiceMenu(link.models, link.models.firstOrNull { it.model == link.choice.model }, link.choice.effort, PreviewReview.EFFORTS, link.efforts,
        onSelect = { model -> link.onChoice(link.saved.copy(model = model.model, effort = link.choice.effort?.takeIf { it in model.efforts })) },
        onEffort = { effort -> link.onChoice(link.saved.copy(effort = effort)) }, modifier = Modifier.testTag("preview-models"),
        leading = { done ->
            PRow(if (link.conversation != null) "跟随对话" else "电脑上的默认模型", { link.onChoice(PreviewModelChoice(code = link.saved.code)); done() }, Modifier.testTag("preview-model-default"),
                subtitle = link.conversation?.let { PreviewReview.modelLabel(it, null, link.models) } ?: "照电脑上 Codex 自己的设置", selected = !own)
        })
    PText("只用于“让 Codex 看看”，不改变对话用的模型", Modifier.padding(horizontal = 14.dp, vertical = 6.dp), style = Pocket.type.caption, color = Pocket.colors.inkFaint)
}

@Composable
private fun PreviewProblems(session: PreviewSession, link: PreviewLink, onDismiss: () -> Unit, onHandOver: (send: Boolean) -> Unit) {
    val c = Pocket.colors
    val entrance = rememberPocketEntrance()
    PSheet("页面报告的问题", onDismiss, subtitle = if (session.logs.isEmpty()) null else "${session.logs.size} 条 · 报错、警告和失败的请求", maxHeightFraction = .7f) {
        if (session.logs.isEmpty()) Column(Modifier.fillMaxWidth().padding(28.dp).testTag("preview-problems-empty"), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            PIcon(PocketIcons.CheckCircle, null, Modifier.size(28.dp).pocketBubblePop(TransformOrigin.Center), tint = c.positive)
            PText("页面没有报错", style = Pocket.type.titleSmall)
            PText("脚本报错、控制台警告和失败的请求会记在这里。", style = Pocket.type.bodySmall, color = c.inkMuted, textAlign = TextAlign.Center)
        } else {
            LazyColumn(Modifier.weight(1f, fill = false).testTag("preview-problems-list"), contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                itemsIndexed(session.logs.asReversed()) { index, log ->
                    Row(Modifier.pocketEntrance(entrance, index).fillMaxWidth().clip(PocketRadii.control).background(c.sunken).padding(10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        PBadge(when (log.kind) { PreviewLog.Kind.Error -> "报错"; PreviewLog.Kind.Warning -> "警告"; PreviewLog.Kind.Request -> "请求" },
                            tone = when (log.kind) { PreviewLog.Kind.Error -> PTone.Danger; PreviewLog.Kind.Warning -> PTone.Warning; PreviewLog.Kind.Request -> PTone.Neutral })
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            PText(log.message, style = Pocket.type.mono.copy(fontSize = Pocket.type.mono.fontSize * .9f, lineHeight = Pocket.type.mono.lineHeight * .9f),
                                maxLines = 6, overflow = TextOverflow.Ellipsis)
                            if (log.source.isNotBlank()) PText(log.source, style = Pocket.type.caption, color = c.inkFaint, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
            }
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PTextAction("清空", { session.logs = emptyList() })
                Spacer(Modifier.weight(1f))
                if (link.onSend != null && link.blocked == null) {
                    PButton("放入草稿", { onHandOver(false) }, Modifier.testTag("preview-problems-draft"), kind = PButtonKind.Secondary)
                    PButton("发给 $conversationAgent", { onHandOver(true) }, Modifier.testTag("preview-problems-send"), leading = PocketIcons.ArrowUpward)
                } else PButton("交给 $conversationAgent", { onHandOver(false) }, Modifier.testTag("preview-problems-draft"), leading = PocketIcons.ArrowForward)
            }
        }
    }
}

/** The capsule beside the terminals: a page one of them is serving, one tap away. */
@Composable
internal fun PreviewCapsuleSlot(port: Int?, onClick: (Int) -> Unit) {
    val motion = rememberPocketMotion()
    var shown by remember { mutableStateOf(port) }
    if (port != null) shown = port
    val c = Pocket.colors
    AnimatedVisibility(port != null,
        enter = if (motion) fadeIn(tween(180)) + scaleIn(tween(220, easing = PocketMotion.EaseOut), initialScale = .86f) else fadeIn(tween(0)),
        exit = if (motion) fadeOut(tween(120)) + scaleOut(tween(140), targetScale = .9f) else fadeOut(tween(0))) {
        val target = shown ?: return@AnimatedVisibility
        var taps by remember { mutableIntStateOf(0) }
        PocketGlassSurface(Modifier.padding(bottom = 6.dp).testTag("preview-capsule").semantics { contentDescription = tr("预览 localhost:$target") },
            shape = PocketRadii.capsule, onClick = { taps++; onClick(target) }, dense = true) {
            Row(Modifier.heightIn(min = 36.dp).padding(start = 11.dp, end = 13.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                ProvidePInk(c.ink) {
                    PTapIcon(PocketIcons.Globe, taps, Modifier.size(16.dp))
                    PText("预览 :$target", style = Pocket.type.label.copy(fontFeatureSettings = "tnum"), maxLines = 1)
                }
            }
        }
    }
}

/** Asking for a port by hand: for a server started before leaving the desk, which no conversation printed. */
@Composable
internal fun PreviewPortDialog(suggested: List<Int>, onOpen: (Int) -> Unit, onDismiss: () -> Unit) {
    var text by remember { mutableStateOf(suggested.firstOrNull()?.toString().orEmpty()) }
    val port = PreviewProxy.validPort(text)
    PDialog("预览电脑上的页面", onDismiss, confirmLabel = "打开", onConfirm = { port?.let(onOpen) }, confirmEnabled = port != null,
        text = "输入电脑上开发服务器的端口。只能打开电脑自己的 localhost 页面。") {
        PTextField(text, { value -> text = value.filter(Char::isDigit).take(5) }, Modifier.fillMaxWidth().testTag("preview-port"), label = "端口",
            placeholder = "5173", singleLine = true, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number))
        if (suggested.isNotEmpty()) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            suggested.take(4).forEach { candidate -> PPill(":$candidate", text == candidate.toString(), { text = candidate.toString() }) }
        }
    }
}
