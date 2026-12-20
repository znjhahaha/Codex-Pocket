package dev.codexpocket.app.ui

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.time.Instant
import java.time.ZoneId

/**
 * The conversation's pictures of a page across its turns, and what a preview needs to add to them. A preview takes a
 * picture only of the page it has on screen: [due] is the turn whose result that page shows, and [onCapture] keeps
 * what was taken for it.
 */
internal class PageTimelineLink(
    val due: PageTurn? = null,
    val captures: List<PageCapture> = emptyList(),
    val onCapture: (PageOrder, PageShot) -> Unit = { _, _ -> },
    /** A kept picture, no larger than the side given. Null when it cannot be read any more. */
    val picture: suspend (PageCapture, Int) -> Bitmap? = { _, _ -> null },
)

/** What a picture just taken is kept as. */
internal fun pageCapture(order: PageOrder, port: Int, shot: PageShot, now: Long = System.currentTimeMillis()) = PageCapture("", order.turn.id, port,
    shot.view.path, shot.view.width, shot.view.height, shot.view.x, shot.view.y, shot.view.desktop, now, order.turn.endedAt, order.fresh, order.late)

/** A kept picture read off the phone, sampled down until neither side is over [side]. */
internal suspend fun readPagePicture(file: File, side: Int): Bitmap? = withContext(Dispatchers.IO) {
    runCatching {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return@runCatching null
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / sample > side) sample *= 2
        BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = sample })
    }.getOrNull()
}

/** When a picture's turn ended, the way a reader would say it: the time alone today, with the day before that. */
internal fun pageTime(millis: Long, now: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault()): String {
    val at = Instant.ofEpochMilli(millis).atZone(zone)
    val time = String.format(java.util.Locale.ROOT, "%02d:%02d", at.hour, at.minute)
    return if (at.toLocalDate() == Instant.ofEpochMilli(now).atZone(zone).toLocalDate()) time else "${at.monthValue}/${at.dayOfMonth} $time"
}

/**
 * The page as it stood after each turn that changed files: a strip of small pictures, oldest first, each under the
 * time its turn ended. A picture tapped is shown large at the foot; the two tapped last go to [onCompare], the
 * earlier one first.
 */
@Composable
internal fun PageTimelinePanel(timeline: PageTimelineLink, onCompare: (PageCapture, Bitmap, PageCapture, Bitmap) -> Unit) {
    val captures = timeline.captures
    val scope = rememberCoroutineScope()
    var picked by remember { mutableStateOf(listOf<String>()) }
    val chosen = picked.mapNotNull { id -> captures.firstOrNull { it.id == id } }
    val large = chosen.lastOrNull() ?: captures.lastOrNull()
    var opening by remember { mutableStateOf(false) }
    var unreadable by remember { mutableStateOf(false) }
    Column(Modifier.testTag("page-timeline"), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        LazyRow(Modifier.fillMaxWidth().testTag("page-timeline-strip"), rememberLazyListState((captures.size - 1).coerceAtLeast(0)),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            items(captures, key = { it.id }) { capture ->
                PageThumb(capture, picked.indexOf(capture.id), timeline.picture) {
                    unreadable = false
                    picked = if (capture.id in picked) picked - capture.id else (picked + capture.id).takeLast(2)
                }
            }
        }
        PExpand(chosen.size < 2) { PText("点两张来对比", style = Pocket.type.caption, color = Pocket.colors.inkMuted) }
        PExpand(unreadable) { PText("图片不可用", style = Pocket.type.caption, color = Pocket.colors.danger) }
        PButton("对比这两张", {
            val (before, after) = chosen.sortedBy { it.takenAt }
            opening = true
            scope.launch {
                try {
                    val a = timeline.picture(before, 3000)
                    val b = timeline.picture(after, 3000)
                    if (a != null && b != null) onCompare(before, a, after, b) else unreadable = true
                } finally { opening = false }
            }
        }, Modifier.fillMaxWidth().testTag("page-timeline-compare"), enabled = chosen.size == 2 && !opening, busy = opening)
        // Under what is done with the pictures, never above it: a tall page would push the way to compare off the sheet.
        if (large != null) PSwap(large, Modifier.fillMaxWidth(), label = "page-timeline-large") { capture -> PageLarge(capture, timeline.picture) }
    }
}

@Composable
private fun PageThumb(capture: PageCapture, pick: Int, picture: suspend (PageCapture, Int) -> Bitmap?, onClick: () -> Unit) {
    val c = Pocket.colors
    val image by produceState<Bitmap?>(null, capture.id) { value = picture(capture, 400) }
    val outline by animateColorAsState(if (pick >= 0) c.accent else c.line.copy(alpha = .7f), PocketMotion.color<Color>().orSnap(rememberPocketMotion()), label = "page-thumb")
    val time = pageTime(capture.time)
    Column(Modifier.width(84.dp).testTag("page-thumb:${capture.turn}").clickable(onClick = onClick)
        .semantics(mergeDescendants = true) { selected = pick >= 0; contentDescription = if (capture.late) time + " · " + tr("补拍") else time },
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Box(Modifier.fillMaxWidth().height(148.dp).clip(RoundedCornerShape(10.dp)).background(c.sunken)
            .border(if (pick >= 0) 2.dp else 1.dp, outline, RoundedCornerShape(10.dp))) {
            image?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), alignment = Alignment.TopCenter, contentScale = ContentScale.Crop) }
            if (pick >= 0) Box(Modifier.align(Alignment.TopEnd).padding(5.dp).size(18.dp).clip(CircleShape).background(c.accent).pocketBubblePop(),
                contentAlignment = Alignment.Center) { PText("${pick + 1}", style = Pocket.type.caption.copy(fontFeatureSettings = "tnum"), color = c.surface) }
        }
        PText(time, style = Pocket.type.caption.copy(fontFeatureSettings = "tnum"), color = if (pick >= 0) c.ink else c.inkMuted, maxLines = 1)
        if (capture.late) PText("补拍", style = Pocket.type.caption, color = c.inkFaint, maxLines = 1)
    }
}

/** One picture at its own shape, and under it where it is of and how it came to be taken. */
@Composable
private fun PageLarge(capture: PageCapture, picture: suspend (PageCapture, Int) -> Bitmap?) {
    val c = Pocket.colors
    val image by produceState<Bitmap?>(null, capture.id) { value = picture(capture, 1600) }
    Column(Modifier.fillMaxWidth().testTag("page-large:${capture.turn}"), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Box(Modifier.fillMaxWidth().aspectRatio((capture.width.toFloat() / capture.height.coerceAtLeast(1)).coerceIn(.4f, 2.5f))
            .clip(RoundedCornerShape(12.dp)).background(c.sunken).border(1.dp, c.line.copy(alpha = .7f), RoundedCornerShape(12.dp))) {
            image?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Fit) }
        }
        PText(PreviewReport.address(capture.port, capture.path), style = Pocket.type.caption, color = c.inkMuted, maxLines = 1, translate = false)
        when {
            capture.late -> PText("这一轮结束时没开着预览，画面是 ${pageTime(capture.takenAt)} 打开时补拍的", style = Pocket.type.caption, color = c.inkFaint)
            !capture.fresh -> PText("这一轮结束后页面没有重新加载，画面可能还是改动前的", style = Pocket.type.caption, color = c.inkFaint)
        }
    }
}
