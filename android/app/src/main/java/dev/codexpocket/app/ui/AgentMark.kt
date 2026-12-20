package dev.codexpocket.app.ui

import dev.codexpocket.app.ui.kit.*
import dev.codexpocket.app.ui.kit.GlyphMotion.pulse
import dev.codexpocket.app.ui.kit.GlyphMotion.smooth
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.AgentMode
import dev.codexpocket.app.data.CodexAgent

/** One filled outline of an agent's mark, on the 24-unit icon grid. */
internal class AgentShape(val data: String, val evenOdd: Boolean = false, val alpha: Float = 1f) {
    // Drawing is confined to the UI thread; a mark is parsed the first time it is shown.
    val path: Path by lazy(LazyThreadSafetyMode.NONE) {
        PathParser().parsePathString(data).toPath().apply { if (evenOdd) fillType = PathFillType.EvenOdd }
    }
}

/**
 * How a mark moves while its agent works. Every one of them is back in the mark's own pose at the end of a pass, so a
 * pass cut short settles into the mark and never jumps.
 */
internal sealed class AgentMotion(val millis: Int) {
    /** Claude's spark: a star that opens out of a point and folds back, turning as it goes. The mark gives way to it. */
    data object Spark : AgentMotion(1500)
    /** A mark that is the same after a part of a turn goes round by that part: [degrees] a pass. */
    class Turn(val degrees: Float, millis: Int) : AgentMotion(millis)
    /** A four-pointed star draws breath over a quarter turn. */
    data object Twinkle : AgentMotion(1800)
    /** Any other mark: it draws in a little and comes back. */
    data object Breathe : AgentMotion(1700)
}

/** What an agent looks like: its mark, the colour that is its own where it has one, and how it moves at work. */
internal class AgentLook(val shapes: List<AgentShape>?, val accent: Color?, val motion: AgentMotion)

internal object AgentLooks {
    val Claude = Color(0xFFD97757)
    private val accents = mapOf("claude" to Claude, "gemini" to Color(0xFF4C8DF6), "qwen" to Color(0xFF6B66F0),
        "duo" to Color(0xFFFC6D26), "vibe" to Color(0xFFFA520F))
    private val motions = mapOf("claude" to AgentMotion.Spark, CodexAgent to AgentMotion.Turn(60f, 2400),
        "gemini" to AgentMotion.Twinkle, "qwen" to AgentMotion.Turn(120f, 3600))
    private val looks = HashMap<String, AgentLook>()

    /** The look of [agent]. One the app has no mark for has none: it is shown as a program, which is all that is known of it. */
    fun of(agent: String): AgentLook = looks.getOrPut(agent) {
        AgentLook(AgentMarkArt.byAgent[agent], accents[agent], motions[agent] ?: AgentMotion.Breathe)
    }
    /** The colour that is [agent]'s own, where it has one. */
    fun accent(agent: String): Color? = accents[agent]
}

/**
 * The mark of [agent]: its maker's, in the agent's own colour where it has one (else the ink it stands in), or in [tint].
 * While [working] it moves in its own way; Claude's becomes the spark Claude Code thinks with. It is a picture of whose
 * the thing beside it is: [contentDescription] is given only where nothing else names the agent.
 */
@Composable
internal fun PAgentMark(agent: String, modifier: Modifier = Modifier.size(18.dp), tint: Color = Color.Unspecified, working: Boolean = false,
    contentDescription: String? = null) {
    val look = AgentLooks.of(agent)
    val ink = if (tint != Color.Unspecified) tint else look.accent ?: Pocket.ink
    val shapes = look.shapes
    if (shapes == null) {
        PLoopGlyph(IconGlyphs.Terminal, working, modifier, ink, contentDescription = contentDescription)
        return
    }
    val phase = rememberGlyphLoop(working, look.motion.millis)
    // With motion off a mark at work is the mark, still: nothing gives way to anything.
    val motion = rememberPocketMotion()
    val work = animateFloatAsState(if (working && motion) 1f else 0f, PocketMotion.state<Float>().orSnap(motion), label = "agent-mark-work")
    // An agent's name is data and is said as given.
    val described = if (contentDescription != null) Modifier.semantics { this.contentDescription = contentDescription; role = Role.Image } else Modifier
    // Both are read while drawing: a mark at work neither composes nor measures anything.
    Canvas(modifier.then(described)) { drawAgentMark(shapes, look.motion, phase.value, work.value.coerceIn(0f, 1f), ink) }
}

private val Centre = Offset(12f, 12f)

private fun DrawScope.drawShapes(shapes: List<AgentShape>, ink: Color, alpha: Float = 1f) {
    if (alpha <= 0f) return
    shapes.forEach { shape -> drawPath(shape.path, if (alpha >= 1f && shape.alpha >= 1f) ink else ink.copy(alpha = ink.alpha * shape.alpha * alpha)) }
}

