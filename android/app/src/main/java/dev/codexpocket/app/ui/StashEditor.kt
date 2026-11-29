package dev.codexpocket.app.ui

import dev.codexpocket.app.ui.kit.*
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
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
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.OffsetMapping
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.input.TransformedText
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.codexpocket.app.data.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * One note, edited in place. Markdown stays plain text in the file; the editor only styles it as it is typed, so headings,
 * lists, tasks, quotes and code read as what they are without a separate preview.
 */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
internal fun StashEditor(stash: StashService, s: PocketState, draft: StashNote, onBack: () -> Unit, onOpenNote: (Int) -> Unit,
    onOpenChat: (String) -> Unit, onImplement: (StashNote, Boolean) -> Unit, loadModels: suspend () -> List<NativeModel>, aiAvailable: Boolean) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val notes by stash.store.notes.collectAsState()
    val settings by stash.store.settings.collectAsState()
    val ai by stash.ai.state.collectAsState()
    val id = draft.id
    val stored = notes.firstOrNull { it.id == id }
    val note = stored ?: draft
    var title by remember(id) { mutableStateOf(note.title) }
    var body by remember(id) { mutableStateOf(TextFieldValue(note.body, TextRange(note.body.length))) }
    // What this editor last wrote. A stored text that differs from it came from elsewhere (an AI rewrite) and is adopted.
    var written by remember(id) { mutableStateOf(note.title to note.body) }
    LaunchedEffect(stored?.revision) {
        val current = stored ?: return@LaunchedEffect
        if (current.title to current.body != written) {
            if (current.body != body.text) body = TextFieldValue(current.body, TextRange(current.body.length))
            if (current.title != title) title = current.title
            written = current.title to current.body
        }
    }
    suspend fun flush(): StashNote? {
        val latest = stash.store.note(id)
        if (latest != null && latest.title == title && latest.body == body.text) return latest
        written = title to body.text
        return if (latest == null) stash.store.save(draft.copy(title = title, body = body.text))
        else stash.store.update(id) { it.copy(title = title, body = body.text) }
    }
    LaunchedEffect(title, body.text) { delay(500); if (title.isNotBlank() || body.text.isNotBlank() || stored != null) flush() }
    // However the page closes, the last keystrokes are kept; a deleted note stays deleted.
    var deleted by remember(id) { mutableStateOf(false) }
    val latestTitle by rememberUpdatedState(title); val latestBody by rememberUpdatedState(body.text); val latestDeleted by rememberUpdatedState(deleted)
    DisposableEffect(id) { onDispose { if (!latestDeleted) stash.persistDetached(draft.copy(title = latestTitle, body = latestBody)) } }
    val leave: () -> Unit = { scope.launch { if (title.isBlank() && body.text.isBlank()) stash.store.discard(id) else flush(); onBack() } }
    val pending = ai.pending(id)
    var statusMenu by remember { mutableStateOf(false) }
    var moreMenu by remember { mutableStateOf(false) }
    var modelMenu by remember { mutableStateOf(false) }
    var implement by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    var chooseProject by remember { mutableStateOf(false) }
    var tooLarge by remember { mutableStateOf<String?>(null) }
    var failure by remember { mutableStateOf<String?>(null) }
    var preview by remember { mutableStateOf<java.io.File?>(null) }
    var models by remember { mutableStateOf<List<NativeModel>?>(null) }
    val statusAnchor = rememberPAnchor(); val moreAnchor = rememberPAnchor(); val modelAnchor = rememberPAnchor()
    val focus = remember { FocusRequester() }
    LaunchedEffect(id) { if (note.blank) focus.requestFocus() }
    fun insertAsset(uri: Uri) = scope.launch {
        val name = runCatching { context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c -> if (c.moveToFirst()) c.getString(0) else null } }
            .getOrNull()?.replace(Regex("[\\r\\n\\[\\]()]"), " ")?.take(80) ?: "附件"
        try {
            val stream = context.contentResolver.openInputStream(uri) ?: return@launch
            val path = stash.store.addAsset(id, stream, name)
            val image = context.contentResolver.getType(uri)?.startsWith("image/") == true || name.substringAfterLast('.').lowercase() in setOf("png", "jpg", "jpeg", "webp", "gif")
            body = stashInsert(body, if (image) "![$name]($path)" else "[$name]($path)", block = true)
        } catch (large: StashTooLarge) { tooLarge = name }
        catch (cancelled: kotlinx.coroutines.CancellationException) { throw cancelled }
        catch (_: Exception) { failure = "「$name」没有读出来，没有加进来" }
    }
    val pickImages = rememberLauncherForActivityResult(ActivityResultContracts.GetMultipleContents()) { uris -> uris.take(8).forEach(::insertAsset) }
    val pickFiles = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris -> uris.take(8).forEach(::insertAsset) }
    var capture by remember { mutableStateOf<Uri?>(null) }
    val camera = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { ok -> capture?.let { if (ok) insertAsset(it) }; capture = null }

    Column(Modifier.fillMaxSize().background(Pocket.colors.bg).testTag("stash-editor")) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            PIconButton(PocketIcons.ArrowBack, "返回灵感", leave)
            PText("#$id", Modifier.weight(1f), style = Pocket.type.titleSmall, color = Pocket.colors.inkMuted)
            Box(Modifier.pocketAnchor(statusAnchor)) { PTextAction({ statusMenu = true }) { StashStatusBadge(note.status) } }
            PIconButton(PocketIcons.PushPin, if (note.pinned) "取消置顶" else "置顶", {
                scope.launch { flush(); stash.store.update(id) { it.copy(pinned = !it.pinned) } }
            }, tint = if (note.pinned) Pocket.colors.accent else Color.Unspecified)
            Box(Modifier.pocketAnchor(moreAnchor)) { PIconButton(PocketIcons.MoreHoriz, "更多", { moreMenu = true }) }
        }
        failure?.let { Notice(it, action = "知道了") { failure = null } }
        ai.messages.lastOrNull { it.note == id }?.let { message -> Notice(message.text, action = "知道了") { stash.ai.dismiss(message.serial) } }
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 20.dp)) {
            BasicTextField(title, { title = it.replace('\n', ' ') }, Modifier.fillMaxWidth().padding(vertical = 6.dp).testTag("stash-title"),
                textStyle = Pocket.type.titleLarge.copy(color = Pocket.colors.ink), cursorBrush = SolidColor(Pocket.colors.accent), singleLine = true,
                decorationBox = { inner -> Box { if (title.isEmpty()) PText("标题（可以不写）", style = Pocket.type.titleLarge, color = Pocket.colors.inkFaint); inner() } })
            val meta = listOfNotNull(note.project?.let { "@${projectName(it)}" }, note.sourceTitle?.let { "来自：$it" }).joinToString(" · ")
            if (meta.isNotBlank()) PText(meta, Modifier.padding(bottom = 6.dp), style = Pocket.type.caption, color = Pocket.colors.inkMuted)
            val ink = Pocket.colors
            val styling = remember(ink) { StashMarkdownStyle(ink.inkMuted, ink.accent, ink.sunken) }
            BasicTextField(body, { body = it }, Modifier.fillMaxWidth().heightIn(min = 240.dp).focusRequester(focus).testTag("stash-body"),
                textStyle = Pocket.type.body.copy(color = Pocket.colors.ink), cursorBrush = SolidColor(Pocket.colors.accent),
                visualTransformation = styling, keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                decorationBox = { inner -> Box { if (body.text.isEmpty()) PText("记点什么…", style = Pocket.type.body, color = Pocket.colors.inkFaint); inner() } })
            val images = remember(body.text) { StashText.imagePaths(body.text).mapNotNull { path -> stash.store.asset(path)?.let { path to it } } }
            if (images.isNotEmpty()) Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(vertical = 10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                images.forEach { (path, file) ->
                    Box(Modifier.size(96.dp).clip(RoundedCornerShape(12.dp)).background(Pocket.colors.sunken)) {
                        Box(Modifier.fillMaxSize().combinedClickableCompat { preview = file }) { LocalImage(file, file.name, 320, Modifier.fillMaxSize()) }
                        Box(Modifier.align(Alignment.TopEnd)) {
                            PIconButton(PocketIcons.Close, "移除图片", { body = stashRemoveImage(body, path); scope.launch { flush(); runCatching { file.delete() } } })
                        }
                    }
                }
            }
            StashMentions(body.text, notes, id, onOpenNote)
            if (note.links.isNotEmpty()) {
                PText("关联的会话", Modifier.padding(top = 16.dp, bottom = 4.dp), style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
                val chats = s.chats.associateBy { it.key.encoded }
                note.links.sortedByDescending { it.at }.forEach { link ->
                    val chat = chats[link.chat]
                    val status = chat?.let { homeChatStatus(s, it) }
                    PRow(chat?.title?.ifBlank { null } ?: link.title.ifBlank { "会话" }, { onOpenChat(link.chat) }, icon = PocketIcons.ChatBubbleOutline,
                        subtitle = listOfNotNull(status?.let(context::stateLabel), projectName(link.project).takeIf(String::isNotBlank), (chat?.preview ?: link.last).take(80).takeIf(String::isNotBlank)).joinToString(" · "))
                }
            }
            Spacer(Modifier.height(24.dp))
        }
        StashSuggestions(body, notes.filter { it.id != id }, (notes.mapNotNull { it.project } + s.chats.map { it.cwd }).filter(String::isNotBlank).distinct()) { body = it }
        // AI line: what runs on the computer, and what is waiting for it.
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 2.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            val selected = !body.selection.collapsed
            fun run(action: StashAction) = scope.launch {
                val saved = flush() ?: return@launch
                if (action == StashAction.Polish && selected) stash.ai.enqueue(saved, action, body.selection.min, body.selection.max) else stash.ai.enqueue(saved, action)
            }
            PPill("说清楚", false, { run(StashAction.Clarify) }, enabled = body.text.isNotBlank() && pending.none { it.action == StashAction.Clarify }, leading = PocketIcons.AutoAwesome)
            PPill(if (selected) "润色选中" else "润色", false, { run(StashAction.Polish) }, enabled = body.text.isNotBlank() && pending.none { it.action == StashAction.Polish })
            PPill("生成标题", false, { run(StashAction.Title) }, enabled = body.text.isNotBlank() && pending.none { it.action == StashAction.Title })
            if (ai.undo.containsKey(id)) PPill("撤销 AI 改写", false, { scope.launch { stash.ai.undo(id) } }, leading = PocketIcons.ArrowBack)
            Box(Modifier.pocketAnchor(modelAnchor)) {
                PTextAction(settings.model ?: "默认模型", { modelMenu = true; scope.launch { models = runCatching { loadModels() }.getOrDefault(emptyList()) } }, leading = PocketIcons.Cube)
            }
        }
        if (pending.isNotEmpty()) Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 2.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            if (aiAvailable) PSpinner(Modifier.size(12.dp), 1.5.dp)
            PText(pending.joinToString("、") { it.action.label } + if (aiAvailable) "：电脑处理中，期间改动正文会让结果作废" else "：电脑上线后执行",
                Modifier.weight(1f), style = Pocket.type.caption, color = Pocket.colors.inkMuted, maxLines = 2)
            pending.firstOrNull { it.id != ai.running }?.let { job -> PTextAction("取消", { stash.ai.cancel(job.id) }) }
        }
        StashFormatBar(body, { body = it }, onImage = { pickImages.launch("image/*") }, onFile = { pickFiles.launch(arrayOf("*/*")) }, onCamera = {
            runCatching { captureUri(context).also { capture = it; camera.launch(it) } }.onFailure { capture = null; failure = "相机不可用" }
        })
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            PButton("实施", { implement = true }, Modifier.weight(1f).testTag("stash-implement"), enabled = !note.blank || body.text.isNotBlank(), leading = PocketIcons.PlayCircle)
        }
    }
    if (statusMenu) PMenu("状态", { statusMenu = false }, statusAnchor, widthDp = 200f) {
        StashStatus.entries.forEach { status ->
            PRow(status.label, { statusMenu = false; scope.launch { flush(); stash.store.update(id) { it.copy(status = status) } } }, selected = status == note.status)
        }
    }
    if (moreMenu) PMenu("更多", { moreMenu = false }, moreAnchor, widthDp = 240f) {
        PRow("关联项目", { moreMenu = false; chooseProject = true }, icon = PocketIcons.Folder, subtitle = note.project)
        PRow("删除这条灵感", { moreMenu = false; confirmDelete = true }, icon = PocketIcons.DeleteOutline, destructive = true)
    }
    if (modelMenu) PMenu("模型", { modelMenu = false }, modelAnchor, widthDp = 280f, below = false) {
        PRow("默认模型", { modelMenu = false; scope.launch { stash.store.setSettings { it.copy(model = null) } } }, selected = settings.model == null, subtitle = "用电脑上 Codex 的默认设置")
        when (val list = models) {
            null -> Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) { PSpinner(); PText("正在读取电脑上的模型", style = Pocket.type.bodySmall) }
            else -> if (list.isEmpty()) PText(if (s.online) "电脑没有提供模型列表" else "连接电脑后可选择模型", Modifier.padding(12.dp), style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
            else list.forEach { model ->
                PRow(model.name.ifBlank { model.model }, { modelMenu = false; scope.launch { stash.store.setSettings { it.copy(model = model.model) } } },
                    selected = settings.model == model.model, subtitle = model.model.takeIf { it != model.name })
            }
        }
    }
    if (implement) PSheet("实施 #$id", { implement = false }, subtitle = "新开一个会话，正文、图片和 [Stash #$id] 会填好，选好项目后由你点发送") {
        Column(Modifier.padding(horizontal = 14.dp)) {
            PRow("直接在项目里开发", { implement = false; scope.launch { flush()?.let { onImplement(it, false) } } }, icon = PocketIcons.Edit,
                subtitle = note.project?.let { "默认项目：${projectName(it)}" })
            PRow("新建 git worktree 开发", { implement = false; scope.launch { flush()?.let { onImplement(it, true) } } }, icon = PocketIcons.CallSplit,
                subtitle = "让 Codex 在单独的分支和目录里做")
        }
    }
    if (confirmDelete) PDialog("删除 #$id", { confirmDelete = false }, "删除", {
        confirmDelete = false; deleted = true; scope.launch { stash.store.discard(id); onBack() }
    }, text = "这条灵感和它的图片、附件会从手机上删除，不能恢复。", destructive = true)
    if (chooseProject) StashProjectPicker((notes.mapNotNull { it.project } + s.chats.map { it.cwd }).filter(String::isNotBlank).distinct().sorted(), note.project,
        onDismiss = { chooseProject = false }) { project -> chooseProject = false; scope.launch { flush(); stash.store.update(id) { it.copy(project = project) } } }
    tooLarge?.let { name -> PDialog("文件超过 50 MB", { tooLarge = null }, "只记下文件名", {
        tooLarge = null; body = stashInsert(body, "文件：$name（超过 50 MB，未保存到灵感）", block = true)
    }, text = "「$name」太大，没有复制进来。可以只在正文里记下它的名字。") }
    preview?.let { file -> ImagePreview(file, file.name) { preview = null } }
}

