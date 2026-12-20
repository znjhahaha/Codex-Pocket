package dev.codexpocket.app.ui

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.*

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Paint
import android.graphics.RectF
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.gestures.*
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import java.io.ByteArrayOutputStream
import kotlin.math.*

internal fun decodePicture(bytes: ByteArray): Bitmap? {
    val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes,0,bytes.size,opts)
    if (opts.outWidth <= 0 || opts.outHeight <= 0) return null
    opts.inJustDecodeBounds = false
    while (max(opts.outWidth,opts.outHeight) / opts.inSampleSize.coerceAtLeast(1) > 3000)
        opts.inSampleSize = opts.inSampleSize.coerceAtLeast(1) * 2
    return BitmapFactory.decodeByteArray(bytes,0,bytes.size,opts)
}

internal data class ViewPosition(val path: String, val width: Int, val height: Int, val x: Int, val y: Int, val desktop: Boolean)
internal data class PageShot(val view: ViewPosition, val image: Bitmap)

internal fun PreviewSession.shot(): PageShot? {
    val page = web ?: return null
    val view = ViewPosition(path, page.width, page.height, page.scrollX, page.scrollY, desktop)
    return PageShot(view, previewPicture(page)?.let(::decodePicture) ?: return null)
}

/** The page as it is drawn now, for the conversation's timeline: nothing is compressed on the thread that draws. */
internal fun PreviewSession.frame(): PageShot? {
    val page = web ?: return null
    val view = ViewPosition(path, page.width, page.height, page.scrollX, page.scrollY, desktop)
    return PageShot(view, previewFrame(page) ?: return null)
}

private data class CompareView(val split: Float = .5f, val side: Boolean = false, val zoom: Float = 1f,
    val focus: Offset = Offset(.5f,.5f), val marks: List<Pair<Offset,Offset>> = emptyList()) {
    fun paint(canvas: android.graphics.Canvas, width: Float, height: Float, a: Bitmap, b: Bitmap, tint: Int, outline: Int) {
        val w = if (side) width / 2 else width
        val pen = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        fun frame(image: Bitmap, left: Float, cut: Float) {
            val scale = min(w/image.width,height/image.height)*zoom
            val x = left + w/2 - image.width*scale*focus.x
            val y = height/2 - image.height*scale*focus.y
            canvas.save()
            canvas.clipRect(left,0f,cut,height)
            canvas.drawBitmap(image,null,RectF(x,y,x+image.width*scale,y+image.height*scale),pen)
            canvas.restore()
        }
        frame(b,if (side) w else 0f,width)
        frame(a,0f,if (side) w else width*split)
        pen.style = Paint.Style.STROKE
        val x = if (side) w else split*width
        for (edge in listOf(true,false)) {
            pen.color = if (edge) outline else tint
            pen.strokeWidth = width * if (edge) .010f else .005f
            canvas.drawLine(x,0f,x,height,pen)
            for ((from,to) in marks) {
                val bounds = RectF(from.x*width,from.y*height,to.x*width,to.y*height)
                bounds.sort()
                canvas.drawOval(bounds,pen)
            }
        }
    }
}

@Composable
internal fun PictureCompare(a: Bitmap, b: Bitmap, aligned: Boolean, before: String = "修改前", after: String = "当前",
    draft: ((String,ByteArray)->Unit)? = null) {
    val matches = aligned && a.width == b.width && a.height == b.height
    var view by remember(a,b) { mutableStateOf(CompareView(side = !matches)) }
    var drawing by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf("") }
    val ink = Pocket.colors.accent.toArgb()
    val ground = Pocket.colors.surface.toArgb()
    val ratio = 1.1f
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (matches) PSegmented(listOf("拖动对比","并排查看"), if (view.side) 1 else 0,
            { view = CompareView(side = it == 1); drawing = false }, Modifier.fillMaxWidth(),enabled = view.marks.isEmpty())
        else PText("画面未对齐，已并排显示", style = Pocket.type.bodySmall)
        Row(Modifier.fillMaxWidth(),horizontalArrangement = Arrangement.SpaceBetween) {
            PText(before,style = Pocket.type.labelSmall)
            PText(after,style = Pocket.type.labelSmall)
        }
        Canvas(Modifier.fillMaxWidth().aspectRatio(1/ratio).background(Pocket.colors.surface)
            .pointerInput(drawing,view.side,a,b) {
                if (drawing) {
                    fun unit(p: Offset) = Offset((p.x/size.width).coerceIn(0f,1f),(p.y/size.height).coerceIn(0f,1f))
                    detectDragGestures(onDragStart = {
                        view = view.copy(marks = view.marks + (unit(it) to unit(it)))
                    }) { p,_ ->
                        p.consume()
                        view.marks.lastOrNull()?.let { last ->
                            view = view.copy(marks = view.marks.dropLast(1) + (last.first to unit(p.position)))
                        }
                    }
                } else detectTransformGestures { center,pan,scale,_ ->
                    if (view.marks.isEmpty()) {
                        val z = (view.zoom*scale).coerceIn(1f,6f)
                        val w = if (view.side) size.width/2f else size.width.toFloat()
                        if (!view.side && scale == 1f && view.zoom == 1f) view = view.copy(split = (center.x/w).coerceIn(0f,1f))
                        else {
                            val point = Offset((center.x % w)/w,center.y/size.height)
                            val next = if (z == 1f) Offset(.5f,.5f) else if (view.zoom == 1f) point
                                else view.focus - Offset(pan.x/w,pan.y/size.height)/z
                            view = view.copy(zoom = z,focus = Offset(next.x.coerceIn(0f,1f),next.y.coerceIn(0f,1f)))
                        }
                    }
                }
            }) { view.paint(drawContext.canvas.nativeCanvas,size.width,size.height,a,b,ink,ground) }
        if (!view.side && view.marks.isEmpty()) PocketRange(view.split,tr("分割线")) { view = view.copy(split = it) }
        Row(verticalAlignment = Alignment.CenterVertically) {
            PTextAction("重置", { view = CompareView(side = view.side); drawing = false })
            if (draft != null) {
                PocketPill("圈选",drawing,{ drawing = !drawing })
                PTextAction("撤销", { view = view.copy(marks = view.marks.dropLast(1)) }, enabled = view.marks.isNotEmpty())
            }
        }
        if (draft != null) {
            PTextField(note,{ note = it },Modifier.fillMaxWidth(),label = "修改意见")
            PButton("加入草稿", {
                val image = Bitmap.createBitmap(1440,(1440*ratio).toInt(),Bitmap.Config.ARGB_8888)
                val canvas = android.graphics.Canvas(image)
                canvas.drawColor(ground)
                view.paint(canvas,image.width.toFloat(),image.height.toFloat(),a,b,ink,ground)
                val bytes = ByteArrayOutputStream()
                image.compress(Bitmap.CompressFormat.JPEG,94,bytes)
                image.recycle()
                draft(note,bytes.toByteArray())
            })
        }
    }
}

