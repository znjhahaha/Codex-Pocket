package dev.codexpocket.app.ui

import androidx.compose.runtime.*
import dev.codexpocket.app.ui.kit.rememberPocketMotion
import kotlin.math.exp
import kotlinx.coroutines.flow.first

/**
 * How much of a reply that is still being written is on screen. Text reaches a phone in bursts: a relay holds a few
 * frames back and then hands over a paragraph, and drawn as it lands the reply stands still and then jumps. Here what
 * has arrived is let out at a speed that follows how much is waiting, so a burst reads as writing and a steady
 * stream is shown as it comes. Nothing is held back for long: whatever waits is out within about [HORIZON] seconds.
 */
internal class StreamPace(shown: Int = 0) {
    private var shown = shown.toDouble()
    private var rate = 0.0

    val position: Int get() = shown.toInt()

    /** Starts over from [length] characters shown, for text that is not a continuation of what was there. */
    fun reset(length: Int) { shown = length.toDouble(); rate = 0.0 }

    /**
     * Moves on by [seconds] towards [target] characters and says how many are shown. [finishing] is a reply that
     * has ended: what is left is let out faster, since nothing more will come to join it.
     */
    fun advance(target: Int, seconds: Double, finishing: Boolean = false): Int {
        val waiting = target - shown
        if (waiting <= 0.0) { shown = target.toDouble(); rate = 0.0; return target }
        val step = seconds.coerceIn(0.0, MAX_STEP)
        val wanted = (waiting / if (finishing) FINISH_HORIZON else HORIZON).coerceAtLeast(FLOOR)
        // Speeds up at once when a burst lands, and eases off rather than stopping dead as it is used up.
        val ease = if (wanted > rate) RISE else FALL
        rate += (wanted - rate) * (1.0 - exp(-step / ease))
        shown = (shown + rate * step).coerceAtMost(target.toDouble())
        return position
    }

    companion object {
        /** Seconds in which whatever is waiting would be out at the present speed. */
        const val HORIZON = .32
        const val FINISH_HORIZON = .14
        /** Characters a second, however little is waiting. */
        const val FLOOR = 28.0
        private const val RISE = .05
        private const val FALL = .18
        /** A frame that came late does not let a second's worth out at once. */
        private const val MAX_STEP = .05
    }
}

/** The end of the shown part, never between the two halves of one character. */
internal fun streamCut(text: String, length: Int): Int {
    val cut = length.coerceIn(0, text.length)
    return if (cut in 1 until text.length && text[cut - 1].isHighSurrogate()) cut - 1 else cut
}

/**
 * [text] as it should be shown now. A reply that is complete when first seen, and one seen for the first time part
 * way through, are shown whole: only what arrives while it is on screen is paced. With motion off it is always whole.
 */
@Composable
internal fun rememberStreamedText(key: Any, text: String, streaming: Boolean): String {
    val motion = rememberPocketMotion()
    // A finished reply that was never seen being written has nothing to pace, and costs nothing here.
    var paced by remember(key) { mutableStateOf(streaming) }
    if (streaming && !paced) SideEffect { paced = true }
    if (!motion || !paced) return text
    val target by rememberUpdatedState(text)
    val live by rememberUpdatedState(streaming)
    val pace = remember(key) { StreamPace(text.length) }
    var shown by remember(key) { mutableIntStateOf(text.length) }
    var prefix by remember(key) { mutableStateOf(text) }
    LaunchedEffect(key) {
        var last = 0L
        while (true) {
            // Asleep while everything that has arrived is shown; no frames are asked for meanwhile.
            if (pace.position >= target.length && target.startsWith(prefix)) {
                snapshotFlow { target }.first { it.length != pace.position || !it.startsWith(prefix) }
                last = 0L
                continue
            }
            val now = withFrameNanos { it }
            val current = target
            if (!current.startsWith(prefix)) {
                // Rewritten rather than continued (a reconnect read it again): there is nothing to carry on from.
                pace.reset(current.length)
            } else {
                pace.advance(current.length, if (last == 0L) 1.0 / 60 else (now - last) / 1e9, finishing = !live)
            }
            last = now
            val cut = streamCut(current, pace.position)
            prefix = current.substring(0, cut)
            shown = cut
        }
    }
    val current = text
    return if (shown >= current.length || !current.startsWith(prefix)) current else prefix
}
