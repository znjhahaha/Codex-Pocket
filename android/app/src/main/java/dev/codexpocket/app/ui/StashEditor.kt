package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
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
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import android.content.Intent
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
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
import androidx.compose.ui.unit.TextUnit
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
    var moreMenu by remember { mutableStateOf(false) }
    var modelMenu by remember { mutableStateOf(false) }
    var aiMenu by remember { mutableStateOf(false) }
    var addMenu by remember { mutableStateOf(false) }
    var titled by remember(id) { mutableStateOf(false) }
    val opened = remember(id) { System.currentTimeMillis() }
    var implement by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    var chooseProject by remember { mutableStateOf(false) }
    var tooLarge by remember { mutableStateOf<String?>(null) }
    var failure by remember { mutableStateOf<String?>(null) }
    var preview by remember { mutableStateOf<java.io.File?>(null) }
    var models by remember { mutableStateOf<List<NativeModel>?>(null) }
    val moreAnchor = rememberPAnchor(); val aiAnchor = rememberPAnchor(); val addAnchor = rememberPAnchor(); val voiceAnchor = rememberPAnchor()
    // Each stretch of words is a field of its own; this is where each can be given the keyboard, and which one has it.
    val fields = remember(id) { mutableStateMapOf<Int, FocusRequester>() }
    var focused by remember(id) { mutableIntStateOf(-1) }
    val titleFocus = remember { FocusRequester() }
    LaunchedEffect(titled) { if (titled) runCatching { titleFocus.requestFocus() } }
    LaunchedEffect(id) { if (note.blank) runCatching { fields[0]?.requestFocus() } }
    val arrivals = rememberPocketArrivals(id)
    val player = rememberStashPlayer()
    // Listening: a recording that is kept with the note, or the phone's own dictation written in at the caret.
    var voiceMenu by remember { mutableStateOf(false) }
    var voice by remember { mutableStateOf<StashVoiceMode?>(null) }
    var elapsed by remember { mutableLongStateOf(0L) }
    var levels by remember { mutableStateOf(emptyList<Float>()) }
    var heard by remember { mutableStateOf("") }
    val recorder = remember { StashRecorder(context.applicationContext) }
    val bodyNow = rememberUpdatedState(body)
    val dictation = remember {
        StashDictation(context.applicationContext, onHeard = { words -> body = stashInsert(bodyNow.value, words) }, onPartial = { heard = it },
            onEnded = { reason -> voice = null; heard = ""; if (reason != null) failure = reason })
    }
    val dictates = remember { StashDictation.available(context) }
    DisposableEffect(id) { onDispose { recorder.cancel(); dictation.stop() } }
    fun keepRecording() {
        val made = recorder.finish()
        voice = null
        if (made == null) { failure = "没有录到声音"; return }
        scope.launch {
            val (file, timed) = made
            // The recording says how long it is; the clock that ran beside it is only the fallback.
            val length = stashAudioMillis(file) ?: timed
            try {
                val path = file.inputStream().use { stash.store.addAsset(id, it, "voice.m4a") }
                body = stashInsert(body, "[录音 ${stashDuration(length)}]($path)", block = true)
            } catch (cancelled: kotlinx.coroutines.CancellationException) { throw cancelled }
            catch (_: Exception) { failure = "这段录音没有存下来" }
            finally { file.delete() }
        }
    }
    fun listen(mode: StashVoiceMode) {
        elapsed = 0; levels = emptyList(); heard = ""
        val started = if (mode == StashVoiceMode.Recording) recorder.start() else dictation.start()
        if (started) voice = mode else failure = if (mode == StashVoiceMode.Recording) "麦克风这会儿用不了" else "这台手机的语音识别这会儿用不了"
    }
    var wanted by remember { mutableStateOf<StashVoiceMode?>(null) }
    val microphone = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        val mode = wanted; wanted = null
        if (granted && mode != null) listen(mode) else if (!granted) failure = "没有麦克风权限，可以在系统设置里打开"
    }
    fun ask(mode: StashVoiceMode) {
        if (androidx.core.content.ContextCompat.checkSelfPermission(context, android.Manifest.permission.RECORD_AUDIO) == android.content.pm.PackageManager.PERMISSION_GRANTED) listen(mode)
        else { wanted = mode; microphone.launch(android.Manifest.permission.RECORD_AUDIO) }
    }
    LaunchedEffect(voice) {
        val started = android.os.SystemClock.elapsedRealtime()
        while (voice != null) {
            elapsed = android.os.SystemClock.elapsedRealtime() - started
            if (voice == StashVoiceMode.Recording) {
                levels = (levels + recorder.level()).takeLast(80)
                if (elapsed >= StashRecordingLimit) keepRecording()
            }
            pocketPause(70)
        }
    }
    // When to bring a to-do, or the whole note, up again.
    var remindFor by remember { mutableStateOf<StashTask?>(null) }
    var remindOpen by remember { mutableStateOf(false) }
    val notifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (!granted) failure = "通知没有打开，到时间不会提醒；可以在系统设置里打开"
    }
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
        // The bar says which note this is and lets it be ticked off. Everything else about it is one tap away under "更多".
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            PIconButton(PocketIcons.ArrowBack, "返回灵感", leave)
            val about = listOfNotNull("#$id", stashWhen(note.created, opened).takeIf(String::isNotBlank),
                note.status.label.takeIf { note.status == StashStatus.Ready || note.status == StashStatus.Doing }, "已置顶".takeIf { note.pinned },
                note.remind?.let { "提醒 " + StashRemind.label(StashRemind.local(it), StashRemind.local(opened)) }).joinToString(" · ")
            PSwapText(about, Modifier.weight(1f).testTag("stash-about"), style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
            val done = note.status == StashStatus.Done
            Box(Modifier.size(PocketSpace.touch), contentAlignment = Alignment.Center) {
                PCheck(done, { finished -> scope.launch { flush(); stash.store.update(id) { it.copy(status = if (finished) StashStatus.Done else StashStatus.Collect) } } },
                    Modifier.testTag("stash-editor-done").semantics { contentDescription = tr(if (done) "标为未完成" else "标为已完成") })
            }
            Box(Modifier.pocketAnchor(moreAnchor)) { PIconButton(PocketIcons.MoreHoriz, "更多", { moreMenu = true }) }
        }
        failure?.let { Notice(it, action = "知道了") { failure = null } }
        ai.messages.lastOrNull { it.note == id }?.let { message -> Notice(message.text, action = "知道了") { stash.ai.dismiss(message.serial) } }
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 20.dp)) {
            // A note is its words. A title is there once it has one, or once it is asked for.
            if (titled || title.isNotBlank()) BasicTextField(title, { title = it.replace('\n', ' ') },
                Modifier.fillMaxWidth().padding(vertical = 6.dp).focusRequester(titleFocus).testTag("stash-title"),
                textStyle = Pocket.type.titleLarge.copy(color = Pocket.colors.ink), cursorBrush = SolidColor(Pocket.colors.accent), singleLine = true,
                decorationBox = { inner -> Box { if (title.isEmpty()) PText("标题", style = Pocket.type.titleLarge, color = Pocket.colors.inkFaint); inner() } })
            val meta = listOfNotNull(note.project?.let { "@${projectName(it)}" }, note.sourceTitle?.let { "来自：$it" }).joinToString(" · ")
            if (meta.isNotBlank()) PText(meta, Modifier.padding(bottom = 6.dp), style = Pocket.type.caption, color = Pocket.colors.inkMuted)
            // The note as it reads: words, and between them the pictures, recordings and documents where they were put.
            val blocks = remember(body.text) { StashText.blocks(body.text) }
            val firstWords = blocks.indexOfFirst { it is StashWords }
            val lastWords = blocks.indexOfLast { it is StashWords }
            val active = blocks.indexOfFirst { it is StashWords && body.selection.min >= it.start && body.selection.max <= it.end }
            // A tool can move the caret into another stretch of words (a picture put in, a recording kept): the keyboard goes with it.
            LaunchedEffect(active, blocks.size) { if (focused >= 0 && active >= 0 && focused != active) runCatching { fields[active]?.requestFocus() } }
            blocks.forEachIndexed { index, block -> key(index, block is StashWords) {
                when (block) {
                    is StashWords -> {
                        val requester = remember { FocusRequester() }
                        DisposableEffect(index) { fields[index] = requester; onDispose { if (fields[index] === requester) fields.remove(index) } }
                        val own = index == active
                        val value = TextFieldValue(body.text.substring(block.start, block.end),
                            if (own) TextRange(body.selection.start - block.start, body.selection.end - block.start) else TextRange(0),
                            body.composition?.takeIf { own && it.min >= block.start && it.max <= block.end }?.let { TextRange(it.start - block.start, it.end - block.start) })
                        StashWordsField(value, { next ->
                            // Two keys can arrive before the page is drawn again: where these words stand is read from
                            // the note as it is now, never from the picture of it this field was last drawn with.
                            (StashText.blocks(body.text).getOrNull(index) as? StashWords)?.let { now ->
                                val (text, at) = StashText.replaceWords(body.text, now, next.text)
                                body = TextFieldValue(text, TextRange(at + next.selection.start, at + next.selection.end),
                                    next.composition?.let { TextRange(at + it.start, at + it.end) })
                            }
                        }, Modifier.fillMaxWidth().then(if (index == lastWords) Modifier.heightIn(min = 180.dp) else Modifier).focusRequester(requester)
                            .onFocusChanged { state -> if (state.isFocused) focused = index else if (focused == index) focused = -1 }
                            .testTag(if (index == firstWords) "stash-body" else "stash-body-$index"),
                            placeholder = "想到什么，记一笔".takeIf { body.text.isEmpty() })
                    }
                    is StashPlaced -> {
                        val kept = block.attachment
                        val file = remember(kept.path) { stash.store.asset(kept.path) }
                        val remove: () -> Unit = {
                            if (player.path == file?.path) player.release()
                            StashText.blocks(body.text).filterIsInstance<StashPlaced>().firstOrNull { it.attachment.path == kept.path }?.let { now ->
                                val text = StashText.withoutBlock(body.text, now)
                                body = TextFieldValue(text, TextRange(now.start.coerceAtMost(text.length)))
                            }
                            scope.launch { flush(); runCatching { file?.delete() } }
                        }
                        val arrive = Modifier.pocketArrival(arrivals, kept.path)
                        when (kept.kind) {
                            StashAttachmentKind.Image -> StashPictureBlock(file, kept.label, kept.path, { preview = it }, remove, arrive)
                            StashAttachmentKind.Audio -> StashAudioBlock(file, kept.label, kept.path, player, remove, arrive)
                            StashAttachmentKind.File -> StashFileBlock(file, kept.label, kept.path, remove, arrive)
                        }
                    }
                }
            } }
            // A picture written into the middle of a line stays where it is in the words and is shown here.
            val images = remember(body.text, blocks) {
                val placed = blocks.filterIsInstance<StashPlaced>().mapTo(HashSet()) { it.attachment.path }
                StashText.imagePaths(body.text).filter { it !in placed }.mapNotNull { path -> stash.store.asset(path)?.let { path to it } }
            }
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
        if (pending.isNotEmpty()) Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 2.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            if (aiAvailable) PSpinner(Modifier.size(12.dp), 1.5.dp)
            PText(pending.joinToString("、") { it.action.label } + if (aiAvailable) "：电脑处理中，期间改动正文会让结果作废" else "：电脑上线后执行",
                Modifier.weight(1f), style = Pocket.type.caption, color = Pocket.colors.inkMuted, maxLines = 2)
            pending.firstOrNull { it.id != ai.running }?.let { job -> PTextAction("取消", { stash.ai.cancel(job.id) }) }
        }
        // Marks for the words that are selected, only while some are.
        if (!body.selection.collapsed) Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp).testTag("stash-format"), verticalAlignment = Alignment.CenterVertically) {
            PTextAction("加粗", { body = stashWrap(body, "**") })
            PTextAction("代码", { body = stashWrap(body, "`") })
            PTextAction("删除线", { body = stashWrap(body, "~~") })
        }
        // One line of tools: help from the computer, a to-do, when to bring it up, the microphone, the rest behind "+",
        // and what the note is for. While the phone is listening the line is what it hears.
        val caretTask = remember(body.text, body.selection) { StashText.tasks(body.text).firstOrNull { !it.done && it.line == stashLineAt(body.text, body.selection.start) } }
        val reminded = caretTask?.due != null || (caretTask == null && note.remind != null)
        PSwap(voice, Modifier.fillMaxWidth(), label = "stash-tools") { listening ->
            if (listening != null) StashVoiceBar(listening == StashVoiceMode.Dictating, elapsed, levels, heard,
                onCancel = { if (listening == StashVoiceMode.Recording) recorder.cancel() else dictation.stop(); voice = null; heard = "" },
                onDone = { if (listening == StashVoiceMode.Recording) keepRecording() else { dictation.stop(); voice = null; heard = "" } },
                modifier = Modifier.padding(start = 12.dp, end = 12.dp, top = 2.dp, bottom = 8.dp))
            else Row(Modifier.fillMaxWidth().padding(start = 6.dp, end = 12.dp, top = 2.dp, bottom = 8.dp).testTag("stash-tools"), verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.pocketAnchor(aiAnchor)) {
                        PIconButton(PocketIcons.AutoAwesome, "让电脑上的 AI 帮忙", { aiMenu = true }, Modifier.testTag("stash-ai"),
                            tint = if (pending.isNotEmpty()) Pocket.colors.accent else Color.Unspecified)
                    }
                    PIconButton(PocketIcons.Checklist, "待办", { body = stashLinePrefix(body, "- [ ] ") }, Modifier.testTag("stash-task"))
                    PIconButton(PocketIcons.NotificationsNone, if (caretTask != null) "提醒这条待办" else "提醒这条灵感", { remindFor = caretTask; remindOpen = true },
                        Modifier.testTag("stash-remind-open"), enabled = body.text.isNotBlank() || title.isNotBlank(), tint = if (reminded) Pocket.colors.accent else Color.Unspecified)
                    Box(Modifier.pocketAnchor(voiceAnchor)) { PIconButton(PocketIcons.Mic, "录音和语音转文字", { voiceMenu = true }, Modifier.testTag("stash-voice")) }
                    Box(Modifier.pocketAnchor(addAnchor)) { PIconButton(PocketIcons.Add, "图片、附件和格式", { addMenu = true }, Modifier.testTag("stash-add")) }
                }
                PButton("实施", { implement = true }, Modifier.padding(start = 6.dp).testTag("stash-implement"), enabled = !note.blank || body.text.isNotBlank(), leading = PocketIcons.PlayCircle)
            }
        }
    }
    if (voiceMenu) PMenu("用说的", { voiceMenu = false }, voiceAnchor, widthDp = 260f, alignStart = true, below = false) {
        PRow("录音", { voiceMenu = false; ask(StashVoiceMode.Recording) }, Modifier.testTag("stash-voice-record"), icon = PocketIcons.Mic, subtitle = "存成一段可以回放的录音")
        PRow("语音转文字", { voiceMenu = false; ask(StashVoiceMode.Dictating) }, Modifier.testTag("stash-voice-dictate"), icon = PocketIcons.Edit, enabled = dictates,
            subtitle = if (dictates) "边说边写进这条灵感" else "这台手机没有语音识别服务，可以用输入法自带的语音输入")
    }
    if (remindOpen) {
        val task = remindFor
        val zone = java.time.ZoneId.systemDefault()
        StashRemindSheet(if (task != null) "待办：${task.text.take(40)}" else "这条灵感", task?.due ?: note.remind?.takeIf { task == null }?.let { StashRemind.local(it, zone) },
            remember(remindOpen) { java.time.LocalDateTime.now().withSecond(0).withNano(0) }, { remindOpen = false }) { at ->
            remindOpen = false
            if (task != null) body = body.copy(text = StashText.remind(body.text, task.line, at)).let { it.copy(selection = TextRange(it.selection.start.coerceAtMost(it.text.length))) }
            scope.launch { flush(); if (task == null) stash.store.update(id) { it.copy(remind = at?.atZone(zone)?.toInstant()?.toEpochMilli()) } }
            if (at != null && android.os.Build.VERSION.SDK_INT >= 33 &&
                androidx.core.content.ContextCompat.checkSelfPermission(context, android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED)
                notifications.launch(android.Manifest.permission.POST_NOTIFICATIONS)
        }
    }
    if (aiMenu) PMenu("让 AI 帮忙", { aiMenu = false }, aiAnchor, widthDp = 260f, alignStart = true, below = false) {
        val selected = !body.selection.collapsed
        fun run(action: StashAction) = scope.launch {
            val saved = flush() ?: return@launch
            if (action == StashAction.Polish && selected) stash.ai.enqueue(saved, action, body.selection.min, body.selection.max) else stash.ai.enqueue(saved, action)
        }
        val written = body.text.isNotBlank()
        PRow("说清楚", { aiMenu = false; run(StashAction.Clarify) }, icon = PocketIcons.AutoAwesome, subtitle = "整理成一条清楚的需求",
            enabled = written && pending.none { it.action == StashAction.Clarify })
        PRow(if (selected) "润色选中的文字" else "润色", { aiMenu = false; run(StashAction.Polish) }, icon = PocketIcons.Edit,
            enabled = written && pending.none { it.action == StashAction.Polish })
        PRow("生成标题", { aiMenu = false; run(StashAction.Title) }, icon = PocketIcons.Description,
            enabled = written && pending.none { it.action == StashAction.Title })
        if (ai.undo.containsKey(id)) PRow("撤销 AI 改写", { aiMenu = false; scope.launch { stash.ai.undo(id) } }, icon = PocketIcons.ArrowBack)
        PDivider(Modifier.padding(vertical = 4.dp))
        PRow("模型", { aiMenu = false; modelMenu = true; scope.launch { models = runCatching { loadModels() }.getOrDefault(emptyList()) } },
            icon = PocketIcons.Cube, subtitle = settings.model ?: "默认模型")
    }
    if (addMenu) PMenu("添加", { addMenu = false }, addAnchor, widthDp = 220f, alignStart = true, below = false) {
        PRow("图片", { addMenu = false; pickImages.launch("image/*") }, Modifier.testTag("stash-add-image"), icon = PocketIcons.Image)
        PRow("拍照", { addMenu = false
            runCatching { captureUri(context).also { capture = it; camera.launch(it) } }.onFailure { capture = null; failure = "相机不可用" } }, icon = PocketIcons.PhotoCamera)
        PRow("文件", { addMenu = false; pickFiles.launch(arrayOf("*/*")) }, icon = PocketIcons.Link)
        PDivider(Modifier.padding(vertical = 4.dp))
        PRow("小标题", { addMenu = false; body = stashLinePrefix(body, "## ") })
        PRow("列表", { addMenu = false; body = stashLinePrefix(body, "- ") })
        PRow("引用", { addMenu = false; body = stashLinePrefix(body, "> ") })
        PRow("代码块", { addMenu = false; body = stashCodeBlock(body) })
    }
    if (moreMenu) PMenu("更多", { moreMenu = false }, moreAnchor, widthDp = 240f) {
        PRow(if (note.pinned) "取消置顶" else "置顶", { moreMenu = false; scope.launch { flush(); stash.store.update(id) { it.copy(pinned = !it.pinned) } } }, icon = PocketIcons.PushPin)
        if (!titled && title.isBlank()) PRow("加标题", { moreMenu = false; titled = true }, Modifier.testTag("stash-add-title"), icon = PocketIcons.Edit)
        PRow("关联项目", { moreMenu = false; chooseProject = true }, icon = PocketIcons.Folder, subtitle = note.project?.let(::projectName))
        if (body.text.isNotBlank() || title.isNotBlank()) {
            val plain = { StashText.plain(note.copy(title = title, body = body.text)) }
            PRow("分享或复制文字", { moreMenu = false
                runCatching { context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, plain()), null)) } },
                Modifier.testTag("stash-share"), icon = PocketIcons.Share)
        }
        if (remember(body.text) { StashText.tasks(body.text).any { it.done } }) PRow("清掉做完的待办", { moreMenu = false
            body = StashText.withoutDone(body.text).let { TextFieldValue(it, TextRange(it.length)) } }, Modifier.testTag("stash-clear-done"), icon = PocketIcons.CheckCheck)
        PDivider(Modifier.padding(vertical = 4.dp))
        PText("进度", Modifier.padding(horizontal = 12.dp, vertical = 6.dp), style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
        StashStatus.entries.forEach { status ->
            PRow(status.label, { moreMenu = false; scope.launch { flush(); stash.store.update(id) { it.copy(status = status) } } }, selected = status == note.status)
        }
        PDivider(Modifier.padding(vertical = 4.dp))
        PRow("删除这条灵感", { moreMenu = false; confirmDelete = true }, icon = PocketIcons.DeleteOutline, destructive = true)
    }
    if (modelMenu) PMenu("模型", { modelMenu = false }, aiAnchor, widthDp = 280f, alignStart = true, below = false) {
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
    if (implement) PSheet("实施 #$id", { implement = false }, subtitle = "新开一个会话，这条灵感和图片会填好，选好项目后由你点发送") {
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
    // A picture is called what the note calls it, not by the name of the file that keeps it.
    preview?.let { file ->
        val called = remember(file, body.text) { StashText.attachments(body.text).firstOrNull { stash.store.asset(it.path) == file }?.label?.ifBlank { null } ?: "图片" }
        ImagePreview(file, called) { preview = null }
    }
}

@OptIn(ExperimentalFoundationApi::class)
private fun Modifier.combinedClickableCompat(onClick: () -> Unit) = this.then(Modifier.combinedClickable(onClick = onClick))

internal enum class StashVoiceMode { Recording, Dictating }

/** A recording ends by itself after this long; it is kept, not thrown away. */
internal const val StashRecordingLimit = 30L * 60 * 1000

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

private val stashListMarker = Regex("""^(\s*)(?:([-*+]) (\[[ xX]] )?|(\d{1,3})\. )(.*)$""")

/**
 * Enter on a line of a list goes on with the list: a to-do with an empty box, a number one higher. Enter on an item
 * with nothing in it ends the list instead. Anything that is not exactly one new line typed is passed through.
 */
internal fun stashContinueList(previous: TextFieldValue, next: TextFieldValue): TextFieldValue {
    val caret = next.selection.start
    if (!next.selection.collapsed || next.composition != null || caret == 0 || next.text.length != previous.text.length + 1 || next.text[caret - 1] != '\n') return next
    if (previous.text != next.text.removeRange(caret - 1, caret)) return next
    val start = next.text.lastIndexOf('\n', caret - 2) + 1
    val match = stashListMarker.find(next.text.substring(start, caret - 1)) ?: return next
    val (indent, bullet, box, number, rest) = match.destructured
    if (rest.isBlank()) return TextFieldValue(next.text.removeRange(start, caret), TextRange(start))
    val lead = indent + (if (number.isNotEmpty()) "${number.toInt() + 1}. " else "$bullet " + (if (box.isNotEmpty()) "[ ] " else ""))
    return TextFieldValue(next.text.replaceRange(caret, caret, lead), TextRange(caret + lead.length))
}

/** The line of the to-do whose box is at [offset] of [text], or null: a tap there ticks it instead of placing the caret. */
internal fun stashTaskBoxAt(text: String, offset: Int): Int? {
    if (offset < 0 || offset > text.length) return null
    val start = text.lastIndexOf('\n', offset - 1) + 1
    val end = text.indexOf('\n', offset).let { if (it < 0) text.length else it }
    val box = StashText.taskBox(text.substring(start, end)) ?: return null
    return if (offset - start in box.first - 2..box.last + 1) text.substring(0, start).count { it == '\n' } else null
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

/** Inserts [snippet] at the caret; a block snippet gets a line of its own, after the line the caret is in the middle of. */
internal fun stashInsert(value: TextFieldValue, snippet: String, block: Boolean = false): TextFieldValue {
    val caret = value.selection.max
    val lineStart = value.text.lastIndexOf('\n', caret - 1) + 1
    val at = if (block && caret > lineStart) value.text.indexOf('\n', caret).let { if (it < 0) value.text.length else it } else caret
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
internal class StashMarkdownStyle(private val muted: Color, private val accent: Color, private val code: Color,
    /** The field draws a to-do's box and a list's dot itself; the characters that say so are then kept out of sight. */
    private val drawn: Boolean = false,
    /** The room a drawn box, and a drawn dot, take up ahead of the words, as text sizes. */
    private val boxRoom: TextUnit = 26.sp, private val dotRoom: TextUnit = 14.sp) : VisualTransformation {
    /**
     * Kept out of sight, and as wide as [room] whatever the characters are and whatever font the phone draws them in.
     * The characters themselves are next to nothing (1sp); the room is the spacing between them. A font's own widths
     * are not to be relied on: where "monospace" is narrow the words used to start under the box.
     */
    private fun hidden(room: TextUnit, characters: Int) = SpanStyle(color = Color.Transparent, fontFamily = FontFamily.Monospace, fontSize = 1.sp,
        letterSpacing = (room.value / characters.coerceAtLeast(1) - .6f).coerceAtLeast(0f).sp)
    private val remind = StashText.remindPattern
    private val bold = Regex("""\*\*(?=\S)(.+?)(?<=\S)\*\*""")
    private val strike = Regex("""~~(?=\S)(.+?)(?<=\S)~~""")
    private val inlineCode = Regex("""`[^`\n]+`""")
    private val reference = Regex("""\[\[[^\]\n]+]]|(?<![\w#])#\d+\b|(?<![\w@])@[^\s@#\[\]()]+|\[Stash #\d+]""")
    private val image = StashText.imagePattern
    private val tag = StashText.tagPattern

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
                drawn && StashText.taskPattern.matches(line) -> {
                    val box = StashText.taskPattern.find(line)!!.groups[2]!!.range.first
                    val words = offset + if (box + 2 < line.length) box + 3 else box + 2
                    val from = offset + line.length - trimmed.length
                    addStyle(hidden(boxRoom, words.coerceAtMost(end) - from), from, words.coerceAtMost(end))
                    if (line[box] != ' ' && words < end) addStyle(SpanStyle(color = muted, textDecoration = TextDecoration.LineThrough), words, end)
                }
                drawn && (trimmed.startsWith("- ") || trimmed.startsWith("* ") || trimmed.startsWith("+ ")) ->
                    addStyle(hidden(dotRoom, 2), offset + line.length - trimmed.length, offset + line.length - trimmed.length + 2)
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
                tag.findAll(line).forEach { m -> addStyle(SpanStyle(color = accent), offset + m.range.first, offset + m.range.last + 1) }
                remind.find(line)?.let { m -> addStyle(SpanStyle(color = accent, fontSize = 12.sp, textDecoration = TextDecoration.None), offset + m.range.first, offset + m.range.last + 1) }
                image.findAll(line).forEach { m -> addStyle(SpanStyle(color = muted, fontSize = 12.sp), offset + m.range.first, offset + m.range.last + 1) }
            }
            offset = end + 1
        }
    }
}