@Composable
internal fun ComparePicker(session: PreviewSession?, close: () -> Unit, timeline: PageTimelineLink? = null, opened: Boolean = false,
    draft: (String,List<ByteArray>)->Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var pair by remember { mutableStateOf<Pair<Bitmap,Bitmap>?>(null) }
    var aligned by remember { mutableStateOf(true) }
    // The page across the conversation's turns, opened from here or straight from the conversation's own menu.
    var across by remember { mutableStateOf(opened) }
    var times by remember { mutableStateOf<Pair<String,String>?>(null) }
    val kept = timeline?.captures.orEmpty()
    var error by remember { mutableStateOf(false) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.GetMultipleContents()) { uris ->
        if (uris.isNotEmpty()) scope.launch {
            val shots = withContext(Dispatchers.IO) {
                if (uris.size != 2) emptyList() else uris.mapNotNull { uri ->
                    runCatching { context.contentResolver.openInputStream(uri)?.use { stream ->
                        val bytes = ByteArrayOutputStream()
                        val buf = ByteArray(32768)
                        while (true) {
                            val n = stream.read(buf)
                            if (n < 0) break
                            require(bytes.size() + n <= 24 * 1024 * 1024)
                            bytes.write(buf,0,n)
                        }
                        decodePicture(bytes.toByteArray())
                    } }.getOrNull()
                }
            }
            error = shots.size != 2
            if (!error) { aligned = true; times = null; pair = shots[0] to shots[1] }
        }
    }
    PSheet(if (across && timeline != null) "界面变化" else "前后对比", close,maxHeightFraction = .95f) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).imePadding()) {
            val selected = pair
            if (selected == null && across && timeline != null) {
                if (!opened) PTextAction("返回", { across = false }, Modifier.testTag("page-timeline-leave"), leading = PocketIcons.ArrowBack)
                PageTimelinePanel(timeline) { first, a, second, b ->
                    aligned = first.sameView(second)
                    times = pageTime(first.time) to pageTime(second.time)
                    pair = a to b
                }
            } else if (selected == null) {
                if (session != null) {
                    PRow("保存修改前", {
                        val shot = session.shot()
                        if (shot != null) { session.before = shot; close() } else error = true
                    },subtitle = session.before?.view?.path)
                    session.before?.let { before ->
                        PRow("对比当前页面", {
                            val now = session.shot()
                            if (now == null) error = true else {
                                aligned = before.view == now.view
                                times = null
                                pair = before.image to now.image
                            }
                        })
                    }
                }
                PRow("选择两张截图", { picker.launch("image/*") })
                // Quiet until there is something to show: a conversation whose page was never opened has no pictures.
                if (kept.isNotEmpty()) PRow("界面变化 · ${kept.size}", { across = true }, Modifier.testTag("page-timeline-entry"),
                    subtitle = "每轮改动后的页面，可任选两张对比")
                if (error) PText("请检查两张图片是否可读")
            } else {
                if (across && timeline != null) PTextAction("返回", { pair = null }, Modifier.testTag("page-timeline-back"), leading = PocketIcons.ArrowBack)
                PictureCompare(selected.first,selected.second,aligned,times?.first ?: "修改前",times?.second ?: "当前") { note,bytes ->
                    draft(listOf(tr(if (times != null) "界面变化" else "前后对比"),note).joinToString("\n"),listOf(bytes))
                    close()
                }
            }
        }
    }
}
