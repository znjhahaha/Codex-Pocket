package dev.codexpocket.app.ui

import dev.codexpocket.app.ui.kit.*
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import dev.codexpocket.app.data.*
import java.io.File

/** What the sheet is showing, apart from the numbers that change while it shows it: one picture per kind. */
private fun AppUpdateState.kind(): String = when (this) {
    AppUpdateState.Idle, AppUpdateState.Checking -> "checking"
    is AppUpdateState.Current -> "current"
    is AppUpdateState.Available -> "available"
    is AppUpdateState.Downloading -> "downloading"
    is AppUpdateState.Ready -> "ready"
    is AppUpdateState.Failed -> "failed"
}

/** Hands a downloaded APK to the system's own install screen, or to the setting that must allow it first. */
internal fun installAppUpdate(context: Context, file: File): Boolean = runCatching {
    if (!context.packageManager.canRequestPackageInstalls()) {
        context.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        return@runCatching false
    }
    val uri = FileProvider.getUriForFile(context, context.packageName + ".files", file)
    context.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK))
    true
}.getOrDefault(false)

private fun openReleasePage(context: Context, page: String) {
    runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(page)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
}

/** A ring that closes and a tick drawn inside it: the look for a newer version found none. */
@Composable
private fun UpdateDone(modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val drawn = remember { Animatable(if (motion) 0f else 1f) }
    LaunchedEffect(Unit) { if (drawn.value < 1f) drawn.animateTo(1f, PocketSprings.smooth(.7f)) }
    val path = remember { Path() }
    val part = remember { Path() }
    val measure = remember { PathMeasure() }
    Canvas(modifier.size(64.dp)) {
        val amount = drawn.value.coerceIn(0f, 1f)
        val stroke = 3.dp.toPx()
        drawArc(c.positive, -90f, 360f * (amount / .6f).coerceAtMost(1f), false, Offset(stroke / 2, stroke / 2),
            androidx.compose.ui.geometry.Size(size.width - stroke, size.height - stroke), style = Stroke(stroke, cap = StrokeCap.Round))
        val tick = ((amount - .45f) / .55f).coerceIn(0f, 1f)
        if (tick > 0f) {
            val u = size.width / 24f
            path.rewind(); path.moveTo(7f * u, 12.5f * u); path.lineTo(10.6f * u, 16f * u); path.lineTo(17.2f * u, 8.6f * u)
            measure.setPath(path, false)
            part.rewind(); measure.getSegment(0f, measure.length * tick, part, true)
            drawPath(part, c.positive, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
    }
}

/** The notes of a release, read as headings, points and sentences that come in one after another. */
@Composable
private fun UpdateNotes(release: AppRelease, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val lines = remember(release.notes) { AppReleases.lines(release.notes) }
    val entrance = rememberPocketEntrance()
    Column(modifier.fillMaxWidth().clip(PocketRadii.card).background(c.sunken).padding(horizontal = 14.dp, vertical = 12.dp).testTag("update-notes"),
        verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (lines.isEmpty()) PText("这个版本没有写更新说明", style = Pocket.type.bodySmall, color = c.inkMuted)
        lines.forEachIndexed { index, line ->
            val arrive = Modifier.pocketEntrance(entrance, index.coerceAtMost(12))
            when {
                line.heading -> PText(line.text, arrive.padding(top = if (index == 0) 0.dp else 4.dp).semantics { heading() }, style = Pocket.type.titleSmall)
                line.point -> Row(arrive, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Box(Modifier.padding(top = 8.dp).size(4.dp).background(c.inkFaint, CircleShape))
                    PText(line.text, Modifier.weight(1f), style = Pocket.type.bodySmall, color = c.inkMuted)
                }
                else -> PText(line.text, arrive, style = Pocket.type.bodySmall, color = c.inkMuted)
            }
        }
    }
}

/**
 * Looking for a newer version, and taking it. One sheet goes through it: looking, nothing newer or what is new,
 * the download as it comes, and the hand-over to the system's install screen. Each step blurs into the next.
 */
@Composable
internal fun AppUpdateSheet(updater: AppUpdater, installed: String, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val c = Pocket.colors
    val state by updater.state.collectAsState()
    LaunchedEffect(updater) { if (updater.state.value is AppUpdateState.Idle || updater.state.value is AppUpdateState.Current) updater.check() }
    PSheet("检查更新", onDismiss, subtitle = "现在是 $installed", maxHeightFraction = .86f) {
        PSwap(state.kind(), Modifier.fillMaxWidth().weight(1f, fill = false).testTag("update-sheet"), contentAlignment = Alignment.TopCenter, scale = .97f, slide = .06f, label = "update") { kind ->
            // The numbers of a download change many times a second; the picture is chosen by kind and reads them as they are.
            // A picture on its way out keeps what it last showed.
            var last by remember { mutableStateOf(state) }
            if (state.kind() == kind) SideEffect { last = state }
            val shown = if (state.kind() == kind) state else last
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 18.dp).padding(top = 6.dp, bottom = 14.dp),
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                when (kind) {
                    "checking" -> {
                        Spacer(Modifier.height(18.dp))
                        PBrandLoader(Modifier.size(44.dp), tint = c.ink)
                        PText("正在看有没有新版本", Modifier.testTag("update-checking"), style = Pocket.type.body, color = c.inkMuted)
                        Spacer(Modifier.height(18.dp))
                    }
                    "current" -> {
                        Spacer(Modifier.height(10.dp))
                        UpdateDone()
                        PText("已经是最新版本", Modifier.testTag("update-current"), style = Pocket.type.titleSmall)
                        PText("发布了新版本会在这里看到，每天也会自己看一次。", style = Pocket.type.bodySmall, color = c.inkMuted, textAlign = TextAlign.Center)
                        PButton("再看一次", { updater.check() }, Modifier.testTag("update-again"), kind = PButtonKind.Secondary)
                    }
                    "available" -> (shown as? AppUpdateState.Available)?.release?.let { release ->
                        Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            PText("新版本 ${release.version}", Modifier.testTag("update-available").semantics { heading() }, style = Pocket.type.titleLarge)
                            PText(listOfNotNull(release.title.takeIf { it.isNotBlank() && release.version !in it }, release.size.takeIf { it > 0 }?.let(AppReleases::megabytes)).joinToString(" · "),
                                style = Pocket.type.caption, color = c.inkMuted)
                        }
                        UpdateNotes(release)
                        PButton(if (release.apk != null) "下载并安装" else "打开发布页", { if (release.apk != null) updater.download() else openReleasePage(context, release.page) },
                            Modifier.fillMaxWidth().testTag("update-download"), leading = PocketIcons.Download, haptic = PocketHaptic.Confirm)
                        if (release.apk != null) PTextAction("在浏览器里打开发布页", { openReleasePage(context, release.page) }, Modifier.testTag("update-page"), tint = c.inkMuted)
                    }
                    "downloading" -> (shown as? AppUpdateState.Downloading)?.let { download ->
                        val fraction = if (download.total > 0) (download.received.toFloat() / download.total).coerceIn(0f, 1f) else 0f
                        Spacer(Modifier.height(8.dp))
                        Box(Modifier.size(96.dp), contentAlignment = Alignment.Center) {
                            PRing(fraction, Modifier.fillMaxSize(), stroke = 5.dp, color = c.accent)
                            PRollingNumber((fraction * 100).toDouble(), "${(fraction * 100).toInt()}%", Modifier.testTag("update-percent"), style = Pocket.type.titleLarge) { "${it.toInt()}%" }
                        }
                        PText("正在下载 ${download.release.version}", style = Pocket.type.titleSmall)
                        PText("${AppReleases.megabytes(download.received)} / ${AppReleases.megabytes(download.total)}", Modifier.testTag("update-progress"),
                            style = Pocket.type.caption, color = c.inkMuted)
                        PTextAction("先不下了", updater::cancel, Modifier.testTag("update-cancel"), tint = c.inkMuted)
                    }
                    "ready" -> (shown as? AppUpdateState.Ready)?.let { ready ->
                        Spacer(Modifier.height(10.dp))
                        UpdateDone()
                        PText("${ready.release.version} 下载好了", Modifier.testTag("update-ready"), style = Pocket.type.titleSmall)
                        PText(ready.note ?: "安装由系统完成，配对和数据都会留着。", style = Pocket.type.bodySmall, color = c.inkMuted, textAlign = TextAlign.Center)
                        var asked by remember { mutableStateOf(false) }
                        if (asked) PText("先在系统设置里允许 Pocket 安装应用，回来再点一次“安装”。", Modifier.testTag("update-allow"), style = Pocket.type.caption,
                            color = c.inkMuted, textAlign = TextAlign.Center)
                        PButton("安装", { asked = !installAppUpdate(context, ready.file) }, Modifier.fillMaxWidth().testTag("update-install"), haptic = PocketHaptic.Confirm)
                    }
                    else -> (shown as? AppUpdateState.Failed)?.let { failed ->
                        Spacer(Modifier.height(10.dp))
                        PIcon(PocketIcons.Wifi, null, Modifier.size(32.dp), tint = c.inkFaint)
                        PText(failed.reason, Modifier.testTag("update-failed"), style = Pocket.type.body, color = c.inkMuted, textAlign = TextAlign.Center)
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            PButton("再试一次", { if (failed.release != null) updater.download() else updater.check() }, Modifier.testTag("update-retry"), kind = PButtonKind.Secondary)
                            PButton("打开发布页", { openReleasePage(context, failed.release?.page ?: AppReleases.PAGE) }, Modifier.testTag("update-page"), kind = PButtonKind.Secondary)
                        }
                    }
                }
            }
        }
    }
}

/** The row in Settings that opens the sheet: the version installed, and a mark when a newer one is known. */
@Composable
internal fun AppUpdateRow(updater: AppUpdater, installed: String) {
    val known by updater.known.collectAsState()
    var open by remember { mutableStateOf(false) }
    PocketActionRow("检查更新", PocketIcons.Download, { open = true }, subtitle = known?.let { "有新版本 $it" } ?: "现在是 $installed",
        trailing = if (known != null) ({ Box(Modifier.size(8.dp).pocketBounce(known).background(Pocket.colors.accent, CircleShape).testTag("update-dot")) }) else null)
    if (open) AppUpdateSheet(updater, installed) { open = false }
}
