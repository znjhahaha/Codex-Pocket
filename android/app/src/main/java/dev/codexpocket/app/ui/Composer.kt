@file:OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.trMark
import dev.codexpocket.app.ui.kit.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.togetherWith
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.snap
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.expandVertically
import androidx.compose.animation.shrinkVertically
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.unit.Constraints
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.R
import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import kotlinx.coroutines.launch
import kotlinx.coroutines.yield

internal data class ComposerAvailability(val send: Boolean, val steer: Boolean, val attach: Boolean, val stop: Boolean)
/** Actual keyboard dismissal or browsing gesture ends editing; focus alone is not a permanent lock. */
internal fun composerShouldReleaseFocus(focused: Boolean, keyboardVisible: Boolean, keyboardWasVisible: Boolean,
    readingHistory: Boolean, transcriptScrolling: Boolean, menuOpen: Boolean, editing: Boolean,
    restoringFocus: Boolean, historyFocusBlocked: Boolean = false, historyGestureSeen: Boolean = false): Boolean = focused && !menuOpen && !editing && !restoringFocus &&
    (historyFocusBlocked || (readingHistory && (transcriptScrolling || historyGestureSeen)) || (keyboardWasVisible && !keyboardVisible))
internal fun composerAvailability(s: PocketState): ComposerAvailability {
    val chat = s.selected
    val ready = chat != null && !chat.isSubagent && s.online && s.activeRuntime?.online == true &&
        (s.accessAllowsSending() || s.accessAllowsSendPreparation()) && !s.busy && !s.sendBusy && !s.uncertainSend && !chat.conflict && !chat.archived
    val content = s.draft?.text?.isNotBlank() == true || s.attachments.isNotEmpty()
    val running = s.timeline.activeTurn != null
    return ComposerAvailability(
        ready && content && s.supports(if (running) "thread/queue/add" else "turn/start"),
        ready && content && running && s.supports("turn/steer"),
        !s.busy && !s.sendBusy,
        chat != null && !chat.isSubagent && s.online && running && !chat.conflict && !s.stopping && s.supports("turn/interrupt"),
    )
}

/**
 * What of the composer a conversation is offered. Codex's has all of it; another agent's has what its runtime answers,
 * and the rest is not there: a control that could never work is not shown switched off.
 */
internal data class ComposerOffers(val permissions: Boolean = true, val steer: Boolean = true, val queue: Boolean = true, val references: Boolean = true)
internal fun composerOffers(s: PocketState) =
    ComposerOffers(s.offers("thread/permissions/read"), s.offers("turn/steer"), s.offers("thread/queue/add"), s.offers("references/list"))

/**
 * Another agent's mode, standing where Codex's permissions do: the name the agent gives the one in force (none while
 * none is), whether a change is on its way, and [warning], the sentence for a mode in which the agent never asks.
 */
internal data class ComposerAgentMode(val name: String?, val pending: Boolean = false, val warning: String? = null,
    val icon: androidx.compose.ui.graphics.vector.ImageVector = PocketIcons.ShieldCheck)
internal fun composerAgentMode(s: PocketState): ComposerAgentMode? {
    val chat = s.selected ?: return null
    val current = (s.agentModesFor(chat) ?: return null).currentMode
    return ComposerAgentMode(current?.name, chat.key in s.agentModePending,
        if (current?.skipsConfirmation == true) "此模式下 ${s.agentName(chat.agent)} 不会请你确认" else null,
        current?.let(::agentModeIcon) ?: PocketIcons.ShieldCheck)
}

/** Selection/composition and the resulting caret identify native replacements even when text repeats. */
internal fun composerReferenceEdit(before: TextFieldValue, after: TextFieldValue): ReferenceTextEdit? {
    if (before.text == after.text) return null
    val selection = before.selection
    if (!selection.collapsed) return referenceTextEdit(before.text, after.text, selection.min, selection.max)
    before.composition?.let { range ->
        referenceTextEdit(before.text, after.text, range.min, range.max)?.let { return it }
    }
    if (!after.selection.collapsed) return null
    val delta = after.text.length - before.text.length
    val cursor = selection.start
    return when {
        delta >= 0 && after.selection.start == cursor + delta -> referenceTextEdit(before.text, after.text, cursor, cursor)
        delta < 0 && after.selection.start == cursor + delta -> referenceTextEdit(before.text, after.text, cursor + delta, cursor)
        delta < 0 && after.selection.start == cursor -> referenceTextEdit(before.text, after.text, cursor, cursor - delta)
        else -> null
    }
}

