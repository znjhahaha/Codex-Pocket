package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class NativeCommandOutputTest {
    private val marker = "IQA_CONTROLS_running"
    private val command = "node - <<'JS'\nconsole.log('$marker')\nJS"
    private fun item(output: String = "", complete: Boolean = false) = TimelineItem.from("turn", buildJsonObject {
        put("id", "node"); put("type", "commandExecution"); put("command", command)
        put("aggregatedOutput", output); if (complete) put("exitCode", 0)
    }, complete)

    @Test fun streamedMarkerUsesLiveOutputWhileRawSnapshotIsStillEmpty() {
        val initial = item()
        val timeline = NativeTimeline(activeTurn = "turn", items = mapOf(initial.key to initial))
        val updated = NativeReducer.reduce(timeline, buildJsonObject {
            put("method", "item/commandExecution/outputDelta")
            put("params", buildJsonObject { put("turnId", "turn"); put("itemId", "node"); put("delta", "$marker\nreadable at 110s\n") })
        }).items.getValue(initial.key)
        assertEquals("", updated.raw.string("aggregatedOutput"))
        assertEquals("$marker\nreadable at 110s\n", NativeActivityPresentation.commandOutput(updated))
        assertEquals(NativeActivityPresentation.describe(updated).output.text, NativeActivityPresentation.commandOutput(updated))
        assertFalse(updated.complete)
        assertNull((updated.raw["exitCode"] as? JsonPrimitive)?.intOrNull)
    }

    @Test fun markerInCommandSourceIsNotExecutionEvidence() {
        assertTrue(item().raw.string("command").contains(marker))
        assertEquals("", NativeActivityPresentation.commandOutput(item()))
    }

    @Test fun completedSnapshotKeepsTheNativeOutputAndExitCode() {
        val done = item("$marker\n", complete = true)
        assertEquals("$marker\n", NativeActivityPresentation.commandOutput(done))
        assertEquals(0, (done.raw["exitCode"] as? JsonPrimitive)?.intOrNull)
        assertTrue(done.complete)
    }
}
