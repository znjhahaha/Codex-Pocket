package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import android.content.Context
import android.content.Intent
import android.webkit.MimeTypeMap
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import dev.codexpocket.app.data.*
import kotlinx.coroutines.launch
import java.io.File
import java.time.LocalDate
import java.time.LocalDateTime

/**
 * The characters at the head of a line that the editor draws instead of showing: `- [ ] ` as a box, `- ` as a dot.
 * [start] is where the mark itself begins (after any indent) and [end] where the words do.
 */
internal data class StashMark(val line: Int, val lineStart: Int, val start: Int, val end: Int, val task: Boolean, val done: Boolean)

private val stashBullet = Regex("""^(\s*)[-*+] (?!\[[ xX]](?: |$))""")

internal fun stashMarks(text: String): List<StashMark> {
    val marks = ArrayList<StashMark>()
    var offset = 0
    var fenced = false
    text.split('\n').forEachIndexed { index, line ->
        if (StashText.fence(line)) fenced = !fenced
        else if (!fenced) {
            val task = StashText.taskPattern.find(line)
            if (task != null) {
                val box = task.groups[2]!!.range.first
                val end = if (box + 2 < line.length && line[box + 2] == ' ') box + 3 else box + 2
                marks += StashMark(index, offset, offset + line.length - line.trimStart().length, offset + end, true, task.groupValues[2] != " ")
            } else stashBullet.find(line)?.let { marks += StashMark(index, offset, offset + it.groupValues[1].length, offset + it.range.last + 1, false, false) }
        }
        offset += line.length + 1
    }
    return marks
}

/**
 * Keeps a drawn mark whole. Deleting any part of one takes all of it (the line becomes plain words), and the caret
 * never rests inside one: it stays after the box, or steps over it to the line before when it was moving that way.
 */
internal fun stashGuard(previous: TextFieldValue, next: TextFieldValue): TextFieldValue {
    val removed = previous.text.length - next.text.length
    if (removed > 0 && next.selection.collapsed) {
        val at = next.selection.start
        if (at + removed <= previous.text.length && previous.text.removeRange(at, at + removed) == next.text) {
            var from = at
            var to = at + removed
            stashMarks(previous.text).forEach { mark ->
                val touched = from < mark.end && to > mark.start
                if (touched && !(from <= mark.start && to >= mark.end)) { from = minOf(from, mark.start); to = maxOf(to, mark.end) }
            }
            if (from != at || to != at + removed) return TextFieldValue(previous.text.removeRange(from, to), TextRange(from))
        }
    }
    if (!next.selection.collapsed) return next
    val caret = next.selection.start
    val mark = stashMarks(next.text).firstOrNull { caret >= it.lineStart && caret < it.end } ?: return next
    val leftward = previous.text == next.text && previous.selection.collapsed && previous.selection.start == mark.end
    return next.copy(selection = TextRange(if (leftward && mark.lineStart > 0) mark.lineStart - 1 else mark.end))
}

/** The number of the line [offset] is on. */
internal fun stashLineAt(text: String, offset: Int): Int = text.substring(0, offset.coerceIn(0, text.length)).count { it == '\n' }

/**
 * A stretch of a note's words. Markdown stays what is stored; here a to-do is a box that is ticked where it stands and
 * a list item has its dot, drawn over the characters that say so.
 */
