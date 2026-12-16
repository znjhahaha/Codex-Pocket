package dev.codexpocket.app.ui

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.*

import androidx.compose.foundation.gestures.*
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.*
import androidx.compose.ui.viewinterop.AndroidView
import kotlinx.serialization.json.*
import kotlin.math.*

internal const val widgetHint = """[Pocket UI] When useful, add one fenced pocket_ui JSON block after a readable answer. Use the user's language for all labels. Choose one format:
{"title":"…","type":"chart","series":[{"label":"A","values":[1,2]}]}
{"title":"…","type":"panel","sample":"{x}","fields":[{"label":"x","type":"slider","min":0,"max":100,"value":42}]}
form and compare use fields too (choice with options:["A","B"], switch, text); animation uses sample text with built-in fade and speed controls; web uses a self-contained html string without network access."""

internal class WidgetOwner(val location: String, val thread: ThreadKey, val message: String, val adopt: (String) -> Unit = {}) {
    fun key(index: Int) = JsonArray(listOf(location, thread.encoded, message, index.toString()).map(::JsonPrimitive)).toString()
    constructor(repo: PocketRepository, thread: ThreadKey, message: String) : this(repo.projects.location,thread,message,adoptDraft@ { text ->
        val s = repo.state.value
        if (s.selected?.key != thread || s.messageEdit != null) return@adoptDraft
        val before = s.draft?.text.orEmpty()
        repo.editDraft(before, listOf(before, text).filter { it.isNotBlank() }.joinToString("\n"), null, thread)
    })
}

internal data class WidgetField(val name: String, val kind: String, val default: String,
    val min: Int = 0, val max: Int = 100, val options: List<String> = emptyList())
internal data class WidgetSpec(val type: String, val title: String, val fields: List<WidgetField>, val sample: String,
    val series: List<Pair<String, List<Float>>>, val html: String, val images: List<String>)

internal fun parseWidget(code: String): WidgetSpec? = runCatching {
    require(code.length in 2..96000)
    val o = pocketJson.parseToJsonElement(code).jsonObject
    val type = o.string("type")
    require(type in listOf("chart","panel","form","animation","compare","web") && o.string("version","1") == "1")
    val title = o.string("title").also { require(it.isNotBlank() && it.length <= 100) }
    val fields = o.array("fields").map { value ->
        val f = value.jsonObject
        val name = f.string("label").also { require(it.isNotBlank() && it.length <= 60) }
        val options = f.array("options").map { it.jsonPrimitive.content.take(100) }
        val low = f.string("min","0").toInt()
        val high = f.string("max","100").toInt()
        require(low in -100000..99999 && high in (low + 1)..100000)
        val kind = f.string("type")
        val initial = when (kind) {
            "slider" -> f.string("value",low.toString()).toInt().coerceIn(low, high).toString()
            "switch" -> f.flag("value").toString()
            "choice" -> {
                require(options.size in 2..8 && options.distinct().size == options.size)
                f.string("value").takeIf { it in options } ?: options.first()
            }
            "text" -> f.string("value").take(512)
            else -> error("Unsupported field")
        }
        WidgetField(name, kind, initial, low, high, options)
    }.toMutableList()
    val series = o.array("series").map { group ->
        val numbers = group.jsonObject.array("values").map { it.jsonPrimitive.float.also { n -> require(n.isFinite() && abs(n) < 1e15f) } }
        require(numbers.size in 1..128)
        group.jsonObject.string("label").also { require(it.isNotBlank()) } to numbers
    }
    val images = o.array("images").map { it.jsonPrimitive.content.also { s -> require(s.startsWith("data:image/")) } }
    val sample = o.string("sample",title).take(1024)
    when (type) {
        "animation" -> if (fields.isEmpty()) {
            fields += WidgetField("渐显时长", "slider", PocketMotion.InkMillis.toString(), 40, 600)
            fields += WidgetField("输出速度", "slider", "42", 5, 120)
        }
        "chart" -> {
            require(series.size in 1..8)
            fields += WidgetField("数据系列", "choice", series.first().first, options = series.map { it.first })
        }
        "compare" -> require(images.size == 2 || fields.any { it.kind == "choice" })
        "web" -> require(o.string("html").isNotBlank())
        else -> require(fields.isNotEmpty())
    }
    require(fields.size <= 12 && fields.distinctBy { it.name }.size == fields.size)
    WidgetSpec(type, title, fields, sample, series, o.string("html"), images)
}.getOrNull()