/** Callback-only surface shared by live composition, previews and host interaction tests. */
@Composable
internal fun PocketComposer(text: String, model: String, detail: String, running: Boolean, availability: ComposerAvailability,
    onText: (String) -> Unit, onModels: () -> Unit, onAttach: () -> Unit, onReferences: () -> Unit,
    onSend: () -> Unit, onSteer: () -> Unit, onStop: () -> Unit, referencesEnabled: Boolean,
    attachments: @Composable () -> Unit = {},
    readingHistory: Boolean = false,
    onModelAnchor: ((Rect) -> Unit)? = null,
    modelMenuExpanded: Boolean? = null,
    transcriptScrolling: Boolean = false,
    attachmentCount: Int = 0,
    suggestions: ComposerSuggestionsState? = null,
    onQuery: (ComposerTrigger?) -> Unit = {},
    onSelectAction: (ComposerAction) -> Unit = {},
    // Return true only after validating snapshot/catalog/generation and accepting the replacement.
    // Parent persists insertVerifiedReference(...).text + encodeReferenceSpans(...spans) atomically.
    // Both use DISPLAY text offsets; prepareReferenceInputs restores wire text at send time.
    // Composer updates its SAME editor/caret, without a second onText call.
    onReference: (value: JsonObject, expectedText: String, start: Int, endExclusive: Int) -> Boolean = { _, _, _, _ -> false },
    onPermissions: () -> Unit = {},
    permissionsExpanded: Boolean = false,
    permissionLabel: String = "权限由电脑上的 Codex 管理",
    onPermissionAnchor: (Rect) -> Unit = {},
    referenceSpans: List<ReferenceSpan> = emptyList(),
    focusRequest: Int = 0,
    // Parent checks before == current draft text, then rebases/persists with the supplied native edit range.
    onTextEdit: ((before: String, after: String, edit: ReferenceTextEdit?) -> Unit)? = null,
    stableLayout: Boolean = false,
    persistent: Boolean = false,
    offers: ComposerOffers = ComposerOffers(),
    // Another agent's conversation: its mode takes the place of the permissions, and opens through onPermissions.
    agentMode: ComposerAgentMode? = null,
    // Whom the empty field speaks to, where it is not Codex.
    placeholder: String? = null,
) {
    val hint = placeholder?.let { tr(it) } ?: stringResource(R.string.message_codex)
    val menuBinding = LocalComposerMenuBinding.current
    val reportAnchor = onModelAnchor ?: menuBinding.onAnchor
    val menuExpanded = modelMenuExpanded ?: menuBinding.expanded
    val modelChevron by animateFloatAsState(if (menuExpanded) 180f else 0f,
        pocketPressSpring(), label = "model-chevron")
    // Felt once per accepted tap: a disabled button never reaches these.
    val haptics = rememberPocketHaptics()
    val send = { haptics.perform(PocketHaptic.Confirm); onSend() }
    val stop = { haptics.perform(PocketHaptic.Tap); onStop() }
    // 0 while idle, 1 while a turn runs. Opening on a running turn starts at 1, so nothing plays.
    val turnGlyph = rememberGlyphToggle(running)
    var expanded by rememberSaveable { mutableStateOf(false) }
    var addMenu by rememberSaveable { mutableStateOf(false) }
    var addAnchor by remember { mutableStateOf<Rect?>(null) }
    var focused by remember { mutableStateOf(false) }
    var referenceMetadataOpen by remember { mutableStateOf(false) }
    // OverlayHost restores its previous focused child after exit. A history dismissal must survive that restore.
    var metadataHistoryFocusBlocked by remember { mutableStateOf(false) }
    val focusManager = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    val inlineFocus = remember { FocusRequester() }
    var restoreInlineFocus by remember { mutableStateOf(false) }
    val editorScope = rememberCoroutineScope()
    // The repository owns draft bodies. Saving them again in the Activity Bundle can exceed Binder limits.
    var savedStart by rememberSaveable { mutableIntStateOf(0) }
    var savedEnd by rememberSaveable { mutableIntStateOf(0) }
    val savedSelection = TextRange(savedStart, savedEnd)
    var editor by remember { mutableStateOf(TextFieldValue(text, savedSelection)) }
    val pendingDraftEchoes = remember { mutableListOf<String>() }
    var editorReferences by remember { mutableStateOf(validReferenceSpans(text, referenceSpans)) }
    var appliedReferences by remember { mutableStateOf(referenceSpans) }
    var editorMounted by remember { mutableStateOf(true) }
    DisposableEffect(Unit) { onDispose { editorMounted = false } }
    val inputActive = LocalPocketInputActive.current
    val inlineInputActive = inputActive()
    LaunchedEffect(focusRequest) {
        if (focusRequest > 0) {
            metadataHistoryFocusBlocked = false
            expanded = false
            addMenu = false
            restoreInlineFocus = true
        }
    }
    LaunchedEffect(readingHistory) { if (!readingHistory) metadataHistoryFocusBlocked = false }
    LaunchedEffect(restoreInlineFocus, expanded, addMenu, menuExpanded, permissionsExpanded, referenceMetadataOpen, inlineInputActive) {
        if (restoreInlineFocus && !expanded && !addMenu && !menuExpanded && !permissionsExpanded && !referenceMetadataOpen && inlineInputActive && editorMounted) {
            metadataHistoryFocusBlocked = false
            withFrameNanos { }
            if (editorMounted && inputActive()) { inlineFocus.requestFocus(); keyboard?.show() }
            restoreInlineFocus = false
        }
    }
    LaunchedEffect(text, referenceSpans) {
        // StateFlow/recomposition can deliver an earlier accepted keystroke
        // after the editor has already accepted more input. Acknowledge that
        // echo without replacing the current text, caret, or IME composition.
        val acknowledgement=pendingDraftEchoes.indexOf(text)
        if(acknowledgement>=0) {
            repeat(acknowledgement+1) {pendingDraftEchoes.removeAt(0)}
            if(pendingDraftEchoes.isNotEmpty()) return@LaunchedEffect
        } else if(text!=editor.text) pendingDraftEchoes.clear()
        if (text != editor.text) {
            editorReferences = validReferenceSpans(text, referenceSpans)
            editor = editor.copy(text = text,
                selection = TextRange(savedSelection.start.coerceIn(0, text.length), savedSelection.end.coerceIn(0, text.length)), composition = null)
        } else if (referenceSpans != appliedReferences) editorReferences = validReferenceSpans(text, referenceSpans)
        appliedReferences = referenceSpans
    }
    val updateEditor: (TextFieldValue) -> Unit = { value ->
        val before = editor
        val changed = value.text != editor.text
        val edit = if (changed) composerReferenceEdit(before, value) else null
        if (changed) editorReferences = rebaseReferenceSpans(before.text, value.text, editorReferences, edit)
        editor = value
        savedStart = value.selection.start
        savedEnd = value.selection.end
        if (changed) {
            pendingDraftEchoes.add(value.text)
            if (onTextEdit != null) onTextEdit(before.text, value.text, edit) else onText(value.text)
        }
    }
    val updateInlineEditor: (TextFieldValue) -> Unit = { value ->
        if (value.text != editor.text) updateEditor(value)
        else {
            editor = value
            if (!value.selection.collapsed) {
                savedStart = value.selection.start
                savedEnd = value.selection.end
            } else {
                // CoreTextField emits a collapsed selection before its blur callback. Wait for
                // the next focus frame before treating a collapse as a deliberate caret move.
                editorScope.launch {
                    withFrameNanos { }
                    if (focused && !expanded && inputActive() && editor == value) {
                        savedStart = value.selection.start
                        savedEnd = value.selection.end
                    }
                }
            }
        }
    }
    val keyboardVisible = WindowInsets.ime.getBottom(LocalDensity.current) > 0
    var keyboardWasVisible by remember { mutableStateOf(false) }
    // ChatScreen's history threshold collector can publish after the scroll-in-progress edge ends.
    // Keep that edge for this focus session so an immediate tap cannot leave a permanent editing lock.
    var historyGestureSeen by remember { mutableStateOf(false) }
    val interactionMenuOpen = addMenu || menuExpanded || permissionsExpanded || referenceMetadataOpen || !inlineInputActive
    LaunchedEffect(focused, keyboardVisible, readingHistory, transcriptScrolling, interactionMenuOpen, expanded, restoreInlineFocus, metadataHistoryFocusBlocked, historyGestureSeen) {
        if (!focused || expanded || restoreInlineFocus) historyGestureSeen = false
        else if (transcriptScrolling && !interactionMenuOpen) historyGestureSeen = true
        if (composerShouldReleaseFocus(focused, keyboardVisible, keyboardWasVisible, readingHistory,
                transcriptScrolling, interactionMenuOpen, expanded, restoreInlineFocus, metadataHistoryFocusBlocked, historyGestureSeen)) {
            restoreInlineFocus = false
            keyboard?.hide()
            focusManager.clearFocus(force = true)
            focused = false
            keyboardWasVisible = false
            historyGestureSeen = false
        } else if (!focused) keyboardWasVisible = false
        else if (keyboardVisible) keyboardWasVisible = true
    }
    val compact = composerIsCompact(readingHistory, (focused && !metadataHistoryFocusBlocked) || restoreInlineFocus,
        expanded, addMenu || menuExpanded || permissionsExpanded || referenceMetadataOpen, keyboardVisible,stableLayout)
    val reportReferenceMetadata: (Boolean) -> Unit = { open ->
        referenceMetadataOpen = open
        if (!open && readingHistory && !keyboardVisible) metadataHistoryFocusBlocked = true
    }
    var dismissedTrigger by remember { mutableStateOf<ComposerTrigger?>(null) }
    val detectedTrigger = remember(editor.text, editor.selection, focused, expanded, addMenu, menuExpanded, referenceMetadataOpen, inlineInputActive, suggestions != null) {
        if (suggestions != null && focused && !expanded && !addMenu && !menuExpanded && !referenceMetadataOpen && inlineInputActive)
            composerTrigger(editor.text, editor.selection.start, editor.selection.end) else null
    }
    val activeTrigger = detectedTrigger?.takeUnless { it == dismissedTrigger }
    val reportQuery by rememberUpdatedState(onQuery)
    LaunchedEffect(activeTrigger, suggestions != null) { if (suggestions != null) reportQuery(activeTrigger) }
    val selectSuggestion: (ComposerSuggestion) -> Unit = select@{ candidate ->
        val trigger = activeTrigger ?: return@select
        val state = suggestions ?: return@select
        if (!editorMounted || !inputActive() || !focused || expanded || addMenu || menuExpanded || referenceMetadataOpen ||
            candidate !in composerSuggestionGroups(trigger, state).flatMap { it.candidates }) return@select
        val token = candidate.reference?.let(::referenceDisplayName) ?: candidate.token ?: ""
        val updated = replaceComposerEditor(editor, trigger, token) ?: return@select
        if (candidate.reference != null) {
            val inserted = insertVerifiedReference(editor.text, trigger.draft, trigger.range.start,
                trigger.range.end, candidate.reference, editorReferences) ?: return@select
            if (!onReference(candidate.reference, trigger.draft, trigger.range.start, trigger.range.end)) return@select
            // Parent accepted the atomic text/reference mutation; do not enqueue a competing text-only write.
            editor = updated
            editorReferences = inserted.spans
            savedStart = updated.selection.start
            savedEnd = updated.selection.end
        } else if (candidate.action == null && candidate.token != null) {
            // A note of the reader's, or a command of the agent's: its words go into the message and nothing is run.
            updateEditor(updated)
        } else {
            val action = candidate.action ?: return@select
            updateEditor(updated)
            onSelectAction(action)
        }
        dismissedTrigger = composerTrigger(updated.text, updated.selection.start, updated.selection.end)
    }
    val motion = pocketMotionMillis(1) != 0
    // Insets surround the floating surfaces; there is no painted keyboard/navigation mask.
    BoxWithConstraints(Modifier.fillMaxWidth().testTag("composer")
        .then(if (expanded || addMenu) Modifier.clearAndSetSemantics {} else Modifier).imePadding().navigationBarsPadding()
        .padding(horizontal = 16.dp, vertical = 8.dp), contentAlignment = Alignment.BottomCenter) {
        val suggestionLimit = minOf(320.dp, maxHeight * .55f, (maxHeight - 220.dp).coerceAtLeast(0.dp))
        val showSuggestions = activeTrigger != null && suggestions != null && suggestionLimit >= 96.dp
        val editorLimit = (maxHeight - 172.dp - if (showSuggestions) suggestionLimit else 0.dp).coerceIn(48.dp, 176.dp)
        val showSteerLabel = maxWidth >= 320.dp
        // Folded to its small form while history is read, and opened out again: one spring carries the width, and
        // where it passes either end the bar stretches or tucks in a little instead of being cut off at its limit.
        val fold = animateFloatAsState(if (compact) 1f else 0f,
            if (motion && !stableLayout) PocketMotion.fold() else snap(), label = "composer-fold")
        val openWidth = composerWidthDp(maxWidth.value, false)
        val foldedWidth = composerWidthDp(maxWidth.value, true)
        val composerWidth = (openWidth + (foldedWidth - openWidth) * fold.value.coerceIn(0f, 1f)).dp
        Column(Modifier.width(composerWidth).graphicsLayer {
            val past = fold.value
            val stretch = if (past < 0f) -past * .45f else if (past > 1f) -(past - 1f) * .45f else 0f
            scaleX = 1f + stretch; scaleY = 1f - stretch * .35f
            transformOrigin = androidx.compose.ui.graphics.TransformOrigin(.5f, 1f)
        }) {
            if (showSuggestions) ComposerSuggestions(activeTrigger!!, suggestions!!, suggestionLimit,
                onSelect = selectSuggestion, onDismiss = { dismissedTrigger = activeTrigger },
                modifier = Modifier.padding(bottom = 6.dp))
            val modelDescription = stringResource(R.string.v02_model_selected, model)
            // The model capsule belongs to this composer and disappears with its compact layout.
            val showModel = !compact
            AnimatedVisibility(showModel, modifier = Modifier.align(Alignment.End),
                enter = fadeIn(tween(pocketMotionMillis(110))) + androidx.compose.animation.slideInVertically(
                    if (motion) PocketMotion.fold() else snap()) { it / 2 } +
                    expandVertically(if (motion) PocketMotion.resize() else snap(), expandFrom = Alignment.Bottom),
                exit = fadeOut(tween(pocketMotionMillis(90))) + androidx.compose.animation.slideOutVertically(
                    if (motion) PocketMotion.page() else snap()) { it / 2 } +
                    shrinkVertically(if (motion) PocketMotion.page() else snap(), shrinkTowards = Alignment.Bottom)) {
                Box(Modifier.padding(end = 4.dp, bottom = 6.dp).onGloballyPositioned { reportAnchor(it.boundsInRoot()) }) {
                    ComposerModelChip(model, detail, menuExpanded, modelChevron, modelDescription, persistent = persistent, onClick = onModels)
                }
            }
            PocketGlassSurface(modifier = Modifier.fillMaxWidth().testTag("composer-surface")
                .semantics { stateDescription = tr(if (compact) "紧凑" else "多行") }
                .onGloballyPositioned { if (!showModel) reportAnchor(it.boundsInRoot()) }, shape = RoundedCornerShape(28.dp), dense = true) {
                // Fixed composition slots retain the editor's focus, cursor and IME composition as the layout changes.
                Layout(modifier = Modifier.fillMaxWidth().then(if(stableLayout) Modifier else Modifier.animateContentSize(
                    if (motion) PocketMotion.fold() else snap())), content = {
                    Box(Modifier.size(48.dp).onGloballyPositioned { addAnchor = it.boundsInRoot() }, contentAlignment = Alignment.Center) {
                        PIconButton(PocketIcons.Add, stringResource(R.string.v02_references), { addMenu = true },
                            glyph = { PToggleGlyph(MotionGlyphs.PlusClose, addMenu) })
                        if (attachmentCount > 0) PText(attachmentCount.toString(), Modifier.align(Alignment.TopEnd)
                            .clip(PocketCapsule).background(Pocket.colors.fillStrongest)
                            .padding(horizontal = 4.dp).testTag("composer-attachment-count")
                            .semantics { contentDescription = tr("$attachmentCount 个附件") },
                            style = Pocket.type.caption, color = Pocket.colors.ink)
                    }
                    Box(Modifier.fillMaxWidth().heightIn(max = if (compact) 44.dp else editorLimit)) {
                        // Stable CoreTextField slot and ONE scroller; preview never changes editor line policy.
                        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState(), enabled = !compact)
                            .graphicsLayer { alpha = if (compact) 0f else 1f }
                            .then(if (compact) Modifier.clearAndSetSemantics {} else Modifier)
                            .padding(horizontal = 18.dp).padding(top = 6.dp, bottom = 2.dp)) {
                            if (!compact) attachments()
                            ReferenceEditor(editor, { value ->
                                if (editorMounted && !compact && !expanded && inputActive() && (focused || value.text != editor.text)) updateInlineEditor(value)
                            }, editorReferences,
                                Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(vertical = 5.dp)
                                    .pocketSendSource(LocalPSendFlight.current)
                                    .focusRequester(inlineFocus)
                                    .focusProperties { canFocus = !compact && !expanded && !metadataHistoryFocusBlocked }
                                    .onFocusChanged {
                                        val lostFocus = focused && !it.isFocused
                                        focused = it.isFocused
                                        if (lostFocus) editor = editor.copy(selection = TextRange(savedStart, savedEnd), composition = null)
                                    }.testTag("composer-input"), readOnly = expanded || compact,
                                decorationBox = { inner ->
                                    Box {
                                        if (editor.text.isEmpty()) PText(hint, style = Pocket.type.body, color = Pocket.colors.inkMuted)
                                        inner()
                                    }
                                }, onMetadataOpenChange = reportReferenceMetadata)
                        }
                        if (compact) Box(Modifier.fillMaxWidth().heightIn(min = 44.dp).padding(horizontal = 2.dp)
                            .testTag("composer-history-preview").clickable {
                                if (editorMounted && inputActive()) { metadataHistoryFocusBlocked = false; restoreInlineFocus = true }
                            }, contentAlignment = Alignment.CenterStart) {
                            ReferenceText(editor.text.replace('\n', ' ').ifEmpty { hint }, editorReferences,
                                maxLines = 1,
                                color = if (text.isEmpty()) Pocket.colors.inkMuted else Pocket.colors.ink)
                        }
                    }
                    Row(Modifier.fillMaxWidth().heightIn(min = if (compact) 48.dp else 56.dp)
                        .testTag("composer-actions"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                        if (!compact) {
                            // The room left of the actions is the mode's: it gives way, with an ellipsis, to what a running turn adds.
                            if (agentMode != null) Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                                ComposerModePill(agentMode, permissionsExpanded, Modifier.onGloballyPositioned {
                                    if (!permissionsExpanded) onPermissionAnchor(it.boundsInRoot())
                                }, onPermissions)
                            } else {
                                if (offers.permissions) Box(Modifier.onGloballyPositioned { if (!permissionsExpanded) onPermissionAnchor(it.boundsInRoot()) }) {
                                    ActionIcon(PocketIcons.ShieldCheck, "会话权限") { onPermissions() }
                                }
                                Spacer(Modifier.weight(1f))
                            }
                        }
                        AnimatedVisibility(running && !compact && (offers.steer || offers.queue), enter = fadeIn(tween(pocketMotionMillis(150))) + androidx.compose.animation.scaleIn(pocketPressSpring(), initialScale = .7f),
                            exit = fadeOut(tween(pocketMotionMillis(100))) + androidx.compose.animation.scaleOut(targetScale = .7f)) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                                val steerLabel = stringResource(R.string.v02_steer)
                                if (offers.steer) ComposerPill(steerLabel, PocketIcons.SubdirectoryArrowRight, availability.steer, showSteerLabel,
                                    Modifier.testTag("composer-steer").semantics { contentDescription = tr(steerLabel) }, onSteer)
                                if (offers.queue) ComposerStopButton(availability.stop, { turnGlyph.value }, stop)
                            }
                        }
                        // Where nothing can be queued behind a running turn, the one thing to do with it is to stop it.
                        if (running && (compact || !offers.queue)) ComposerStopButton(availability.stop, { turnGlyph.value }, stop)
                        else ComposerSendButton(running, availability.send, { turnGlyph.value }, send)
                    }
                }) { slots, constraints ->
                    val width = constraints.maxWidth
                    val buttonWidth = 48.dp.roundToPx()
                    val gap = 6.dp.roundToPx()
                    val add = slots[0].measure(Constraints.fixed(buttonWidth, buttonWidth))
                    val actions = slots[2].measure(Constraints.fixedWidth(
                        if (compact) buttonWidth else (width - buttonWidth - gap * 2).coerceAtLeast(0)))
                    val inputWidth = if (compact) (width - buttonWidth * 2 - gap * 2).coerceAtLeast(0) else width
                    val input = slots[1].measure(Constraints(minWidth = inputWidth, maxWidth = inputWidth,
                        maxHeight = if (compact) 56.dp.roundToPx() else editorLimit.roundToPx()))
                    val height = if (compact) 56.dp.roundToPx() else input.height + maxOf(add.height, actions.height)
                    layout(width, height) {
                        if (compact) {
                            add.placeRelative(gap, (height - add.height) / 2)
                            input.placeRelative(buttonWidth + gap, (height - input.height) / 2)
                            actions.placeRelative(width - buttonWidth - gap, (height - actions.height) / 2)
                        } else {
                            input.placeRelative(0, 0)
                            add.placeRelative(gap, input.height + (actions.height - add.height) / 2)
                            actions.placeRelative(buttonWidth + gap, input.height)
                        }
                    }
                }
            }
            // Under another agent's composer the line is said only where there is something to be warned of.
            val footnote = if (agentMode != null) agentMode.warning else permissionLabel.takeIf { offers.permissions }
            AnimatedVisibility(!compact && footnote != null, modifier = Modifier.align(Alignment.CenterHorizontally),
                enter = fadeIn(tween(pocketMotionMillis(110))) + expandVertically(if (motion) PocketMotion.resize() else snap()),
                exit = fadeOut(tween(pocketMotionMillis(90))) + shrinkVertically(if (motion) PocketMotion.page() else snap())) {
                val caution = agentMode?.warning != null
                val ink = if (caution) Pocket.colors.warning else Pocket.colors.inkMuted
                Row(Modifier.padding(top = 8.dp).testTag("composer-footnote"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    PIcon(if (caution) PocketIcons.ErrorOutline else PocketIcons.Lock, null, Modifier.size(12.dp), tint = ink)
                    PText(footnote.orEmpty(), style = Pocket.type.caption, color = ink)
                }
            }
        }
    }
    val closeEditor: () -> Unit = { expanded = false; restoreInlineFocus = true }
    if (expanded) PocketScreen("编辑消息", closeEditor, "草稿会保留，关闭后可继续编辑") {
        val editorFocus = remember { FocusRequester() }
        val expandedInputActive = LocalPocketInputActive.current
        val canFocusEditor = expandedInputActive() && !addMenu
        LaunchedEffect(canFocusEditor) { if (canFocusEditor) editorFocus.requestFocus() }
        Column(Modifier.fillMaxWidth().heightIn(max = 600.dp).padding(horizontal = 18.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
                attachments()
                ReferenceEditor(editor, { value ->
                    if (expanded && !addMenu && expandedInputActive()) updateEditor(value)
                }, editorReferences,
                    Modifier.fillMaxWidth().heightIn(min = 80.dp).focusRequester(editorFocus).testTag("composer-expanded-input"),
                    minLines = 6, onMetadataOpenChange = reportReferenceMetadata)
            }
            FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Box(Modifier.onGloballyPositioned { addAnchor = it.boundsInRoot() }) {
                    ActionIcon(PocketIcons.Add, stringResource(R.string.v02_references), availability.attach) { addMenu = true }
                }
                ActionIcon(PocketIcons.CloseFullscreen, stringResource(R.string.v02_collapse_composer), onClick = closeEditor)
                if (running) {
                    if (offers.steer) PocketTextButton(onSteer, enabled = availability.steer, modifier = Modifier.testTag("composer-steer")) { PText(stringResource(R.string.v02_steer)) }
                    ActionIcon(PocketIcons.StopCircle, stringResource(R.string.stop_turn), availability.stop, stop)
                }
                if (!running || offers.queue) ComposerSendButton(running, availability.send, { turnGlyph.value }, send)
            }
        }
    }
    if (addMenu) PocketAnchoredMenu("添加到消息", { addMenu = false }, addAnchor, widthDp = 248f, alignStart = true) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState())) {
        PocketMenuItem(stringResource(R.string.v02_attach), PocketIcons.Image, { addMenu = false; onAttach() }, enabled = availability.attach)
        if (offers.references) PocketMenuItem(stringResource(R.string.v02_references), PocketIcons.AlternateEmail, { addMenu = false; onReferences() },
            enabled = referencesEnabled, hint = if (referencesEnabled) null else "连接支持引用的 Codex 后可用")
        PocketMenuItem(stringResource(R.string.v02_expand_composer), PocketIcons.OpenInFull, { addMenu = false; expanded = true })
        }
    }
}

