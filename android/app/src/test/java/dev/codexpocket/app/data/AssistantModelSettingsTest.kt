package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class AssistantModelSettingsTest {
    @Test fun catchphraseReadOmissionIsEmptyAndEditsUseOnlyTheOwnedPatchFields() {
        fun read(extra: String) = AssistantSnapshot.from(pocketJson.parseToJsonElement("""{"settings":{"personality":"认真","tone":"自然","timezone":"Asia/Shanghai","notifications":{"completed":true,"failed":true,"waiting_user":true}$extra}}""").jsonObject).settings!!
        assertEquals("", read("").catchphrase)
        val saved = read(""","catchphrase":"交给我。"""")
        assertEquals("交给我。", saved.catchphrase)
        val cleared = AssistantActions.preferences("scope", saved.copy(catchphrase = ""), setOf("catchphrase")).params.obj("patch")
        assertEquals(buildJsonObject { put("catchphrase", "") }, cleared)
        val toneOnly = AssistantActions.preferences("scope", saved.copy(tone = "简洁"), setOf("tone")).params.obj("patch")
        assertEquals(buildJsonObject { put("tone", "简洁") }, toneOnly)
        assertFalse(AssistantActions.preferences("scope", saved).params.obj("patch").containsKey("catchphrase"))
    }

    @Test fun catchphraseIsOptionalButLimitedTo1024Utf8BytesWithoutNul() {
        val base = AssistantSettings("角色", "自然")
        for (value in listOf("", "a".repeat(1024), "好".repeat(341)))
            AssistantActions.preferences("scope", base.copy(catchphrase = value), setOf("catchphrase"))
        for (value in listOf("a".repeat(1025), "好".repeat(342), "hello\u0000"))
            assertThrows(IllegalArgumentException::class.java) {
                AssistantActions.preferences("scope", base.copy(catchphrase = value), setOf("catchphrase"))
            }
    }
    @Test fun settingsPagePatchNeverContainsEitherModel() {
        val settings = AssistantSettings("Helpful", "Brief", "old-work", "Asia/Shanghai", AssistantNotifications(true,true,true), "old-chief")
        val patch = AssistantActions.preferences("scope", settings).params["patch"]!!.jsonObject
        assertFalse(patch.containsKey("model"))
        assertFalse(patch.containsKey("coordinator_model"))
        assertEquals(JsonPrimitive("Brief"), patch["tone"])
    }
    @Test fun rolePatchesUseExplicitNullAndTouchOneField() {
        assertEquals(buildJsonObject { put("coordinator_model", JsonNull) }, AssistantActions.model("scope", true, null).params["patch"])
        assertEquals(buildJsonObject { put("model", "worker") }, AssistantActions.model("scope", false, "worker").params["patch"])
    }
    @Test fun scopeIdentitySurvivesFirstStartupButChangesWithProfile() {
        val idle = AssistantSnapshot(runtimeId="scope", scopeId="scope", preparationStatus="idle")
        val started = idle.copy(runtimeId="host", assistantId="identity", ready=true)
        assertEquals(idle.composerBinding("pc"), started.composerBinding("pc"))
        assertNotEquals(idle.composerBinding("pc"), started.copy(scopeId="other").composerBinding("pc"))
        assertNull(idle.preparationIssue)
        assertFalse(idle.prepared)
    }
    @Test fun effortsPatchOnlyChosenRoleAndExplicitNullRestoresInheritance() {
        assertEquals(buildJsonObject { put("coordinator_effort", "high") }, AssistantActions.effort("scope", true, "high").params["patch"])
        assertEquals(buildJsonObject { put("effort", JsonNull) }, AssistantActions.effort("scope", false, null).params["patch"])
    }
}