internal fun WidgetSpec.values(context: android.content.Context, key: String): Map<String,String> {
    val stored = context.getSharedPreferences("pocket-widgets",0).getString(key, null)
    val data = runCatching { pocketJson.parseToJsonElement(stored!!).jsonObject }.getOrNull()
    return fields.associate { f ->
        val saved = data?.string(f.name, f.default) ?: f.default
        f.name to when (f.kind) {
            "slider" -> saved.toIntOrNull()?.coerceIn(f.min,f.max)?.toString() ?: f.default
            "choice" -> saved.takeIf { it in f.options } ?: f.default
            else -> saved
        }
    }
}

internal fun WidgetSpec.caption(values: Map<String,String>) = (listOf(title) + values.map { (k,v) -> "$k: $v" } +
    series.filter { it.first == values["数据系列"] }.map { it.second.joinToString() }).joinToString("\n")

@Composable
internal fun PocketRange(value: Float, label: String, set: (Float) -> Unit) {
    val ink = Pocket.colors.solid
    val base = Pocket.colors.fillStrong
    val change by rememberUpdatedState(set)
    Canvas(Modifier.fillMaxWidth().height(38.dp).semantics {
        contentDescription = label
        progressBarRangeInfo = ProgressBarRangeInfo(value,0f..1f)
        setProgress { change(it.coerceIn(0f,1f)); true }
    }.pointerInput(Unit) {
        detectTapGestures { change((it.x / size.width).coerceIn(0f,1f)) }
    }.pointerInput(Unit) {
        detectHorizontalDragGestures { p,_ -> p.consume(); change((p.position.x / size.width).coerceIn(0f,1f)) }
    }) {
        val x = size.width * value
        drawLine(base, Offset(0f,center.y),Offset(size.width,center.y),4.dp.toPx())
        drawLine(ink, Offset(0f,center.y),Offset(x,center.y),4.dp.toPx())
        drawCircle(ink,8.dp.toPx(),Offset(x,center.y))
    }
}

@Composable
internal fun PocketWidget(owner: WidgetOwner, index: Int, spec: WidgetSpec) {
    val context = LocalContext.current
    val id = owner.key(index)
    var values by remember(id,spec) { mutableStateOf(spec.values(context,id)) }
    var web by remember { mutableStateOf(false) }
    var applied by remember(values) { mutableStateOf(false) }
    PCard {
        PText(spec.title, style = Pocket.type.title, translate = false)
        when (spec.type) {
            "chart" -> Chart(spec.series.first { it.first == values["数据系列"] }.second)
            "web" -> PTextAction("打开独立预览", { web = true })
            "compare" -> if (spec.images.size == 2) {
                val pair = remember(spec.images) { spec.images.mapNotNull { image ->
                    runCatching { decodePicture(android.util.Base64.decode(image.substringAfter(','),0)) }.getOrNull()
                } }
                if (pair.size == 2) PictureCompare(pair[0],pair[1],true) else PText("图片不可用")
            } else PText(values.values.joinToString(" · "))
            "animation" -> DemoText(spec.sample,values.values.mapNotNull { it.toIntOrNull() })
            else -> PText(values.entries.fold(spec.sample) { text,(name,v) -> text.replace("{$name}",v) }, translate = false)
        }
        spec.fields.forEach { f ->
            val v = values.getValue(f.name)
            fun set(next: String) {
                values = values + (f.name to next.take(512))
                context.getSharedPreferences("pocket-widgets",0).edit().putString(id,JsonObject(values.mapValues { JsonPrimitive(it.value) }).toString()).apply()
            }
            when (f.kind) {
                "switch" -> Row(verticalAlignment = Alignment.CenterVertically) {
                    PText(f.name,Modifier.weight(1f)); PSwitch(v.toBoolean(),{ set(it.toString()) })
                }
                "text" -> PTextField(v,::set,Modifier.fillMaxWidth(),label = f.name)
                "choice" -> {
                    PText(f.name,style = Pocket.type.labelSmall,color = Pocket.colors.inkMuted)
                    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        f.options.forEach { PocketPill(it,it == v,{ set(it) }) }
                    }
                }
                "slider" -> {
                    val unit = when (f.name) {
                        "渐显时长" -> " ms"
                        "输出速度" -> " " + tr("字/秒")
                        else -> ""
                    }
                    PText(tr(f.name) + "  " + v + unit, style = Pocket.type.bodySmall, translate = false)
                    PocketRange((v.toInt()-f.min).toFloat()/(f.max-f.min), f.name) { set((f.min + it * (f.max-f.min)).roundToInt().toString()) }
                }
            }
        }
        PButton(if (applied) "已加入草稿" else "采用", {
            owner.adopt(spec.caption(values)); applied = true
        }, enabled = !applied)
    }
    if (web) PSheet(spec.title,{ web = false },maxHeightFraction = .9f) {
        AndroidView(factory = { ctx -> android.webkit.WebView(ctx).apply {
            settings.apply {
                allowContentAccess = false; allowFileAccess = false; blockNetworkLoads = true
                javaScriptEnabled = true
            }
            webViewClient = object : android.webkit.WebViewClient() {
                override fun shouldOverrideUrlLoading(view: android.webkit.WebView, request: android.webkit.WebResourceRequest) = true
            }
            val policy = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data:; form-action 'none'; base-uri 'none'\">"
            loadData(android.util.Base64.encodeToString((policy + spec.html).toByteArray(),2),"text/html","base64")
        } },modifier = Modifier.fillMaxSize(),onRelease = { it.destroy() })
    }
}