/**
 * Model capsule at the input's top-right: model, effort in gray, chevron. Fills a shade darker on press or while open.
 * A preview's look names its model with the same capsule ([tag] tells the two apart).
 */
@Composable
internal fun ComposerModelChip(model: String, detail: String, open: Boolean, chevron: Float, description: String, tag: String = "composer-model",
    persistent: Boolean = false, onClick: () -> Unit) {
    val c = Pocket.colors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) .95f else 1f, pocketPressSpring(), label = "model-chip-press")
    // Opaque: the capsule now floats over the transcript, outside the glass box.
    val fill by animateColorAsState(if (pressed || open) c.fillStrongest else c.fillStrong,
        tween(pocketMotionMillis(140)), label = "model-chip-fill")
    Row(Modifier.widthIn(max = 240.dp).heightIn(min = 40.dp)
        .clickable(interactionSource = interaction, indication = null, role = Role.Button, onClick = onClick)
        .testTag(tag).semantics { contentDescription = tr(description); stateDescription = tr(if (open) "已展开" else "已收起") },
        verticalAlignment = Alignment.CenterVertically) {
        Row(Modifier.height(34.dp).graphicsLayer { scaleX = scale; scaleY = scale }.clip(PocketCapsule).background(fill)
            .padding(start = 13.dp, end = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            PIcon(PocketIcons.Sparkle, null, Modifier.size(13.dp), tint = c.inkMuted)
            PText(model, Modifier.weight(1f, fill = false), maxLines = 1, overflow = TextOverflow.Ellipsis, style = Pocket.type.label, color = c.ink)
            if (detail.isNotBlank()) androidx.compose.animation.AnimatedContent(detail, transitionSpec = {
                fadeIn(tween(pocketMotionMillis(140))) togetherWith fadeOut(tween(pocketMotionMillis(90)))
            }, label = "model-chip-detail") { value -> PText(value, maxLines = 1, style = Pocket.type.label, color = if (persistent) c.persistentInk else c.inkMuted) }
            PIcon(PocketIcons.KeyboardArrowDown, null, Modifier.size(14.dp).graphicsLayer { rotationZ = chevron }, tint = c.inkMuted)
        }
    }
}