@OptIn(ExperimentalFoundationApi::class)
private fun Modifier.combinedClickableCompat(onClick: () -> Unit) = this.then(Modifier.combinedClickable(onClick = onClick))

/** Notes this one points at with `#N` or `[[标题]]`, one tap away. */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
private fun StashMentions(text: String, notes: List<StashNote>, self: Int, onOpen: (Int) -> Unit) {
    val mentioned = remember(text, notes) {
        val byTitle = StashText.noteLinks(text).mapNotNull { title -> notes.firstOrNull { it.id != self && it.displayTitle.equals(title, ignoreCase = true) } }
        val byId = StashText.idLinks(text).mapNotNull { id -> notes.firstOrNull { it.id == id && it.id != self } }
        (byTitle + byId).distinctBy { it.id }
    }
    if (mentioned.isEmpty()) return
    PText("提到的灵感", Modifier.padding(top = 16.dp, bottom = 4.dp), style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        mentioned.forEach { note -> PPill("#${note.id} ${note.displayTitle}", false, { onOpen(note.id) }) }
    }
}

/** While `[[` or `@` is being typed, the matching notes or projects, ready to complete it. */
@Composable
private fun StashSuggestions(value: TextFieldValue, notes: List<StashNote>, projects: List<String>, onChange: (TextFieldValue) -> Unit) {
    val trigger = remember(value) { stashTrigger(value) } ?: return
    val (kind, start) = trigger
    val query = value.text.substring(start, value.selection.start).drop(if (kind == '[') 2 else 1)
    val options: List<Pair<String, String>> = if (kind == '[') notes.filter { it.displayTitle.contains(query, true) || it.id.toString() == query }.take(8)
        .map { "#${it.id} ${it.displayTitle}" to "[[${it.displayTitle}]]" }
    else projects.filter { projectName(it).contains(query, true) }.take(8).map { "@${projectName(it)}" to "@${projectName(it)}" }
    if (options.isEmpty()) return
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 2.dp).testTag("stash-suggestions"),
        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        options.forEach { (label, token) ->
            PPill(label, false, {
                val text = value.text.replaceRange(start, value.selection.start, "$token ")
                onChange(TextFieldValue(text, TextRange(start + token.length + 1)))
            })
        }
    }
}

