package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.connectionLabelIsSettled

/** Supplied by the transcript owner; the header keeps the same bounds while data refreshes. */
internal val LocalConversationSyncLabel = staticCompositionLocalOf<String?> { null }
/** True while the state named by [LocalConversationSyncLabel] is shown as a moving mark only, without its words. */
internal val LocalConversationSyncQuiet = staticCompositionLocalOf { false }

/** How long a passing state may go on before the conversation mentions it, and how. */
internal object ConnectionCalm {
    /** A step that ends sooner than this is never mentioned. */
    const val HoldMillis = 1_200L
    /** Work going on behind what the reader already has is named only when it has taken this long. */
    const val SpokenMillis = 10_000L
    /** Automatic reconnection goes on this long, after the grace, before a notice offers to retry by hand. */
    const val OfflineNoticeMillis = 20_000L
}

internal data class CalmSyncLabel(val text: String, val quiet: Boolean)

/**
 * What the header says of [label]. [stage] is 0 until the state has lasted [ConnectionCalm.HoldMillis], 1 after that
 * and 2 after [ConnectionCalm.SpokenMillis]. Progress is a moving mark without words until it has lasted long enough
 * to be worth naming, whether it runs behind rows that are already on screen or behind the picture of a conversation
 * being read; a state that has stopped is named at stage 1.
 */
internal fun calmSyncLabel(label: String?, stage: Int): CalmSyncLabel? = when {
    label == null || stage <= 0 -> null
    connectionLabelIsSettled(label) -> CalmSyncLabel(label, quiet = false)
    else -> CalmSyncLabel(label, quiet = stage < 2)
}

/** The clock restarts only when there is nothing to say: one step handing over to the next does not start it again. */
@Composable
internal fun rememberCalmSyncLabel(label: String?): CalmSyncLabel? {
    val present = label != null
    var stage by remember(present) { mutableIntStateOf(0) }
    LaunchedEffect(present) {
        if (!present) return@LaunchedEffect
        pocketPause(ConnectionCalm.HoldMillis); stage = 1
        pocketPause(ConnectionCalm.SpokenMillis - ConnectionCalm.HoldMillis); stage = 2
    }
    return calmSyncLabel(label, stage)
}

/** True once [condition] has held without a break for [millis]; false again the moment it stops holding. */
@Composable
internal fun rememberLingering(condition: Boolean, millis: Long): Boolean {
    var lingering by remember(condition) { mutableStateOf(false) }
    LaunchedEffect(condition) { if (condition) { pocketPause(millis); lingering = true } }
    return condition && lingering
}

@Composable
internal fun ConversationSyncStatus(label: String, compact: Boolean = false) {
    val progressing = !connectionLabelIsSettled(label)
    Row(Modifier.testTag("conversation-sync").semantics(mergeDescendants = true) {
        liveRegion = LiveRegionMode.Polite
        if (progressing) progressBarRangeInfo = ProgressBarRangeInfo.Indeterminate
        if (compact) contentDescription = tr(label)
    }, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        ActivityMotionIcon(ActivityMotion.Connection, progressing, Modifier.size(13.dp))
        if (!compact) PText(label, style = Pocket.type.labelSmall,
            color = Pocket.colors.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}
