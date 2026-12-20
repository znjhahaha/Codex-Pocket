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

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas as PageCanvas
import android.graphics.Paint
import android.graphics.RectF
import android.provider.MediaStore
import android.text.StaticLayout
import android.text.TextPaint
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.core.content.FileProvider
import java.io.File
import java.util.UUID

private val widgets = Regex("""(?ms)^```pocket_ui[ \t]*\r?\n(.*?)^```[ \t]*\r?$""")
internal fun shareClean(text: String): String = text
    .replace(Regex("""!?\[([^]\n]*)]\([^)]*\)"""),"$1")
    .replace(Regex("""(?i)(?:[a-z]:[\\/]|\\\\|(?<![\p{L}\p{N}/])/(?!/)|~/)[^\s，。；\x60]+"""),"•••")
    .replace(Regex("""(?i)\b[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}\b"""),"•••")
    .replace(Regex("""(?im)(?:computerId|deviceId|device_id|设备标识)\s*[:=：]\s*\S+"""),"•••")

private fun shareBody(context: Context, owner: WidgetOwner, item: TimelineItem): String {
    if (item.type == "userMessage") return shareClean(UserMessageParsing.parse(item.text).request)
    var n = 0
    return shareClean(widgets.replace(AnswerDirectives.parse(item.text).text) {
        val key = owner.key(n++)
        val spec = parseWidget(it.groupValues[1]) ?: return@replace "…"
        spec.caption(spec.values(context,key))
    })
}

private const val Width = 1200
private const val Height = 3800
private const val Margin = 66
private fun Bitmap.savePage(file: File) {
    file.outputStream().use { check(compress(Bitmap.CompressFormat.PNG,100,it)) }
}
private class Pages(val folder: File, val colors: PocketColors, val project: String, val author: String) {
    val files = mutableListOf<File>()
    private val paint = TextPaint(Paint.ANTI_ALIAS_FLAG)
    private val image = Bitmap.createBitmap(Width,Height,Bitmap.Config.ARGB_8888)
    private val canvas = PageCanvas(image)
    private var y = 0
    init { start() }

    private fun start() {
        canvas.drawColor(colors.surface.toArgb())
        paint.textSize = 36f; paint.isFakeBoldText = true; paint.color = colors.ink.toArgb()
        canvas.drawText("Pocket",Margin.toFloat(),96f,paint)
        paint.isFakeBoldText = false; paint.textSize = 30f; paint.color = colors.inkMuted.toArgb()
        canvas.drawText(project.take(23),230f,96f,paint)
        canvas.drawText((files.size+1).toString(),1080f,96f,paint)
        paint.color = colors.line.toArgb()
        canvas.drawRect(66f,136f,1134f,139f,paint)
        y = 205
    }
    fun finish() {
        val page = Bitmap.createBitmap(image,0,0,Width,(y+Margin).coerceAtMost(Height))
        val file = File(folder,"page-${files.size+1}.png")
        page.savePage(file)
        if (page !== image) page.recycle()
        files.add(file)
    }
    private fun room(h: Int) {
        if (y+h > Height-Margin) { finish(); start() }
    }
    fun message(text: String, user: Boolean, avatar: Boolean) {
        room(180)
        paint.color = (if (user) colors.accent else colors.inkMuted).toArgb()
        if (avatar) canvas.drawCircle(87f,y+12f,18f,paint)
        paint.textSize = 33f; paint.isFakeBoldText = true
        canvas.drawText(if (user) tr("我") else author,if (avatar) 128f else 66f,y+24f,paint)
        y += 58
        paint.color = colors.ink.toArgb(); paint.textSize = 43f; paint.isFakeBoldText = false
        val layout = StaticLayout.Builder.obtain(text,0,text.length,paint,Width-2*Margin)
            .setLineSpacing(8f,1.12f).setIncludePad(false).build()
        var line = 0
        while (line < layout.lineCount) {
            val top = layout.getLineTop(line)
            room(layout.getLineBottom(line)-top)
            var end = line+1
            while (end < layout.lineCount && y+layout.getLineBottom(end)-top <= Height-Margin) end++
            val h = layout.getLineBottom(end-1)-top
            canvas.save()
            canvas.clipRect(0,y,Width,y+h)
            canvas.translate(Margin.toFloat(),(y-top).toFloat())
            layout.draw(canvas)
            canvas.restore()
            y += h
            line = end
        }
        y += 48
    }
    fun picture(bitmap: Bitmap) {
        val scale = minOf((Width-2*Margin).toFloat()/bitmap.width,2000f/bitmap.height)
        val h = (bitmap.height*scale).toInt()
        room(h+32)
        canvas.drawBitmap(bitmap,null,RectF(66f,y.toFloat(),66f+bitmap.width*scale,y+h.toFloat()),null)
        y += h+32
    }
    fun chart(values: List<Float>) {
        room(380)
        val low = minOf(0f,values.min())
        val range = (maxOf(0f,values.max()) - low).coerceAtLeast(.000001f)
        val base = y + 300f * (1f + low / range)
        val dx = (Width-2*Margin).toFloat()/values.size
        paint.color = colors.accent.toArgb()
        values.forEachIndexed { index, n ->
            val left = Margin + index*dx
            val end = base - 300*n/range
            canvas.drawRect(left,minOf(base,end),left + dx*.75f,maxOf(base,end),paint)
        }
        y += 380
    }
}