@Composable
internal fun StashWordsField(value: TextFieldValue, onValue: (TextFieldValue) -> Unit, modifier: Modifier = Modifier, placeholder: String? = null) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val haptics = rememberPocketHaptics()
    val scope = rememberCoroutineScope()
    val side = 18.dp
    // The words start a fixed way past the box, in the units the box is drawn in, whatever the text size is set to.
    val density = LocalDensity.current
    val styling = remember(c, density) { with(density) { StashMarkdownStyle(c.inkMuted, c.accent, c.sunken, drawn = true,
        boxRoom = (side + 8.dp).toSp(), dotRoom = 14.dp.toSp()) } }
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    val shown by rememberUpdatedState(value)
    val change by rememberUpdatedState(onValue)
    // What these words last were, by this field's own account: keys that arrive between two drawings are judged
    // against the one before them, not against what was last drawn.
    val last = remember { arrayOf(value) }
    last[0] = value
    val marks = remember(value.text) { stashMarks(value.text) }
    val shownMarks by rememberUpdatedState(marks)
    // The box that was just ticked draws itself in; the others are simply what they are.
    var ticked by remember { mutableIntStateOf(-1) }
    val tick = remember { Animatable(1f) }
    val path = remember { Path() }
    val segment = remember { Path() }
    val measure = remember { PathMeasure() }
    BasicTextField(value, { next -> stashGuard(last[0], stashContinueList(last[0], next)).let { kept -> last[0] = kept; onValue(kept) } }, modifier
        .drawBehind {
            val result = layout ?: return@drawBehind
            val length = result.layoutInput.text.length
            marks.forEach { mark ->
                if (mark.start > length) return@forEach
                val line = result.getLineForOffset(mark.start)
                val middle = (result.getLineTop(line) + result.getLineBottom(line)) / 2
                val x = result.getHorizontalPosition(mark.start, true)
                if (!mark.task) { drawCircle(c.inkMuted, 2.5.dp.toPx(), Offset(x + 4.dp.toPx(), middle)); return@forEach }
                val box = side.toPx()
                val origin = Offset(x, middle - box / 2)
                val radius = CornerRadius(box * 7f / 22f)
                val amount = if (mark.line == ticked) tick.value.coerceIn(0f, 1f) else 1f
                drawRoundRect(if (mark.done) lerp(c.sunken, c.solid, amount) else lerp(c.solid, c.sunken, amount), origin, Size(box, box), radius)
                drawRoundRect(if (mark.done) c.solid else c.inkFaint, origin, Size(box, box), radius, style = Stroke(1.dp.toPx()))
                if (mark.done && amount > 0f) {
                    val u = box / 24f
                    path.rewind(); path.moveTo(origin.x + 6f * u, origin.y + 12.5f * u)
                    path.lineTo(origin.x + 10.2f * u, origin.y + 16.5f * u); path.lineTo(origin.x + 18f * u, origin.y + 8f * u)
                    measure.setPath(path, false)
                    segment.rewind(); measure.getSegment(0f, measure.length * amount, segment, true)
                    drawPath(segment, c.onSolid, style = Stroke(2.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
                }
            }
        }
        // A tap on a to-do's box ticks it; anywhere else it is a tap in the text.
        .pointerInput(Unit) {
            awaitEachGesture {
                val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                val result = layout ?: return@awaitEachGesture
                val words = StashText.tasks(shown.text).mapTo(HashSet()) { it.line }
                val mark = shownMarks.firstOrNull { mark ->
                    if (!mark.task || mark.line !in words || mark.end > result.layoutInput.text.length) return@firstOrNull false
                    val line = result.getLineForOffset(mark.start)
                    val x = result.getHorizontalPosition(mark.start, true)
                    val until = maxOf(result.getHorizontalPosition(mark.end, true), x + side.toPx() + 8.dp.toPx())
                    down.position.y >= result.getLineTop(line) && down.position.y <= result.getLineBottom(line) && down.position.x >= x - 12.dp.toPx() && down.position.x < until
                } ?: return@awaitEachGesture
                down.consume()
                val up = waitForUpOrCancellation(PointerEventPass.Initial) ?: return@awaitEachGesture
                up.consume()
                haptics.perform(if (mark.done) PocketHaptic.ToggleOff else PocketHaptic.ToggleOn)
                ticked = mark.line
                scope.launch { tick.snapTo(if (motion) 0f else 1f); tick.animateTo(1f, PocketMotion.state<Float>().orSnap(motion)) }
                change(shown.copy(text = StashText.toggleTask(shown.text, mark.line)))
            }
        }, onTextLayout = { layout = it },
        textStyle = Pocket.type.body.copy(color = c.ink), cursorBrush = SolidColor(c.accent),
        visualTransformation = styling, keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
        decorationBox = { inner -> Box { if (placeholder != null && value.text.isEmpty()) PText(placeholder, style = Pocket.type.body, color = c.inkFaint); inner() } })
}

/** Width over height of a picture as it will be shown, read from its header; 4:3 when that cannot be read. */
internal fun stashPictureRatio(file: File): Float = runCatching {
    val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
    android.graphics.BitmapFactory.decodeFile(file.path, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return@runCatching 4f / 3f
    val turned = runCatching { android.media.ExifInterface(file.path).getAttributeInt(android.media.ExifInterface.TAG_ORIENTATION, 1) }.getOrDefault(1) in setOf(5, 6, 7, 8)
    if (turned) bounds.outHeight.toFloat() / bounds.outWidth else bounds.outWidth.toFloat() / bounds.outHeight
}.getOrDefault(4f / 3f)

/** The small round button on something a note keeps that takes it out again. */
@Composable
private fun StashRemove(label: String, tag: String, onClick: () -> Unit, modifier: Modifier = Modifier, overPicture: Boolean = false) {
    val c = Pocket.colors
    Box(modifier.size(PocketSpace.touch).testTag(tag).pocketPressable(role = androidx.compose.ui.semantics.Role.Button, pressedScale = .88f, highlight = false, onClick = onClick)
        .semantics { contentDescription = tr(label) }, contentAlignment = Alignment.Center) {
        Box(Modifier.size(26.dp).clip(CircleShape).background(if (overPicture) c.bg.copy(alpha = .78f) else c.fillStrong), contentAlignment = Alignment.Center) {
            PIcon(PocketIcons.Close, null, Modifier.size(13.dp), tint = c.inkMuted)
        }
    }
}

/** A picture where it stands in the note, at its own shape. A tap opens it; the mark in its corner takes it out. */
@Composable
internal fun StashPictureBlock(file: File?, label: String, path: String, onOpen: (File) -> Unit, onRemove: () -> Unit, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val ratio = remember(file?.path) { file?.let(::stashPictureRatio) ?: (4f / 3f) }
    Box(modifier.fillMaxWidth().padding(vertical = 6.dp).testTag("stash-picture:$path")) {
        Box(Modifier.heightIn(max = 340.dp).aspectRatio(ratio.coerceIn(.45f, 3.2f)).clip(RoundedCornerShape(14.dp)).background(c.sunken)
            .then(if (file != null) Modifier.clickable(onClickLabel = tr("查看图片")) { onOpen(file) } else Modifier)) {
            if (file != null) LocalImage(file, label.ifBlank { "图片" }, 1280, Modifier.fillMaxSize(), crop = true)
            else Column(Modifier.align(Alignment.Center), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                PIcon(PocketIcons.Image, null, tint = c.inkFaint); PText("图片不在这台手机上了", style = Pocket.type.caption, color = c.inkFaint)
            }
            StashRemove("移除图片", "stash-remove:$path", onRemove, Modifier.align(Alignment.TopEnd), overPicture = true)
        }
    }
}

internal fun stashDuration(millis: Long): String { val seconds = (millis / 1000).coerceAtLeast(0); return "%d:%02d".format(seconds / 60, seconds % 60) }

internal fun stashSize(bytes: Long): String = when {
    bytes >= 1024 * 1024 -> "%.1f MB".format(bytes / 1024f / 1024f)
    bytes >= 1024 -> "${bytes / 1024} KB"
    else -> "$bytes B"
}

/** A recording where it stands in the note: played and paused in place, with how far it has got. */
@Composable
internal fun StashAudioBlock(file: File?, label: String, path: String, player: StashPlayer, onRemove: () -> Unit, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val mine = file != null && player.path == file.path
    val playing = mine && player.playing
    val progress = if (mine && player.duration > 0) player.position.toFloat() / player.duration else 0f
    PSurface(modifier.fillMaxWidth().padding(vertical = 6.dp).testTag("stash-audio:$path"), RoundedCornerShape(16.dp), c.sunken) {
        Row(Modifier.padding(start = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(Modifier.size(PocketSpace.touch).testTag("stash-audio-play:$path")
                .pocketPressable(file != null, androidx.compose.ui.semantics.Role.Button, pressedScale = .9f, highlight = false, haptic = PocketHaptic.Tap) { file?.let(player::toggle) }
                .semantics { contentDescription = tr(if (playing) "暂停" else "播放录音") }, contentAlignment = Alignment.Center) {
                Box(Modifier.size(36.dp).clip(CircleShape).background(if (file != null) c.solid else c.fillStrong), contentAlignment = Alignment.Center) {
                    PSwap(playing, label = "audio-play") { on -> PIcon(if (on) PocketIcons.Pause else PocketIcons.Play, null, Modifier.size(16.dp), c.onSolid) }
                }
            }
            Column(Modifier.weight(1f).padding(vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                PText(label.ifBlank { "录音" }, style = Pocket.type.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val track = c.fillStrongest
                val run = c.ink
                Canvas(Modifier.fillMaxWidth().height(14.dp).pointerInput(file?.path) {
                    detectTapGestures { at -> if (mine) player.seek(at.x / size.width) }
                }) {
                    val y = size.height / 2
                    drawLine(track, Offset(0f, y), Offset(size.width, y), 3.dp.toPx(), StrokeCap.Round)
                    if (progress > 0f) drawLine(run, Offset(0f, y), Offset(size.width * progress.coerceIn(0f, 1f), y), 3.dp.toPx(), StrokeCap.Round)
                    if (mine) drawCircle(run, 5.dp.toPx(), Offset(size.width * progress.coerceIn(0f, 1f), y))
                }
            }
            PText(when { file == null -> "已不在"; mine -> stashDuration(player.position.toLong()) + " / " + stashDuration(player.duration.toLong()); else -> "" },
                style = Pocket.type.caption, color = c.inkMuted, maxLines = 1)
            StashRemove("移除录音", "stash-remove:$path", onRemove)
        }
    }
}

/** A document where it stands in the note. A tap hands it to whatever app opens that kind of file. */
@Composable
internal fun StashFileBlock(file: File?, label: String, path: String, onRemove: () -> Unit, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val context = LocalContext.current
    PSurface(modifier.fillMaxWidth().padding(vertical = 6.dp).testTag("stash-file:$path"), RoundedCornerShape(16.dp), c.sunken) {
        Row(Modifier.then(if (file != null) Modifier.clickable(onClickLabel = tr("打开文件")) { stashOpenFile(context, file) } else Modifier).padding(start = 14.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            PIcon(PocketIcons.Description, null, Modifier.size(20.dp), tint = c.inkMuted)
            Column(Modifier.weight(1f).padding(vertical = 10.dp)) {
                PText(label.ifBlank { "附件" }, style = Pocket.type.bodySmall, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                PText(file?.let { stashSize(it.length()) } ?: "已不在这台手机上", style = Pocket.type.caption, color = c.inkMuted)
            }
            StashRemove("移除附件", "stash-remove:$path", onRemove)
        }
    }
}

internal fun stashOpenFile(context: Context, file: File) {
    runCatching {
        val uri = FileProvider.getUriForFile(context, context.packageName + ".files", file)
        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "*/*"
        context.startActivity(Intent.createChooser(Intent(Intent.ACTION_VIEW).setDataAndType(uri, type).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), null)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }
}

/**
 * What takes the place of the tools while the phone is listening: a mark that it is, how long it has been, what it
 * hears (the level of a recording, or the words of a dictation as they come), and the two ways to end.
 */
@Composable
internal fun StashVoiceBar(dictating: Boolean, elapsed: Long, levels: List<Float>, heard: String, onCancel: () -> Unit, onDone: () -> Unit, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val pulse = if (motion) rememberInfiniteTransition(label = "voice").animateFloat(1f, .35f,
        infiniteRepeatable(tween(700, easing = LinearEasing), RepeatMode.Reverse), label = "voice-dot") else null
    PSurface(modifier.fillMaxWidth().testTag("stash-voice-bar"), RoundedCornerShape(22.dp), c.sunken) {
        Row(Modifier.padding(start = 14.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(Modifier.size(9.dp).graphicsLayer { alpha = pulse?.value ?: 1f }.background(c.danger, CircleShape))
            PText(stashDuration(elapsed), style = Pocket.type.bodySmall, color = c.inkMuted, maxLines = 1)
            if (dictating) PSwapText(heard.takeLast(40).ifBlank { "正在听，说吧" }, Modifier.weight(1f), style = Pocket.type.bodySmall, color = if (heard.isBlank()) c.inkFaint else c.ink)
            else {
                val bar = c.ink
                Canvas(Modifier.weight(1f).height(28.dp)) {
                    val step = 5.dp.toPx()
                    val count = (size.width / step).toInt()
                    val recent = levels.takeLast(count)
                    recent.forEachIndexed { index, level ->
                        val x = size.width - (recent.size - index) * step + step / 2
                        val reach = (3.dp.toPx() + level.coerceIn(0f, 1f) * (size.height - 3.dp.toPx())) / 2
                        drawLine(bar.copy(alpha = .35f + .65f * index / recent.size.coerceAtLeast(1)), Offset(x, size.height / 2 - reach), Offset(x, size.height / 2 + reach), 2.5.dp.toPx(), StrokeCap.Round)
                    }
                }
            }
            PIconButton(PocketIcons.Close, if (dictating) "停止听写" else "不要这段录音", onCancel, Modifier.testTag("stash-voice-cancel"))
            Box(Modifier.size(PocketSpace.touch).testTag("stash-voice-done")
                .pocketPressable(true, androidx.compose.ui.semantics.Role.Button, pressedScale = .9f, highlight = false, haptic = PocketHaptic.Confirm, onClick = onDone)
                .semantics { contentDescription = tr(if (dictating) "完成听写" else "存下这段录音") }, contentAlignment = Alignment.Center) {
                Box(Modifier.size(38.dp).clip(CircleShape).background(c.solid), contentAlignment = Alignment.Center) { PIcon(PocketIcons.Check, null, Modifier.size(18.dp), c.onSolid) }
            }
        }
    }
}

/** One number of a time, stepped up and down; it goes round at either end. */
@Composable
private fun StashStepper(value: Int, last: Int, step: Int, label: String, tag: String, onValue: (Int) -> Unit) {
    val count = last + 1
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        PIconButton(PocketIcons.ExpandLess, "$label 加", { onValue((value + step) % count) }, Modifier.testTag("$tag-up"), haptic = PocketHaptic.Tick)
        Box(Modifier.width(56.dp), contentAlignment = Alignment.Center) {
            PSwapText("%02d".format(value), Modifier.testTag(tag), style = Pocket.type.titleLarge, contentAlignment = Alignment.Center)
        }
        PIconButton(PocketIcons.ExpandMore, "$label 减", { onValue((value - step + count) % count) }, Modifier.testTag("$tag-down"), haptic = PocketHaptic.Tick)
    }
}

/**
 * When to bring something up again. The times most often meant are one tap; any other is a day and a time. [subject]
 * says what the reminder is for, [current] is the time it has now.
 */
@Composable
internal fun StashRemindSheet(subject: String, current: LocalDateTime?, now: LocalDateTime, onDismiss: () -> Unit, onSet: (LocalDateTime?) -> Unit) {
    val c = Pocket.colors
    val today = now.toLocalDate()
    var custom by remember { mutableStateOf(current != null) }
    var day by remember { mutableStateOf<LocalDate>((current ?: now.plusDays(1)).toLocalDate().let { if (it.isBefore(today)) today else it }) }
    var hour by remember { mutableIntStateOf(current?.hour ?: 9) }
    var minute by remember { mutableIntStateOf((current?.minute ?: 0) / 5 * 5) }
    PSheet("提醒", onDismiss, subtitle = subject, maxHeightFraction = .86f) {
        Column(Modifier.fillMaxWidth().weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(horizontal = 14.dp).testTag("stash-remind")) {
            StashRemind.choices(now).forEach { choice ->
                PRow(choice.label, { onSet(choice.at) }, Modifier.testTag("stash-remind:${choice.label}"), icon = PocketIcons.NotificationsNone, haptic = PocketHaptic.Confirm,
                    trailing = StashRemind.label(choice.at, now).takeIf { it != choice.label }?.let { said -> { PText(said, style = Pocket.type.caption, color = c.inkMuted) } })
            }
            PRow("选个时间", { custom = !custom }, Modifier.testTag("stash-remind-custom"), icon = PocketIcons.Tune,
                trailing = { PToggleGlyph(MotionGlyphs.Chevron, custom, Modifier.size(16.dp), tint = c.inkMuted) })
            Column(Modifier.fillMaxWidth().pocketResize()) {
                if (custom) Column(Modifier.fillMaxWidth().padding(top = 4.dp, bottom = 8.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        (0L..13L).forEach { ahead ->
                            val date = today.plusDays(ahead)
                            PPill(StashRemind.day(date, today), date == day, { day = date }, Modifier.testTag("stash-remind-day:$ahead"))
                        }
                    }
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        StashStepper(hour, 23, 1, "小时", "stash-remind-hour") { hour = it }
                        PText(":", style = Pocket.type.titleLarge, color = c.inkMuted)
                        StashStepper(minute, 59, 5, "分钟", "stash-remind-minute") { minute = it }
                    }
                    val at = day.atTime(hour, minute)
                    PButton(if (at.isAfter(now)) "设为 ${StashRemind.label(at, now)}" else "这个时间已经过了", { onSet(at) }, Modifier.fillMaxWidth().testTag("stash-remind-set"),
                        enabled = at.isAfter(now), haptic = PocketHaptic.Confirm)
                }
            }
            if (current != null) PRow("不用提醒了", { onSet(null) }, Modifier.testTag("stash-remind-clear"), icon = PocketIcons.Close, destructive = true)
            Spacer(Modifier.height(8.dp))
        }
    }
}
