package dev.codexpocket.app.ui

import dev.codexpocket.app.ui.kit.*
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import kotlinx.coroutines.launch

private val CaptureDraftSaver = listSaver<StashNote?, Any>(
    save = { note -> note?.let { listOf(it.id, StashFile.encode(it)) } ?: emptyList() },
    restore = { saved -> StashFile.decode(saved[1] as String, saved[0] as Int) },
)

/**
 * The quick capture: a blank note that already has the keyboard. It makes no decisions; closing it in any
 * way keeps what was typed, and an empty one is thrown away with its number.
 */
@Composable
internal fun StashCaptureSheet(stash: StashService, sharedText: String, sharedUris: List<Uri>, onDone: () -> Unit, onOpenFull: (Int) -> Unit,
    startAsTodo: Boolean = false) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var draft by rememberSaveable(stateSaver = CaptureDraftSaver) { mutableStateOf<StashNote?>(null) }
    var body by rememberSaveable(stateSaver = TextFieldValue.Saver) { mutableStateOf(TextFieldValue(sharedText, TextRange(sharedText.length))) }
    val images = StashText.imagePaths(body.text)
    var importedShares by rememberSaveable { mutableIntStateOf(0) }
    var problem by remember { mutableStateOf<String?>(null) }
    var closing by remember { mutableStateOf(false) }
    // What is written is kept as to-dos, one for every line.
    var todo by rememberSaveable { mutableStateOf(startAsTodo) }
    val focus = remember { FocusRequester() }
    suspend fun add(uri: Uri) {
        val note = draft ?: return
        val name = runCatching { context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c -> if (c.moveToFirst()) c.getString(0) else null } }
            .getOrNull()?.replace(Regex("[\\r\\n\\[\\]()]"), " ")?.take(80) ?: "附件"
        try {
            val stream = context.contentResolver.openInputStream(uri) ?: return
            val path = stash.store.addAsset(note.id, stream, name)
            val image = context.contentResolver.getType(uri)?.startsWith("image/") == true
            body = stashInsert(body, if (image) "![$name]($path)" else "[$name]($path)", block = true)
        } catch (large: StashTooLarge) {
            body = stashInsert(body, "文件：$name（超过 50 MB，未保存到灵感）", block = true)
        } catch (cancelled: kotlinx.coroutines.CancellationException) { throw cancelled }
        catch (_: Exception) { problem = "「$name」没有读出来" }
    }
    LaunchedEffect(Unit) {
        if (draft == null) draft = stash.store.draft()
        while (importedShares < sharedUris.size) {
            add(sharedUris[importedShares])
            importedShares++
        }
        runCatching { focus.requestFocus() }
    }
    fun finish(open: Boolean) {
        if (closing) return
        closing = true
        scope.launch {
            val note = draft
            val saved = if (note == null) null else stash.store.save(note.copy(body = StashText.quick(body.text.trim('\n'), todo)))
            if (open && saved != null) onOpenFull(saved.id) else onDone()
        }
    }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.GetMultipleContents()) { uris -> scope.launch { uris.take(8).forEach { add(it) } } }
    var capture by rememberSaveable { mutableStateOf<String?>(null) }
    val camera = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { ok -> val uri = capture?.let(Uri::parse); capture = null; if (ok && uri != null) scope.launch { add(uri) } }
    BackHandler { finish(false) }
    Box(Modifier.fillMaxSize().background(Pocket.colors.bg.copy(alpha = .35f))
        .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { finish(false) }
        .imePadding().navigationBarsPadding(), contentAlignment = Alignment.BottomCenter) {
        PSurface(Modifier.fillMaxWidth().padding(10.dp).clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
            .testTag("stash-capture"), shape = RoundedCornerShape(26.dp), color = Pocket.colors.surface) {
            Column(Modifier.padding(horizontal = 16.dp, vertical = 10.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    PSwapText(if (todo) "记待办" else "记一条", style = Pocket.type.titleSmall)
                    draft?.let { PText("  #${it.id}", style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted) }
                    Spacer(Modifier.weight(1f))
                    PIconButton(PocketIcons.OpenInFull, "展开编辑", { finish(true) })
                    PButton("完成", { finish(false) }, kind = PButtonKind.Secondary)
                }
                problem?.let { PText(it, style = Pocket.type.caption, color = Pocket.colors.danger) }
                BasicTextField(body, { body = stashContinueList(body, it) }, Modifier.fillMaxWidth().heightIn(min = 110.dp, max = 320.dp).padding(vertical = 6.dp)
                    .focusRequester(focus).testTag("stash-capture-body"),
                    textStyle = Pocket.type.body.copy(color = Pocket.colors.ink), cursorBrush = SolidColor(Pocket.colors.accent),
                    decorationBox = { inner -> Box { if (body.text.isEmpty()) PText(if (todo) "要做的事，一行一件" else "想到什么，先记下来", style = Pocket.type.body, color = Pocket.colors.inkFaint); inner() } })
                if (images.isNotEmpty()) Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(bottom = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    images.mapNotNull(stash.store::asset).forEach { file ->
                        Box(Modifier.size(64.dp).clip(RoundedCornerShape(10.dp)).background(Pocket.colors.sunken)) { LocalImage(file, file.name, 200, Modifier.fillMaxSize()) }
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    PIconButton(PocketIcons.Checklist, if (todo) "不记成待办" else "记成待办", { todo = !todo }, Modifier.testTag("stash-capture-todo"),
                        tint = if (todo) Pocket.colors.accent else androidx.compose.ui.graphics.Color.Unspecified)
                    PIconButton(PocketIcons.Image, "添加图片", { pick.launch("image/*") })
                    PIconButton(PocketIcons.PhotoCamera, "拍照", {
                        runCatching { captureUri(context).also { capture = it.toString(); camera.launch(it) } }.onFailure { capture = null; problem = "相机不可用" }
                    })
                }
            }
        }
    }
}