private data class Mask(val first: Offset,val last: Offset)
private data class SharePage(val file: File,val masks: List<Mask> = emptyList())

private fun redact(image: Bitmap,masks: List<Mask>,color: Int) {
    val canvas = PageCanvas(image)
    val pen = Paint().apply { this.color = color }
    for ((a,b) in masks) {
        val rect = RectF(a.x*image.width,a.y*image.height,b.x*image.width,b.y*image.height)
        rect.sort()
        canvas.drawRect(rect,pen)
    }
}

private fun export(context: Context, pages: List<SharePage>, color: Int, gallery: Boolean): Intent? {
    val output = File(context.cacheDir,"capture/${UUID.randomUUID()}").apply { mkdirs() }
    val uris = ArrayList<android.net.Uri>()
    pages.forEachIndexed { i,page ->
        val image = BitmapFactory.decodeFile(page.file.path,BitmapFactory.Options().apply { inMutable = true })
        redact(image,page.masks,color)
        val file = File(output,"Pocket-${i+1}.png")
        file.outputStream().use { check(image.compress(Bitmap.CompressFormat.PNG,100,it)) }
        image.recycle()
        if (gallery) {
            val resolver = context.contentResolver
            val values = android.content.ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME,file.name)
                put(MediaStore.Images.Media.MIME_TYPE,"image/png")
                if (android.os.Build.VERSION.SDK_INT >= 29) put(MediaStore.Images.Media.IS_PENDING,1)
            }
            val uri = checkNotNull(resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI,values))
            try {
                checkNotNull(resolver.openOutputStream(uri)).use { out -> file.inputStream().use { it.copyTo(out) } }
                if (android.os.Build.VERSION.SDK_INT >= 29) {
                    values.clear(); values.put(MediaStore.Images.Media.IS_PENDING,0)
                    resolver.update(uri,values,null,null)
                }
            } catch (e: Exception) { resolver.delete(uri,null,null); throw e }
        } else uris.add(FileProvider.getUriForFile(context,context.packageName+".files",file))
    }
    if (gallery) return null
    return Intent(Intent.ACTION_SEND_MULTIPLE).apply {
        type = "image/png"
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        putParcelableArrayListExtra(Intent.EXTRA_STREAM,uris)
    }
}