/** [t] is where the pass stands, [work] how far the mark has gone over to working (0 at rest, 1 at work). */
internal fun DrawScope.drawAgentMark(shapes: List<AgentShape>, motion: AgentMotion, t: Float, work: Float, ink: Color) {
    val unit = size.minDimension / 24f
    withTransform({
        translate((size.width - 24f * unit) / 2f, (size.height - 24f * unit) / 2f)
        scale(unit, unit, Offset.Zero)
    }) {
        when (motion) {
            AgentMotion.Spark -> {
                // The mark draws in as the spark comes out of its middle, and the other way when the work is done.
                if (work < 1f) scale(1f - .3f * work, Centre) { drawShapes(shapes, ink, 1f - work) }
                if (work > 0f) drawSpark(t, work, ink)
            }
            is AgentMotion.Turn -> rotate(motion.degrees * t, Centre) { scale(1f - .05f * pulse(t), Centre) { drawShapes(shapes, ink) } }
            AgentMotion.Twinkle -> rotate(90f * smooth(t), Centre) { scale(1f - .24f * pulse(t), Centre) { drawShapes(shapes, ink) } }
            AgentMotion.Breathe -> scale(1f - .12f * pulse(t), Centre) { drawShapes(shapes, ink, 1f - .32f * pulse(t)) }
        }
    }
}

/**
 * Eight rays about a point. Four open first and four after them, so the star passes through the shapes Claude Code
 * shows in a terminal as it thinks (a point, a cross, an asterisk, a full star) and back, an eighth of a turn each pass:
 * with eight rays that is the pose it began in.
 */
private fun DrawScope.drawSpark(t: Float, work: Float, ink: Color) {
    val bloom = pulse(t)
    val tint = if (work >= 1f) ink else ink.copy(alpha = ink.alpha * work)
    rotate(45f * t, Centre) {
        for (ray in 0 until 8) {
            val lead = ray % 2 == 0
            val open = if (lead) bloom else ((bloom - .32f) / .68f).coerceIn(0f, 1f)
            val reach = (if (lead) 2.6f + 7f * open else 1.2f + 6.4f * open) * (.6f + .4f * work)
            rotate(45f * ray, Centre) {
                drawLine(tint, Offset(12f, 12f), Offset(12f, 12f - reach), if (lead) 2.3f else 1.9f, StrokeCap.Round)
            }
        }
    }
}

/** Whether the app has [agent]'s own mark; one it has none for is named in words where there is room for them. */
internal fun agentHasMark(agent: String?): Boolean = agent != null && AgentMarkArt.byAgent.containsKey(agent)

/**
 * Whose a conversation is, in the least room: the agent's mark, said aloud by [name]; an agent the app has no mark for
 * keeps its name in a badge. The mark is at work while the conversation is.
 */
@Composable
internal fun PAgentTag(agent: String, name: String, modifier: Modifier = Modifier, working: Boolean = false) {
    if (agentHasMark(agent)) PAgentMark(agent, modifier.size(15.dp), working = working, contentDescription = name)
    else PBadge(name, modifier.widthIn(max = 132.dp), translate = false, dense = true)
}

/**
 * An agent's mark in a round well, for a row that offers it. The well takes the agent's colour (the app's accent where
 * it has none) when the row is the chosen one, and the mark tips and settles as it becomes so.
 */
@Composable
internal fun PAgentWell(agent: String, selected: Boolean, modifier: Modifier = Modifier, size: Dp = 38.dp, enabled: Boolean = true,
    working: Boolean = false) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val own = AgentLooks.accent(agent)
    val well by animateColorAsState(if (selected) own?.copy(alpha = .16f) ?: c.accentSoft else c.sunken,
        PocketMotion.color<Color>().orSnap(motion), label = "agent-well")
    val ink by animateColorAsState(when { !enabled -> c.inkMuted; own != null -> own; selected -> c.accent; else -> c.ink },
        PocketMotion.color<Color>().orSnap(motion), label = "agent-well-ink")
    val tip = remember { Animatable(0f) }
    val first = remember { booleanArrayOf(true) }
    LaunchedEffect(selected, motion) {
        if (first[0]) { first[0] = false; return@LaunchedEffect }
        if (!motion || !selected) { tip.snapTo(0f); return@LaunchedEffect }
        tip.snapTo(1f)
        tip.animateTo(0f, PocketSprings.bouncy(.42f))
    }
    Box(modifier.size(size).background(well, CircleShape), contentAlignment = Alignment.Center) {
        PAgentMark(agent, Modifier.size(size * .53f).graphicsLayer {
            rotationZ = -tip.value * 14f
            scaleX = 1f + tip.value * .14f; scaleY = scaleX
        }, tint = ink, working = working)
    }
}

/**
 * What a mode of an agent is drawn with. Agents name their modes themselves; the words they share say what kind of
 * mode it is: one that never asks, one that only plans, one that changes files unasked, one that decides by itself, and
 * one that asks first. A mode that says none of this is a setting like any other.
 */
internal fun agentModeIcon(mode: AgentMode): ImageVector {
    val said = (mode.id + " " + mode.name).lowercase()
    fun says(vararg words: String) = words.any { it in said }
    return when {
        mode.skipsConfirmation || says("danger", "full access", "full-access", "unrestricted") -> PocketIcons.Lightning
        says("plan", "architect", "read-only", "readonly", "read only", "research") -> PocketIcons.Checklist
        says("accept", "edit", "write") -> PocketIcons.FilePen
        says("auto", "autonom") -> PocketIcons.AutoAwesome
        says("default", "manual", "ask", "confirm", "supervis", "approve", "safe") -> PocketIcons.ShieldCheck
        says("code", "build", "agent", "act") -> PocketIcons.Code
        else -> PocketIcons.Tune
    }
}
