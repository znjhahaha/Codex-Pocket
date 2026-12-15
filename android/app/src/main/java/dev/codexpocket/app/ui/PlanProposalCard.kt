package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import dev.codexpocket.app.data.ProposedPlan
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Ripple-free controls shared by the proposal reader and confirmation dock. */
@Composable
internal fun planPress(onClick: () -> Unit, enabled: Boolean = true): Modifier {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) .97f else 1f, pocketPressSpring(), label = "plan-press")
    return Modifier.graphicsLayer { scaleX = scale; scaleY = scale; alpha = if (enabled) 1f else .5f }
        .clickable(interactionSource = interaction, indication = null, enabled = enabled, role = Role.Button, onClick = onClick)
}

@Composable
internal fun PlanIconAction(icon: ImageVector, label: String, enabled: Boolean = true, onClick: () -> Unit) {
    val taps = rememberPTaps()
    Box(Modifier.size(48.dp).then(planPress(taps.then(onClick), enabled)), contentAlignment = Alignment.Center) {
        PTapIcon(icon, taps.count, Modifier.size(19.dp), tint = Pocket.colors.inkMuted, contentDescription = tr(label))
    }
}

/** Native text and identity remain intact; opening this reader never submits a command. */
@Composable
internal fun PlanProposalCard(plan: ProposedPlan, messageKey: String, onReopenPlan: (() -> Unit)? = null, writing: Boolean = false) {
    val c = Pocket.colors
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    val identity = "$messageKey/${plan.turnId}/${plan.itemId}"
    var readerOpen by rememberSaveable(identity) { mutableStateOf(false) }
    var readerPosition by rememberSaveable(identity) { mutableIntStateOf(0) }
    var pendingExport by rememberSaveable { mutableStateOf<String?>(null) }
    var copied by remember(plan.revision) { mutableStateOf(false) }
    val renderer = checkNotNull(LocalMarkdownCache.current)
    // Retain the last formatted document while the next increment parses. The native
    // item owns reading state; changing content is not a new reader or cache entry.
    val rendered by rememberPlanRendering(identity, plan.content, renderer) { key, source -> renderer.render(key, source, reviewComments = true) }
    val export = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("text/markdown")) { uri ->
        val snapshot = pendingExport
        pendingExport = null
        if (uri != null && snapshot != null) scope.launch {
            val success = withContext(Dispatchers.IO) {
                runCatching { context.contentResolver.openOutputStream(uri, "wt")?.use { it.write(snapshot.toByteArray(Charsets.UTF_8)) }
                    ?: error("Document unavailable") }.isSuccess
            }
            Toast.makeText(context, tr(if (success) "已保存 Markdown" else "保存失败，请重试"), Toast.LENGTH_SHORT).show()
        }
    }
    val save: () -> Unit = { pendingExport = plan.markdownText; export.launch(plan.markdownFilename) }
    val copy: () -> Unit = { clipboard.setText(AnnotatedString(dev.codexpocket.app.data.CodeComments.copy(plan.content))); copied = true }
    LaunchedEffect(copied) { if (copied) { kotlinx.coroutines.delay(1500); copied = false } }
    PSurface(Modifier.fillMaxWidth().testTag("proposed-plan"), shape = RoundedCornerShape(18.dp), color = c.surface,
        border = BorderStroke(1.dp, c.line.copy(alpha = .65f))) {
        Column {
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                PIcon(PocketIcons.Lightbulb, null, Modifier.size(19.dp), tint = c.ink)
                PText(if (writing) "编写计划" else "计划", Modifier.weight(1f).padding(start = 8.dp)
                    .testTag("plan-title").reasoningSweep(writing), style = Pocket.type.titleSmall)
                PlanIconAction(PocketIcons.ArrowDownToLine, "保存计划 Markdown", pendingExport == null, save)
                PlanIconAction(if (copied) PocketIcons.Check else PocketIcons.ContentCopy, "复制完整计划", onClick = copy)
                PlanIconAction(PocketIcons.OpenInFull, "展开完整计划") { readerOpen = true }
            }
            val limit = with(LocalDensity.current) { 240.dp.roundToPx() }
            var overflowing by remember(identity) { mutableStateOf(false) }
            Box(Modifier.fillMaxWidth().heightIn(max = 240.dp).clipToBounds().testTag("plan-preview")) {
                Column(Modifier.fillMaxWidth().wrapContentHeight(Alignment.Top, unbounded = true)
                    .onSizeChanged { overflowing = it.height > limit }.padding(horizontal = 16.dp).padding(bottom = 16.dp)) {
                    PlanDocumentText(rendered)
                }
                if (overflowing) Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(40.dp)
                    .background(Brush.verticalGradient(listOf(Color.Transparent, c.surface))))
                Box(Modifier.matchParentSize().semantics { contentDescription = tr("阅读完整计划") }.then(planPress({ readerOpen = true })))
            }
            if (onReopenPlan != null) Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("plan-reopen")
                .then(planPress(onReopenPlan)).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                PText("实施此计划？", Modifier.weight(1f), style = Pocket.type.label)
                PIcon(PocketIcons.ArrowForward, null, Modifier.size(18.dp))
            }
        }
    }
    if (readerOpen) Dialog({ readerOpen = false }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        val scroll = rememberScrollState(readerPosition)
        // Restored dialogs wait for the complete document before tracking scroll changes.
        LaunchedEffect(scroll, rendered != null) {
            if (rendered != null) {
                withFrameNanos { }
                scroll.scrollTo(readerPosition)
                snapshotFlow { scroll.value }.collect { readerPosition = it }
            }
        }
        PSurface(Modifier.fillMaxSize().testTag("plan-reader"), color = c.bg) {
            Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()) {
                Row(Modifier.fillMaxWidth().padding(start = 12.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    PIcon(PocketIcons.Lightbulb, null, Modifier.size(19.dp))
                    PText(if (writing) "编写计划" else "计划", Modifier.weight(1f).padding(start = 8.dp)
                        .reasoningSweep(writing), style = Pocket.type.title)
                    PlanIconAction(PocketIcons.ArrowDownToLine, "保存计划 Markdown", pendingExport == null, save)
                    PlanIconAction(if (copied) PocketIcons.Check else PocketIcons.ContentCopy, "复制完整计划", onClick = copy)
                    PlanIconAction(PocketIcons.Close, "关闭计划阅读") { readerOpen = false }
                }
                Column(Modifier.weight(1f).fillMaxWidth().testTag("plan-reader-scroll").verticalScroll(scroll).padding(20.dp)) { PlanDocumentText(rendered) }
            }
        }
    }
}