/**
 * Another agent's mode, where Codex's permissions stand: the capsule of "引导", saying the mode in force, so that how
 * far the agent goes before it asks is read off the composer. In a mode that never asks it takes the caution colour.
 */
@Composable
private fun ComposerModePill(mode: ComposerAgentMode, open: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val caution = mode.warning != null
    val scale by animateFloatAsState(if (pressed) .94f else 1f, pocketPressSpring(), label = "composer-mode")
    val fill by animateColorAsState(when { caution -> c.warningSoft; pressed || open -> c.fillStrongest; else -> c.fillStrong.copy(alpha = .75f) },
        PocketMotion.color<Color>().orSnap(motion), label = "composer-mode-fill")
    val ink by animateColorAsState(if (caution) c.warning else c.ink, PocketMotion.color<Color>().orSnap(motion), label = "composer-mode-ink")
    val taps = rememberPTaps()
    // A mode's name is its agent's and is shown as given; only "no mode yet" is the app's word.
    val said = mode.name ?: tr("模式")
    Box(modifier.heightIn(min = 44.dp).clickable(interactionSource = interaction, indication = null, role = Role.Button, onClick = taps.then(onClick))
        .testTag("composer-agent-mode").semantics {
            contentDescription = tr("模式") + trMark("：") + said
            stateDescription = tr(when { mode.pending -> "正在切换模式"; caution -> "不会请你确认"; open -> "已展开"; else -> "已收起" })
        }, contentAlignment = Alignment.CenterStart) {
        Row(Modifier.height(34.dp).graphicsLayer { scaleX = scale; scaleY = scale }.clip(PocketCapsule).background(fill)
            .padding(start = 10.dp, end = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            // The icon says what kind of mode is in force, and gives way to the next one as the mode changes.
            if (mode.pending) PSpinner(Modifier.size(14.dp), 2.dp, ink)
            else PSwap(mode.icon, Modifier.size(16.dp), blur = 0.dp, scale = .6f, label = "composer-mode-icon") { PTapIcon(it, taps.count, Modifier.size(16.dp), tint = ink) }
            PText(said, Modifier.weight(1f, fill = false), maxLines = 1, overflow = TextOverflow.Ellipsis, style = Pocket.type.label, color = ink, translate = false)
        }
    }
}

/** Steer while a turn runs: a small outlined capsule, icon-only on narrow screens. */
@Composable
private fun ComposerPill(label: String, icon: androidx.compose.ui.graphics.vector.ImageVector, enabled: Boolean, showLabel: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val c = Pocket.colors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) .94f else 1f, pocketPressSpring(), label = "composer-pill")
    val fill by animateColorAsState(if (pressed) c.fillStrongest else c.fillStrong.copy(alpha = .75f), tween(pocketMotionMillis(120)), label = "composer-pill-fill")
    val tint = if (enabled) c.ink else c.inkMuted.copy(alpha = .55f)
    val taps = rememberPTaps()
    Box(modifier.heightIn(min = 44.dp).clickable(interactionSource = interaction, indication = null, enabled = enabled, role = Role.Button, onClick = taps.then(onClick)),
        contentAlignment = Alignment.Center) {
        Row(Modifier.height(34.dp).graphicsLayer { scaleX = scale; scaleY = scale }.clip(PocketCapsule).background(fill)
            .padding(horizontal = if (showLabel) 12.dp else 9.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            PTapIcon(icon, taps.count, Modifier.size(16.dp), tint = tint)
            if (showLabel) PText(label, maxLines = 1, style = Pocket.type.label, color = tint)
        }
    }
}

