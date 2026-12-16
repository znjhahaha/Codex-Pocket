package dev.codexpocket.app.ui

import org.junit.Assert.*
import org.junit.Test

class StreamPaceTest {
    @Test fun onlyAppendsFadeAndReplacementsReset() {
        val ink = WetInk()
        ink.change("A", "A中文", 0, true)
        ink.change("A中文", "A中文🙂", 50, true)
        assertEquals(listOf(1, 2, 3), ink.runs.map { it.start })
        assertEquals(5, ink.runs.last().end)
        ink.expire(300)
        assertEquals(1, ink.runs.size)
        ink.change("A中文🙂", "B", 310, true)
        assertTrue(ink.runs.isEmpty())
        ink.change("B", "BC", 330, true)
        ink.change("BC", "BCD", 340, false)
        assertTrue(ink.runs.isEmpty())
    }

    @Test fun softInkStartsLightAndSettlesWithoutALastFrameJump() {
        val ink = WetInk()
        assertEquals(.04f, ink.opacity(0), .001f)
        assertTrue(ink.opacity(90) in .23f.. .27f)
        assertEquals(.52f, ink.opacity(150), .001f)
        assertEquals(1f, ink.opacity(300), .001f)
        val frames = (0L..304L step 16).map(ink::opacity)
        assertTrue(frames.zipWithNext().all { (a, b) -> b - a in 0f.. .08f })
        assertTrue(frames[1] - frames.first() < .01f)
        assertTrue(1f - ink.opacity(284) < .01f)
        val previous = WetInk(InkStyle.Previous)
        assertEquals(.7875f, previous.opacity(90), .001f)
        previous.change("A", "ABC", 0, true)
        assertEquals(1, previous.runs.size)
        previous.expire(180)
        assertTrue(previous.runs.isEmpty())
    }

    @Test fun aCoalescedBurstGetsOrderedTimesAndBoundedDrawingWork() {
        val ink = WetInk()
        ink.change("", "a", 100, true)
        ink.change("a", "a中🙂文", 140, true)
        assertEquals(listOf(1, 2, 4, 5), ink.runs.map { it.end })
        assertTrue(ink.runs.zipWithNext().all { (a, b) -> a.time <= b.time })
        assertTrue(ink.runs[1].time < ink.runs.last().time)
        assertEquals(140L, ink.runs.last().time)
        ink.change("a中🙂文", "a中🙂文" + "长".repeat(2000), 500, true)
        assertTrue(ink.runs.size <= 8)
        assertEquals(2005, ink.runs.last().end)
        assertEquals(500L, ink.runs.last().time)
    }
    private val frame = 1.0 / 60

    @Test fun aBurstIsLetOutOverAFewFramesAndIsAllThereWithinThreeQuartersOfASecond() {
        val pace = StreamPace(100)
        val shown = (1..45).map { pace.advance(400, frame) }
        // It starts at once, never goes back, and no frame hands over the whole burst.
        assertTrue(shown.first() > 100)
        assertTrue(shown.zipWithNext().all { (a, b) -> b >= a })
        assertTrue("one frame took ${shown.zipWithNext().maxOf { (a, b) -> b - a }} characters", shown.zipWithNext().all { (a, b) -> b - a < 60 })
        assertTrue(shown[5] < 400)
        assertEquals(400, shown.last())
    }

    @Test fun aSteadyStreamIsShownAboutAsFastAsItArrivesAndNeverFallsFarBehind() {
        val pace = StreamPace(0)
        var arrived = 0
        var shown = 0
        val behind = mutableListOf<Int>()
        repeat(600) { tick ->
            if (tick % 3 == 0) arrived += 6 // 120 characters a second, in small pieces
            shown = pace.advance(arrived, frame)
            if (tick > 60) behind += arrived - shown
        }
        assertTrue("fell ${behind.max()} characters behind", behind.max() <= 60)
        assertTrue(shown > arrived - 60)
    }

    @Test fun theLastOfAReplyThatHasEndedComesOutSoonerAndASlowTailStillMoves() {
        val writing = StreamPace(0); val ended = StreamPace(0)
        repeat(6) { writing.advance(200, frame); ended.advance(200, frame, finishing = true) }
        assertTrue(ended.position > writing.position)
        val tail = StreamPace(0)
        val steps = (1..20).map { tail.advance(3, frame) }
        assertEquals(3, steps.last())
        assertEquals(3, tail.advance(3, frame))
    }

    @Test fun aLateFrameDoesNotEmptyTheBacklogAtOnceAndShorterTextIsFollowedDown() {
        val pace = StreamPace(0)
        assertTrue(pace.advance(2_000, 2.0) < 800)
        assertEquals(10, pace.advance(10, frame))
        pace.reset(4)
        assertEquals(4, pace.position)
    }

    @Test fun theShownPartNeverEndsInsideOneCharacter() {
        val text = "a\uD83D\uDE00b"
        assertEquals(1, streamCut(text, 2))
        assertEquals(3, streamCut(text, 3))
        assertEquals(4, streamCut(text, 99))
        assertEquals(0, streamCut(text, -1))
    }

    @Test fun followingTheEndGlidesOverALineAndGoesStraightToAnythingFar() {
        assertNull(transcriptFollowStep(48, 2000, motion = false))
        assertNull(transcriptFollowStep(900, 2000, motion = true))
        assertNull(transcriptFollowStep(0, 2000, motion = true))
        var left = 48f
        var frames = 0
        while (left > 0f) { left -= transcriptFollowStep(kotlin.math.ceil(left).toInt(), 2000, motion = true)!!; frames++ }
        assertTrue("took $frames frames", frames in 4..10)
        assertEquals(2f, transcriptFollowStep(2, 2000, motion = true)!!, 0f)
    }
}