@Composable
internal fun rememberPlanRendering(identity: String, source: String, rendererKey: Any,
    render: suspend (String, String) -> RenderedMarkdown): State<RenderedMarkdown?> {
    val result = remember(identity, rendererKey) { mutableStateOf<RenderedMarkdown?>(null) }
    val latestSource by rememberUpdatedState(source)
    LaunchedEffect(identity, rendererKey) {
        // Finish each bounded snapshot while retaining only the newest pending source.
        // Cancelling on every token starves long documents; ordered publication does not.
        snapshotFlow { latestSource }.conflate().collect { text ->
            val next = render("$identity/proposal", text)
            coroutineContext.ensureActive()
            result.value = next
        }
    }
    return result
}

@Composable
private fun PlanDocumentText(rendered: RenderedMarkdown?) {
    val renderer = checkNotNull(LocalMarkdownCache.current)
    val c = Pocket.colors
    if (rendered == null) Box(Modifier.fillMaxWidth().height(72.dp).testTag("plan-initial-render")) {
        PText("正在排版计划…", color = c.inkMuted, style = Pocket.type.bodySmall)
    }
    else Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        rendered.parts.forEachIndexed { index, part -> key(index) {
            if (part.comments != null) CodeCommentGroup(part.comments)
            else if (part.table != null) MarkdownTable(part.table)
            else if (part.code != null) CodeBlock(part.code, part.language)
            else part.spans?.let { MarkdownSpans(it, renderer, c.ink.toArgb(), c.solid.toArgb(), tableColumns = part.tableColumns) }
        } }
        rendered.images.forEach { RemoteTranscriptImage(it) }
    }
}
