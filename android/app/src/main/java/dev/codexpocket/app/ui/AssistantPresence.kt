package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*

internal enum class AssistantMood { Ready, Working, Asking, Arriving, Away, Paused, Blocked }

/**
 * How the assistant is, in the words it would use for itself. [line] sits beside its name and is null when there is
 * nothing worth saying; [note] is the one sentence above the composer, kept for what changes what sending will do.
 */
internal data class AssistantPresence(val mood: AssistantMood, val line: String? = null, val note: String? = null) {
    val description get() = line ?: if (mood == AssistantMood.Arriving) "正在准备" else "随时可以吩咐"
}

internal object AssistantCalm {
    /** Getting ready, reconnecting and catching up go unmentioned for this long: most of the time they are over sooner. */
    const val ArrivingMillis = 6_000L
    /** Past this the wait is no longer passed over: the computer's assistant is not answering, and that is said as it is. */
    const val StalledMillis = 30_000L
    /** An empty conversation is greeted once it is known to be empty, or after this long without an answer. */
    const val GreetingMillis = 1_200L
    /** A message just sent is taken as being attended to for this long, before the computer has said so itself. */
    const val ReplyWaitMillis = 45_000L
}

/** A message that describes something the app is already putting right by itself. */
internal fun assistantPassing(message: String?) = message != null &&
    (connectionFailureMessage(message) || message == ASSISTANT_STALE_READ || message == "连接电脑后可继续使用助理")

/**
 * [connecting] is the grace in which a lost connection is still expected back; [lingering] says the passing state has
 * lasted [AssistantCalm.ArrivingMillis] and [stalled] that it has lasted [AssistantCalm.StalledMillis]. The steps the
 * computer goes through to get ready are never named: the composer stays open through all of them and what is sent
 * waits its turn. A wait that does not end is not dressed up as one that will: it is said plainly, with what it means
 * for a message written now.
 */
internal fun assistantPresence(state: AssistantUiState, connected: Boolean, connecting: Boolean, lingering: Boolean,
    stalled: Boolean = false): AssistantPresence {
    val snapshot = state.snapshot
    val pending = if (snapshot?.prepared == true) snapshot.attention().pending else 0
    val working = snapshot != null && (snapshot.dispatchInFlight || state.streamingCoordinatorOpId != null ||
        snapshot.operations.any { it.phase == AssistantOperationPhase.Running && !it.suspended })
    return when {
        snapshot?.paused == true -> AssistantPresence(AssistantMood.Paused, "已暂停", "助理已暂停，可在助理设置里恢复")
        !connected && !connecting -> AssistantPresence(AssistantMood.Away, "暂时联系不上电脑", "消息先留在手机上，连上电脑后自动送达")
        !connected -> AssistantPresence(AssistantMood.Arriving, "正在连接".takeIf { lingering })
        state.preparationFailure != null -> AssistantPresence(AssistantMood.Blocked, "需要你看一下")
        pending > 0 -> AssistantPresence(AssistantMood.Asking, "$pending 项等你确认")
        // Its words are arriving right now: a read that is late or being repeated beside them does not make it absent.
        state.streamingCoordinatorOpId != null && snapshot?.prepared == true -> AssistantPresence(AssistantMood.Working, "正在处理")
        state.loading || snapshot?.enabled == null || !snapshot.prepared || snapshot.messageWaiting != null ||
            snapshot.fresh == false || state.readError != null ->
            if (stalled) AssistantPresence(AssistantMood.Arriving, "电脑上的助理暂时没有响应", "消息先留在手机上，助理恢复后自动送达")
            else AssistantPresence(AssistantMood.Arriving, "稍等一下".takeIf { lingering })
        working -> AssistantPresence(AssistantMood.Working, "正在处理")
        else -> AssistantPresence(AssistantMood.Ready)
    }
}

@Composable
internal fun rememberAssistantPresence(state: AssistantUiState, connected: Boolean): AssistantPresence {
    val connecting = LocalConnectionLoading.current
    val passing = assistantPresence(state, connected, connecting, lingering = false).mood == AssistantMood.Arriving
    return assistantPresence(state, connected, connecting, rememberLingering(passing, AssistantCalm.ArrivingMillis),
        rememberLingering(passing && connected, AssistantCalm.StalledMillis))
}

/** The assistant in its bar: its face, its name and, when there is something to say, how it is. */
@Composable
internal fun RowScope.AssistantIdentity(presence: AssistantPresence) {
    val c = Pocket.colors
    val mark = when (presence.mood) {
        AssistantMood.Ready, AssistantMood.Working -> c.positive
        AssistantMood.Asking, AssistantMood.Blocked -> c.warning
        AssistantMood.Arriving, AssistantMood.Away, AssistantMood.Paused -> c.inkFaint
    }
    // A passing state that has not lasted long enough to be mentioned does not change the mark either:
    // it keeps the colour of the last state that was worth showing, so it does not flicker grey between replies.
    var settled by remember { mutableStateOf(mark) }
    val passing = presence.mood == AssistantMood.Arriving && presence.line == null
    if (!passing) SideEffect { settled = mark }
    val shown = if (passing) settled else mark
    Box(Modifier.size(30.dp)) {
        AssistantAvatar(size = 30.dp, lively = presence.mood in setOf(AssistantMood.Ready, AssistantMood.Working, AssistantMood.Asking) || (passing && settled == c.positive))
        // The ring is the page colour, so the mark reads on the avatar's edge in either theme.
        Box(Modifier.align(Alignment.BottomEnd).offset(x = 2.dp, y = 2.dp).size(11.dp).background(c.bg, CircleShape).padding(2.dp)
            .background(shown, CircleShape).testTag("assistant-readiness")
            // Spoken only when the line beside the name says nothing: otherwise the same words would be read twice.
            .then(if (presence.line == null) Modifier.semantics { contentDescription = tr(presence.description) } else Modifier))
    }
    PocketDestinationTitle("口袋助理", Modifier.semantics { heading() })
    PSwapText(presence.line.orEmpty(), Modifier.weight(1f).testTag("assistant-presence"), style = Pocket.type.labelSmall, color = c.inkMuted)
    PIcon(PocketIcons.ExpandMore, null, Modifier.size(14.dp), c.inkFaint)
}