/** The `[[` or `@` being typed at the caret, and where it starts. */
internal fun stashTrigger(value: TextFieldValue): Pair<Char, Int>? {
    if (!value.selection.collapsed) return null
    val caret = value.selection.start
    val before = value.text.substring(0, caret)
    val open = before.lastIndexOf("[[")
    if (open >= 0 && "]]" !in before.substring(open) && '\n' !in before.substring(open) && caret - open <= 42) return '[' to open
    val at = before.lastIndexOf('@')
    if (at >= 0 && (at == 0 || before[at - 1].isWhitespace()) && before.substring(at + 1).none { it.isWhitespace() } && caret - at <= 41) return '@' to at
    return null
}

@Composable
private fun StashFormatBar(value: TextFieldValue, onChange: (TextFieldValue) -> Unit, onImage: () -> Unit, onFile: () -> Unit, onCamera: () -> Unit) {
    val selected = !value.selection.collapsed
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 8.dp).testTag("stash-format"),
        verticalAlignment = Alignment.CenterVertically) {
        if (selected) {
            PTextAction("加粗", { onChange(stashWrap(value, "**")) })
            PTextAction("代码", { onChange(stashWrap(value, "`")) })
            PTextAction("删除线", { onChange(stashWrap(value, "~~")) })
        }
        PTextAction("标题", { onChange(stashLinePrefix(value, "## ")) })
        PTextAction("列表", { onChange(stashLinePrefix(value, "- ")) })
        PTextAction("任务", { onChange(stashLinePrefix(value, "- [ ] ")) })
        PTextAction("引用", { onChange(stashLinePrefix(value, "> ")) })
        PTextAction("代码块", { onChange(stashCodeBlock(value)) })
        PIconButton(PocketIcons.Image, "插入图片", onImage)
        PIconButton(PocketIcons.PhotoCamera, "拍照", onCamera)
        PIconButton(PocketIcons.Link, "附加文件", onFile)
    }
}