/**
 * Stop: a dark disc with a white square, the way Codex shows a running turn. [morph] is 1 while the
 * turn runs; as it gets there the send arrow leaves and the square turns in.
 */
@Composable
private fun ComposerStopButton(enabled: Boolean, morph: () -> Float, onStop: () -> Unit) {
    val c = Pocket.colors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) .9f else 1f, pocketPressSpring(), label = "composer-stop")
    val label = stringResource(R.string.stop_turn)
    Box(Modifier.size(44.dp).clickable(interactionSource = interaction, indication = null, enabled = enabled, role = Role.Button, onClick = onStop)
        .semantics { contentDescription = tr(label) }, contentAlignment = Alignment.Center) {
        Box(Modifier.size(34.dp).graphicsLayer { scaleX = scale; scaleY = scale }
            .background(if (enabled) c.ink else c.fillStrong, CircleShape), contentAlignment = Alignment.Center) {
            // The glyph's square is 10 of 24 grid units: 26.4dp draws it at the 11dp it has always been.
            MotionIcon(MotionGlyphs.SendStop, morph, Modifier.size(26.4.dp), if (enabled) c.surface else c.inkMuted)
        }
    }
}

@Composable
private fun ComposerSendButton(running: Boolean, enabled: Boolean, morph: () -> Float, onSend: () -> Unit) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val focused by interaction.collectIsFocusedAsState()
    val press by animateFloatAsState(if (pressed) 1f else 0f, pocketPressSpring(), label = "send-press")
    val color by androidx.compose.animation.animateColorAsState(if (enabled) Pocket.colors.solid else Pocket.colors.fillStrong,
        tween(pocketMotionMillis(180)), label = "send-ready")
    // When a draft becomes sendable the button "pops" on an underdamped spring, then settles.
    val ready by animateFloatAsState(if (enabled) 1f else .88f,
        if (pocketMotionMillis(1) == 0) androidx.compose.animation.core.snap() else androidx.compose.animation.core.spring(dampingRatio = .45f, stiffness = 700f), label = "send-pop")
    // Launch: the arrow flies up and out, then a fresh one springs in from below (iMessage-like).
    val launch = remember { androidx.compose.animation.core.Animatable(0f) }
    val scope = rememberCoroutineScope()
    Box(Modifier.size(48.dp).graphicsLayer { scaleX = ready - press * .06f; scaleY = ready - press * .06f }
        .clip(CircleShape)
        .clickable(interactionSource = interaction, indication = null, enabled = enabled, role = Role.Button, onClick = {
            onSend()
            if (pocketMotionMillis(1) != 0) scope.launch {
                launch.snapTo(0f)
                launch.animateTo(1f, tween(160, easing = androidx.compose.animation.core.FastOutLinearInEasing))
                launch.snapTo(-1f)
                launch.animateTo(0f, androidx.compose.animation.core.spring(dampingRatio = .6f, stiffness = 600f))
            }
        })
        .testTag("composer-send"), contentAlignment = Alignment.Center) {
        Box(Modifier.size(42.dp).background(color, RoundedCornerShape(21.dp))
            .border(if (focused) 2.dp else 0.dp, if (focused) Pocket.colors.accent else Color.Transparent, RoundedCornerShape(21.dp)), contentAlignment = Alignment.Center) {
            androidx.compose.animation.Crossfade(running, animationSpec = tween(pocketMotionMillis(120)), label = "send-queue-morph") { queue ->
                val glyph = Modifier.size(21.dp).graphicsLayer {
                    val l = launch.value
                    translationY = -press * 3.dp.toPx() - l * 22.dp.toPx()
                    alpha = 1f - kotlin.math.abs(l)
                }
                val tint = if (enabled) Pocket.colors.onSolid else Pocket.colors.inkMuted
                if (queue) PIcon(PocketIcons.PlaylistAdd, stringResource(R.string.v02_queue), glyph, tint = tint)
                // Returning from a turn the square becomes the arrow; leaving for one the arrow simply fades.
                else MotionIcon(MotionGlyphs.SendStop, { if (running) 0f else morph() }, glyph, tint, stringResource(R.string.send_message))
            }
        }
    }
}

