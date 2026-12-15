package dev.codexpocket.app.ui

import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class PersistentEffortTest {
    private fun model(slug: String) = NativeModel.from(Json.parseToJsonElement("""{
        "id":"alias","model":"$slug","displayName":"GPT-6.3 Astra",
        "supportedReasoningEfforts":[{"reasoningEffort":"persistent"},{"reasoningEffort":"low"},{"reasoningEffort":"max"}]
    }""").jsonObject)

    @Test fun onlyAdvertisedGpt63ModelsCanOfferOrRetainPersistent() {
        for (slug in listOf("gpt-6.3", "gpt-6.3-astra", "provider/gpt-6.3-astra")) {
            val m = model(slug)
            assertEquals(listOf("low","max","persistent"), m.effortChoices())
            assertEquals("persistent", m.selectionEffort("persistent"))
            assertNull(m.copy(efforts = listOf("max")).selectionEffort("persistent"))
            assertEquals(listOf("max"), m.copy(efforts = listOf("max")).effortChoices())
        }
        for (slug in listOf("gpt-6.2-astra","gpt-6.30","gpt-6.3-astra/other","custom","gpt-6.4")) {
            val m = model(slug)
            assertEquals(listOf("low","max"), m.effortChoices())
            assertNull(m.selectionEffort("persistent"))
            assertEquals("max", m.selectionEffort("max"))
        }
    }

    @Test fun phoneCatalogAndTurnSelectionRoundTripWithoutAliasingMax() {
        val declaration = Json.parseToJsonElement("""{"reasoningLevels":["max","persistent"],"defaultReasoningLevel":"persistent"}""").jsonObject
        val slug = "gpt-6.3-astra"
        val local = LocalProviderModel.declared(slug, declaration)
        assertTrue(local.valid)
        assertEquals(local, LocalProviderModel.from(local.json()))
        assertEquals("persistent", local.native(slug).defaultEffort)
        assertFalse(local.copy(id = "gpt-6.2-sol").valid)
        val old = LocalProviderModel.declared("gpt-6.2-sol", declaration)
        assertEquals(listOf("max"), old.efforts)
        assertNull(old.defaultEffort)
        val edited = NativeSettingsRecord().edit(NativeSettings(NativeSetting(true, slug), NativeSetting(true, "persistent")))
        val restored = NativeSettingsRecord.restore(edited.persisted("runtime"), "runtime")!!
        val settings = restored.settings
        for (mode in listOf(null, "plan")) {
            val turn = settings.turnSelection(settings.model.value, settings.effort.value, mode, restored.pending)
            assertEquals("persistent", turn.string("effort"))
            if (mode != null) assertEquals("persistent", turn.obj("collaborationMode").obj("settings").string("reasoning_effort"))
            assertEquals("persistent", NativeSettings.parse(turn).effort.value)
        }
    }
}