internal fun stashWrap(value: TextFieldValue, marker: String): TextFieldValue {
    val start = value.selection.min; val end = value.selection.max
    val text = value.text.substring(0, start) + marker + value.text.substring(start, end) + marker + value.text.substring(end)
    return TextFieldValue(text, if (start == end) TextRange(start + marker.length) else TextRange(start, end + marker.length * 2))
}

/** Adds [prefix] to every line the selection touches, or takes it away again when all of them have it. */
internal fun stashLinePrefix(value: TextFieldValue, prefix: String): TextFieldValue {
    val text = value.text
    val first = text.lastIndexOf('\n', (value.selection.min - 1).coerceAtLeast(0)).let { if (it < 0 || value.selection.min == 0) 0 else it + 1 }
    val lastEnd = text.indexOf('\n', value.selection.max).let { if (it < 0) text.length else it }
    val lines = text.substring(first, lastEnd).split('\n')
    val remove = lines.all { it.startsWith(prefix) }
    val changed = lines.joinToString("\n") { if (remove) it.removePrefix(prefix) else prefix + it.trimStart().removePrefix("- [ ] ").removePrefix("- ").removePrefix("## ").removePrefix("> ") }
    val result = text.substring(0, first) + changed + text.substring(lastEnd)
    val caret = (first + changed.length).coerceIn(0, result.length)
    return TextFieldValue(result, TextRange(caret))
}

