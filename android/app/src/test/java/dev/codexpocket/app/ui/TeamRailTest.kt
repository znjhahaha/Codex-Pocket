package dev.codexpocket.app.ui

import org.junit.Assert.*
import org.junit.Test

/** The drop on a member's line while it works: it leaves the drop, runs down the thread, melts at the foot, and the next one leaves. */
class TeamRailTest {
    private val density = 2.625f

    private fun run(span: Float, seconds: Float, from: RailState = RailState()): List<RailState> {
        var s = from
        return (1..(seconds * 60).toInt()).map { s = railStep(s, 1f / 60f, span, density); s }
    }

    @Test fun theDropRunsDownTheLineStaysToMeltAtTheFootAndTheNextOneLeavesTheDrop() {
        val span = 400f
        val leg = railLeg(span, density)
        val states = run(span, 2 * (leg + RailRest) + .2f)
        // It starts at the drop, goes down without going back, and reaches the foot.
        val firstRun = states.takeWhile { it.time > 0f && it.time < leg }.map { it.at }
        assertTrue(firstRun.isNotEmpty())
        assertTrue(firstRun.zipWithNext().all { (a, b) -> b >= a })
        assertEquals(0f, states.first().at, 1f)
        assertTrue(states.any { it.at == span })
        // It stays at the foot while it melts, then starts again from the drop.
        val atFoot = states.filter { it.at == span }
        assertTrue(atFoot.isNotEmpty())
        assertTrue(atFoot.all { it.time >= leg && it.time < leg + RailRest })
        val restarted = states.zipWithNext().filter { (a, b) -> a.at == span && b.time == 0f }
        assertTrue(restarted.isNotEmpty())
        // One run and its melting last leg + RailRest, give or take a frame.
        val cycles = states.zipWithNext().count { (a, b) -> a.at == span && b.time == 0f }
        assertEquals(2f, cycles.toFloat(), 1.2f)
    }

    @Test fun itGoesAtOnePaceOnAnyLineWithinBoundsAndAGrowingLineKeepsItAtItsNewFoot() {
        // A line twice as long takes twice as long, until a short one is not hurried nor a long one slow.
        assertEquals(2 * railLeg(150f * density, density), railLeg(300f * density, density), 1e-4f)
        assertEquals(RailLegMin, railLeg(10f, density), 1e-4f)
        assertEquals(RailLegMax, railLeg(10_000f, density), 1e-4f)
        // Slow to leave the drop and slow to arrive at the foot.
        assertEquals(0f, railEase(0f), 1e-6f)
        assertEquals(1f, railEase(1f), 1e-6f)
        assertEquals(.5f, railEase(.5f), 1e-6f)
        assertTrue(railEase(.1f) < .1f && railEase(.9f) > .9f)
        // The line grew while the drop stood at its foot: it stays at the new foot.
        val at = railStep(RailState(railLeg(200f, density) + .1f, 200f, .1f), 1f / 60f, 300f, density)
        assertTrue(at.at >= 200f)
    }

    @Test fun theRippleOpensAtTheFootAndTheRingAboutTheDropOpensAsItLeaves() {
        // The ripple is gone before any drop arrives and fully open when it has just arrived.
        assertEquals(0f, railRipple(RailAgo), 1e-6f)
        assertEquals(0f, railRipple(RailRest + .2f), 1e-6f)
        assertTrue(railRipple(.1f) > 0f && railRipple(.1f) < 1f)
        assertTrue(railRipple(.4f) > railRipple(.1f))
        // The ring about the drop opens over half a second and is done after.
        assertEquals(0f, railLeave(0f), 1e-6f)
        assertTrue(railLeave(.25f) in .01f..0.99f)
        assertEquals(1f, railLeave(.6f), 1e-6f)
    }
}