@Composable
internal fun ShareMessages(location: String, timeline: NativeTimeline, item: TimelineItem, close: () -> Unit,
    chat: ChatEntity, allSelected: Boolean = false) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val galleryOwner = LocalDesktopImages.current?.ownerKey
    // A reply is signed by whoever gave it: Codex, or the other agent this conversation is with.
    val author = LocalConversationAgent.current ?: agentDisplayName(chat.agent)
    val epoch = LocalImageConnection.current.first
    val choices = remember { timeline.items.values.filter {
        it.type in setOf("userMessage","agentMessage") && ConversationPresentation.visible(it) && !it.raw.flag("_pocketOptimistic")
    } }
    var chosen by remember { mutableStateOf(if (allSelected) choices.mapTo(mutableSetOf()) { it.key } else setOf(item.key)) }
    var theme by remember { mutableIntStateOf(0) }
    var avatar by remember { mutableStateOf(false) }
    var project by remember { mutableStateOf(false) }
    var pages by remember { mutableStateOf<List<SharePage>>(emptyList()) }
    var current by remember { mutableIntStateOf(0) }
    var busy by remember { mutableStateOf(false) }
    var notice by remember { mutableStateOf("") }
    val colors = when (theme) { 1 -> PocketLightColors; 2 -> PocketDarkColors; else -> Pocket.colors }
    fun work(action: suspend () -> Unit) {
        busy = true
        notice = ""
        scope.launch {
            try { action() }
            catch (e: CancellationException) { throw e }
            catch (_: Exception) { notice = "图片处理失败" }
            finally { busy = false }
        }
    }
    fun generate() = work {
        val selection = choices.filter { it.key in chosen }
        pages = withContext(Dispatchers.Default) {
            val folder = File(context.cacheDir,"pocket-preview/${UUID.randomUUID()}").apply { mkdirs() }
            val writer = Pages(folder, colors, if (project) projectName(chat.cwd) else "", author)
            for (message in selection) {
                val owner = WidgetOwner(location,chat.key,message.key)
                writer.message(shareBody(context,owner,message),message.type == "userMessage",avatar)
                if (message.type == "agentMessage") widgets.findAll(message.text).forEachIndexed { i,block ->
                    val spec = parseWidget(block.groupValues[1]) ?: return@forEachIndexed
                    val chosenSeries = spec.values(context,owner.key(i))["数据系列"]
                    spec.series.firstOrNull { it.first == chosenSeries }?.let { writer.chart(it.second) }
                }
                for (ref in userMessageMedia(message)) {
                    val picture = cachedShareImage(galleryOwner,ref,epoch)?.let(::decodePicture)
                    if (picture == null) writer.message(tr("图片不可用"),true,false)
                    else { writer.picture(picture); picture.recycle() }
                }
                for (source in transcriptImageSources(message)) {
                    if (source.startsWith("data:image/")) {
                        decodePicture(android.util.Base64.decode(source.substringAfter(','),0))?.let { writer.picture(it); it.recycle() }
                    } else writer.message(tr("图片不可用"),message.type == "userMessage",false)
                }
            }
            writer.finish()
            writer.files.map { SharePage(it) }
        }
        current = 0
    }
    fun publish(save: Boolean) = work {
        val result = withContext(Dispatchers.IO) { export(context,pages,colors.ink.toArgb(),save) }
        if (result != null) context.startActivity(Intent.createChooser(result,null)) else notice = "已保存到相册"
    }
    LaunchedEffect(Unit) { if (allSelected) generate() }
    PSheet("分享为图片",close,maxHeightFraction = .94f) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp),verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (busy) PLinearProgress(null)
            if (notice.isNotBlank()) PText(notice)
            if (pages.isEmpty()) {
                PSegmented(listOf("跟随主题","浅色","深色"),theme,{ theme = it },Modifier.fillMaxWidth(),enabled = !busy)
                Row(verticalAlignment = Alignment.CenterVertically,horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    PCheck(avatar,{ avatar = it },enabled = !busy); PText("头像")
                    PCheck(project,{ project = it },enabled = !busy); PText("项目名称")
                }
                val list = rememberLazyListState(choices.indexOfFirst { it.key == item.key }.coerceAtLeast(0))
                LazyColumn(Modifier.weight(1f,false),state = list) {
                    items(choices,key = { it.key }) { entry ->
                        val checked = entry.key in chosen
                        Row(Modifier.fillMaxWidth().clickable(enabled = !busy) {
                            chosen = if (checked) chosen - entry.key else chosen + entry.key
                        }.padding(vertical = 12.dp),horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            PCheck(checked,null)
                            PText(remember(entry) { shareBody(context,WidgetOwner(location,chat.key,entry.key),entry).take(160).ifBlank { "图片" } },
                                maxLines = 3,style = Pocket.type.bodySmall)
                        }
                    }
                }
                PButton("预览",::generate,Modifier.fillMaxWidth(),enabled = !busy && chosen.isNotEmpty())
            } else {
                val page = pages[current]
                val image = remember(page.file) { BitmapFactory.decodeFile(page.file.path).asImageBitmap() }
                fun change(masks: List<Mask>) {
                    pages = pages.toMutableList().also { it[current] = page.copy(masks = masks) }
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    PTextAction("返回", { pages = emptyList() }, enabled = !busy)
                    PText("${current+1} / ${pages.size}",Modifier.weight(1f))
                    PTextAction("上一页",{ current-- },enabled = current > 0)
                    PTextAction("下一页",{ current++ },enabled = current < pages.lastIndex)
                }
                val mask = colors.ink
                val masks by rememberUpdatedState(page.masks)
                Box(Modifier.fillMaxWidth().weight(1f),contentAlignment = Alignment.Center) {
                    Box(Modifier.aspectRatio(image.width.toFloat()/image.height,matchHeightConstraintsFirst = true)) {
                        Image(image,tr("预览"),Modifier.fillMaxSize())
                        Canvas(Modifier.matchParentSize().pointerInput(page.file,busy) {
                            fun unit(p: Offset) = Offset(p.x/size.width,p.y/size.height)
                            var start = Offset.Zero
                            var previous = emptyList<Mask>()
                            if (!busy) detectDragGestures(onDragStart = {
                                start = unit(it)
                                previous = masks
                            },onDragCancel = { change(previous) }) { p,_ ->
                                p.consume()
                                change(previous + Mask(start,unit(p.position)))
                            }
                        }) {
                            masks.forEach {
                                val a = it.first; val b = it.last
                                drawRect(mask,Offset(minOf(a.x,b.x)*size.width,minOf(a.y,b.y)*size.height),
                                    androidx.compose.ui.geometry.Size(kotlin.math.abs(a.x-b.x)*size.width,kotlin.math.abs(a.y-b.y)*size.height))
                            }
                        }
                    }
                }
                Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),verticalAlignment = Alignment.CenterVertically) {
                    PTextAction("撤销遮挡",{ change(masks.dropLast(1)) },enabled = masks.isNotEmpty() && !busy)
                    PTextAction("保存相册",{ publish(true) },enabled = !busy)
                    PButton("分享",{ publish(false) },enabled = !busy)
                }
            }
        }
    }
}