internal fun stashCodeBlock(value: TextFieldValue): TextFieldValue {
    val start = value.selection.min; val end = value.selection.max
    val lead = if (start > 0 && value.text[start - 1] != '\n') "\n" else ""
    val inner = value.text.substring(start, end)
    val block = "$lead```\n$inner\n```\n"
    val text = value.text.substring(0, start) + block + value.text.substring(end)
    return TextFieldValue(text, TextRange(start + lead.length + 4 + inner.length))
}

/** Inserts [snippet] at the caret; a block snippet gets a line of its own. */
internal fun stashInsert(value: TextFieldValue, snippet: String, block: Boolean = false): TextFieldValue {
    val at = value.selection.max
    val before = value.text.substring(0, at); val after = value.text.substring(at)
    val lead = if (block && before.isNotEmpty() && !before.endsWith('\n')) "\n" else ""
    val trail = if (block && !after.startsWith('\n')) "\n" else ""
    val text = before + lead + snippet + trail + after
    return TextFieldValue(text, TextRange(before.length + lead.length + snippet.length + trail.length))
}

internal fun stashRemoveImage(value: TextFieldValue, path: String): TextFieldValue {
    val pattern = Regex("""!\[[^\]\n]*]\(${Regex.escape(path)}\)\n?""")
    val text = pattern.replace(value.text, "")
    return TextFieldValue(text, TextRange(value.selection.start.coerceAtMost(text.length)))
}