@Composable
private fun Chart(data: List<Float>) {
    var selected by remember(data) { mutableIntStateOf(0) }
    var zoom by remember { mutableFloatStateOf(0f) }
    val ink = Pocket.colors.solid
    val width = max(300,data.size * 22) * (1 + zoom * 2)
    PText("#${selected + 1}    ${data[selected]}")
    Box(Modifier.horizontalScroll(rememberScrollState())) {
        Canvas(Modifier.width(width.dp).height(132.dp).pointerInput(data) {
            detectTapGestures { selected = (it.x/size.width*data.size).toInt().coerceIn(data.indices) }
        }) {
            val lo = min(0f,data.min())
            val span = (max(0f,data.max()) - lo).coerceAtLeast(.000001f)
            val dx = size.width / data.size
            val base = size.height * (1f + lo / span)
            data.forEachIndexed { i,n ->
                val x = dx * (i + .5f)
                drawLine(ink.copy(alpha = if (i == selected) 1f else .4f),Offset(x,base),Offset(x,base - n/span*size.height),dx * .68f)
            }
        }
    }
    PocketRange(zoom,tr("缩放")) { zoom = it }
}

@Composable
private fun DemoText(sample: String, params: List<Int>) {
    val duration = params.getOrNull(0)?.coerceIn(40,2000) ?: PocketMotion.InkMillis
    val speed = params.getOrNull(1)?.coerceIn(1,200) ?: 42
    var playing by remember { mutableStateOf(false) }
    var elapsed by remember { mutableLongStateOf(0) }
    val motion = rememberPocketMotion()
    LaunchedEffect(playing,motion,duration,speed) {
        if (playing && motion) {
            var prev = withFrameMillis { it }
            while (elapsed < sample.length * 1000 / speed + duration) {
                val now = withFrameMillis { it }; elapsed += now - prev; prev = now
            }
            playing = false
        }
    }
    val ink = Pocket.colors.ink
    val text = androidx.compose.ui.text.buildAnnotatedString {
        append(sample)
        if (motion && elapsed > 0) {
            var i = 0
            while (i < sample.length) {
                val end = i + Character.charCount(sample.codePointAt(i))
                val age = elapsed - i * 1000 / speed
                val opacity = if (age < 0) 0f else PocketMotion.inkOpacity(age, duration)
                addStyle(androidx.compose.ui.text.SpanStyle(color = ink.copy(alpha = opacity)),i,end)
                i = end
            }
        }
    }
    PText(text)
    Row {
        PTextAction(if (playing) "暂停" else "播放", {
            if (elapsed >= sample.length * 1000 / speed + duration) elapsed = 0
            playing = !playing
        },enabled = motion)
        PTextAction("重新播放", { elapsed = 1; playing = true }, enabled = motion)
    }
}
