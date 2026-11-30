package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class AssistantPermissionSettingsTest {
    private fun read(mode: String? = null): AssistantSettings = AssistantSnapshot.from(buildJsonObject {
        put("settings", buildJsonObject {
            put("personality", "认真协助"); put("tone", "自然"); put("timezone", "Asia/Shanghai")
            put("model", "worker"); put("coordinator_model", "chief"); put("catchphrase", "交给我。")
            mode?.let { put("permission_mode", it) }
            put("notifications", buildJsonObject {
                put("completed", true); put("failed", false); put("waiting_user", true)
            })
        })
    }).settings!!

    @Test fun missingPermissionDefaultsToAskAndSnakeCaseValuesRoundTrip() {
        for (mode in listOf(null, "ask", "full_access")) {
            val action = AssistantActions.preferences("scope", read(mode), setOf("permission_mode"))
            assertEquals("assistant/settings/update", action.method)
            assertEquals(buildJsonObject { put("permission_mode", mode ?: "ask") }, action.params.obj("patch"))
        }
    }

    @Test fun unrelatedPreferenceAndModelUpdatesOmitPermissionMode() {
        val settings = read("full_access")
        val tone = AssistantActions.preferences("scope", settings.copy(tone = "简洁"), setOf("tone"))
        assertEquals(buildJsonObject { put("tone", "简洁") }, tone.params.obj("patch"))
        assertFalse(AssistantActions.preferences("scope", settings).params.obj("patch").containsKey("permission_mode"))
        assertFalse(AssistantActions.model("scope", true, "new-chief").params.obj("patch").containsKey("permission_mode"))
        assertFalse(AssistantActions.effort("scope", false, "high").params.obj("patch").containsKey("permission_mode"))
        val legacy = AssistantActions.settings("scope", settings.copy(model = null), emptyList(), stored = settings)
        assertFalse(legacy.params.obj("settings").containsKey("permission_mode"))
    }

    @Test fun unsupportedPermissionIsNeverSubmittedAndDoesNotBlockOtherEdits() {
        val settings = read("future_mode")
        assertThrows(IllegalArgumentException::class.java) {
            AssistantActions.preferences("scope", settings, setOf("permission_mode"))
        }
        assertEquals(buildJsonObject { put("tone", "自然") },
            AssistantActions.preferences("scope", settings, setOf("tone")).params.obj("patch"))
    }
}