/** Styles Markdown as it is typed. The text itself is never changed, so offsets map one to one. */
internal class StashMarkdownStyle(private val muted: Color, private val accent: Color, private val code: Color) : VisualTransformation {
    private val bold = Regex("""\*\*(?=\S)(.+?)(?<=\S)\*\*""")
    private val strike = Regex("""~~(?=\S)(.+?)(?<=\S)~~""")
    private val inlineCode = Regex("""`[^`\n]+`""")
    private val reference = Regex("""\[\[[^\]\n]+]]|(?<![\w#])#\d+\b|(?<![\w@])@[^\s@#\[\]()]+|\[Stash #\d+]""")
    private val image = StashText.imagePattern

    override fun filter(text: AnnotatedString): TransformedText = TransformedText(style(text.text), OffsetMapping.Identity)

    fun style(source: String): AnnotatedString = buildAnnotatedString {
        append(source)
        var offset = 0
        var fenced = false
        source.split('\n').forEach { line ->
            val end = offset + line.length
            val trimmed = line.trimStart()
            when {
                trimmed.startsWith("```") -> { fenced = !fenced; addStyle(SpanStyle(color = muted, fontFamily = FontFamily.Monospace), offset, end) }
                fenced -> addStyle(SpanStyle(fontFamily = FontFamily.Monospace, background = code), offset, end)
                Regex("^#{1,6} ").containsMatchIn(trimmed) -> {
                    val level = trimmed.takeWhile { it == '#' }.length
                    addStyle(SpanStyle(fontWeight = FontWeight.SemiBold, fontSize = (22 - level * 2).coerceAtLeast(15).sp), offset, end)
                    addStyle(SpanStyle(color = muted), offset, offset + line.indexOf('#') + level + 1)
                }
                trimmed.startsWith("> ") -> addStyle(SpanStyle(color = muted), offset, end)
                trimmed.startsWith("- [x] ") || trimmed.startsWith("- [X] ") -> {
                    addStyle(SpanStyle(color = muted, textDecoration = TextDecoration.LineThrough), offset + line.indexOf('-') + 6, end)
                    addStyle(SpanStyle(color = accent), offset + line.indexOf('-'), offset + line.indexOf('-') + 5)
                }
                trimmed.startsWith("- [ ] ") -> addStyle(SpanStyle(color = accent), offset + line.indexOf('-'), offset + line.indexOf('-') + 5)
                trimmed.startsWith("- ") || trimmed.startsWith("* ") || Regex("""^\d+\. """).containsMatchIn(trimmed) ->
                    addStyle(SpanStyle(color = accent), offset + line.length - trimmed.length, offset + line.length - trimmed.length + trimmed.indexOf(' ') + 1)
            }
            if (!fenced && !trimmed.startsWith("```")) {
                bold.findAll(line).forEach { m -> addStyle(SpanStyle(fontWeight = FontWeight.Bold), offset + m.range.first, offset + m.range.last + 1)
                    addStyle(SpanStyle(color = muted), offset + m.range.first, offset + m.range.first + 2); addStyle(SpanStyle(color = muted), offset + m.range.last - 1, offset + m.range.last + 1) }
                strike.findAll(line).forEach { m -> addStyle(SpanStyle(textDecoration = TextDecoration.LineThrough), offset + m.range.first, offset + m.range.last + 1) }
                inlineCode.findAll(line).forEach { m -> addStyle(SpanStyle(fontFamily = FontFamily.Monospace, background = code), offset + m.range.first, offset + m.range.last + 1) }
                reference.findAll(line).forEach { m -> addStyle(SpanStyle(color = accent), offset + m.range.first, offset + m.range.last + 1) }
                image.findAll(line).forEach { m -> addStyle(SpanStyle(color = muted, fontSize = 12.sp), offset + m.range.first, offset + m.range.last + 1) }
            }
            offset = end + 1
        }
    }
}