/** "↳ 引导": text-only, darkens on press, as in Codex's queue row. */
@Composable
private fun QueueSteer(enabled: Boolean, onClick: () -> Unit) {
    val c = Pocket.colors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val tint by animateColorAsState(when { !enabled -> c.inkMuted.copy(alpha = .45f); pressed -> c.ink; else -> c.inkMuted },
        tween(pocketMotionMillis(120)), label = "queue-steer")
    Row(Modifier.heightIn(min = 44.dp).clip(PocketCapsule)
        .clickable(interactionSource = interaction, indication = null, enabled = enabled, role = Role.Button, onClick = onClick)
        .padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        PIcon(PocketIcons.SubdirectoryArrowRight, null, Modifier.size(14.dp), tint = tint)
        PText("引导", style = Pocket.type.label, color = tint, maxLines = 1)
    }
}

@Composable
private fun QueueIcon(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, enabled: Boolean, onClick: () -> Unit) {
    val c = Pocket.colors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val tint by animateColorAsState(when { !enabled -> c.inkMuted.copy(alpha = .45f); pressed -> c.ink; else -> c.inkMuted },
        tween(pocketMotionMillis(120)), label = "queue-icon")
    val taps = rememberPTaps()
    Box(Modifier.size(40.dp, 44.dp).clickable(interactionSource = interaction, indication = null, enabled = enabled, role = Role.Button, onClick = taps.then(onClick))
        .semantics { contentDescription = tr(label) }, contentAlignment = Alignment.Center) {
        PTapIcon(icon, taps.count, Modifier.size(17.dp), tint = tint)
    }
}

internal fun queueText(entry: JsonObject) = entry.array("input").mapNotNull { it.asObject().takeIf { part -> part.string("type") == "text" }?.string("text") }.joinToString("\n")
internal fun queueMoveBefore(ids: List<String>, index: Int, direction: Int): String? = when {
    direction < 0 -> ids.getOrNull(index - 1)
    else -> ids.getOrNull(index + 2)
}

/** Rows shown before the queue folds the rest behind "还有 N 条". */
internal const val QUEUE_VISIBLE = 2

/**
 * Queued messages as inline rows above the input, the way Codex desktop lists them, sized for a thumb:
 * one line of text, "引导" (steer it into the running turn now), delete, and "…" for edit and reorder.
 * No separate screen. Long queues fold after [QUEUE_VISIBLE] rows.
 */
@Composable
internal fun NativeQueue(s: PocketState, onEdit: (String, String) -> Unit, onDelete: (String) -> Unit, onMove: (String, String?) -> Unit,
    onSteer: ((String) -> Unit)? = null, modifier: Modifier = Modifier) {
    var expanded by rememberSaveable { mutableStateOf(false) }
    var editing by remember { mutableStateOf<JsonObject?>(null) }
    var menuFor by remember { mutableStateOf<String?>(null) }
    val anchors = remember { mutableStateMapOf<String, Rect>() }
    val entries = s.nativeQueue.filter { it.string("id").isNotBlank() }.distinctBy { it.string("id") }
    if (entries.isEmpty()) return
    val ids = entries.map { it.string("id") }
    val enabled = s.online && s.accessAllowsSending() && !s.busy && !s.sendBusy && !s.uncertainSend && s.selected?.conflict == false && s.selected?.archived == false
    val canSteer = onSteer != null && enabled && s.timeline.activeTurn != null && s.supports("turn/steer")
    val c = Pocket.colors
    val shown = if (expanded || entries.size <= QUEUE_VISIBLE + 1) entries else entries.take(QUEUE_VISIBLE)
    PocketGlassSurface(modifier = modifier.fillMaxWidth().testTag("native-queue"), shape = RoundedCornerShape(20.dp), dense = true) {
        Column(Modifier.animateContentSize(androidx.compose.animation.core.spring(dampingRatio = .9f, stiffness = 520f)).padding(vertical = 2.dp)) {
            shown.forEachIndexed { index, entry -> key(entry.string("id")) {
                val id = entry.string("id")
                if (index > 0) PDivider(Modifier.padding(start = 40.dp, end = 12.dp), thickness = .5.dp, color = c.line.copy(alpha = .5f))
                Row(Modifier.fillMaxWidth().heightIn(min = 44.dp).padding(start = 14.dp, end = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                    PIcon(PocketIcons.PlaylistPlay, null, Modifier.size(15.dp), tint = c.inkMuted)
                    Spacer(Modifier.width(10.dp))
                    PText(queueText(entry).ifBlank { stringResource(R.string.delivery_queue_attachment) }, Modifier.weight(1f),
                        style = Pocket.type.body, color = c.ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (onSteer != null) QueueSteer(canSteer) { onSteer(id) }
                    QueueIcon(PocketIcons.DeleteOutline, stringResource(R.string.v02_queue_delete), enabled && s.supports("thread/queue/delete")) { onDelete(id) }
                    Box(Modifier.onGloballyPositioned { anchors[id] = it.boundsInRoot() }) {
                        QueueIcon(PocketIcons.MoreHoriz, "更多操作", enabled) { menuFor = id }
                    }
                }
            } }
            if (entries.size > shown.size || (expanded && entries.size > QUEUE_VISIBLE + 1)) {
                PDivider(Modifier.padding(start = 40.dp, end = 12.dp), thickness = .5.dp, color = c.line.copy(alpha = .5f))
                Row(Modifier.fillMaxWidth().heightIn(min = 36.dp).clickable(role = Role.Button) { expanded = !expanded }.padding(start = 40.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    PText(if (expanded) "收起" else "还有 ${entries.size - shown.size} 条", style = Pocket.type.labelSmall, color = c.inkMuted)
                }
            }
        }
    }
    val menuIndex = menuFor?.let(ids::indexOf) ?: -1
    entries.getOrNull(menuIndex)?.let { entry ->
        val id = ids[menuIndex]
        val index = menuIndex
        PocketAnchoredMenu("队列消息", { menuFor = null }, anchors[id], widthDp = 200f) {
            PocketMenuItem(stringResource(R.string.v02_queue_edit), PocketIcons.Edit, { menuFor = null; editing = entry }, enabled = enabled && s.supports("thread/queue/update"))
            PocketMenuItem(stringResource(R.string.v02_queue_up), PocketIcons.ArrowUpward, { menuFor = null; onMove(id, queueMoveBefore(ids, index, -1)) },
                enabled = enabled && index > 0 && s.supports("thread/queue/reorder"))
            PocketMenuItem(stringResource(R.string.v02_queue_down), PocketIcons.ArrowDownward, { menuFor = null; onMove(id, queueMoveBefore(ids, index, 1)) },
                enabled = enabled && index < ids.lastIndex && s.supports("thread/queue/reorder"))
        }
    }
    editing?.let { entry ->
        var text by remember(entry) { mutableStateOf(queueText(entry)) }
        PocketDialog(onDismissRequest = { editing = null }, title = { PText(stringResource(R.string.v02_queue_edit)) }, text = { PocketTextField(text, { text = it }, Modifier.fillMaxWidth(), minLines = 3, maxLines = 8) },
            confirmButton = { PocketButton(stringResource(R.string.save), enabled = enabled && text.isNotBlank() && entries.any { it.string("id") == entry.string("id") }, onClick = { onEdit(entry.string("id"), text); editing = null }) },
            dismissButton = { PocketButton(stringResource(R.string.cancel), onClick = { editing = null }, secondary = true) })
    }
}
