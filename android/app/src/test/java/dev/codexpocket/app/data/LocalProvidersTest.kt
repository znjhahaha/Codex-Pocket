package dev.codexpocket.app.data

import org.junit.Assert.*
import org.junit.Test

class LocalProvidersTest {
    private class Memory(var value: String? = null, var failing: Boolean = false) : LocationBlob {
        override fun read() = value
        override fun write(value: String) { check(!failing) { "storage unavailable" }; this.value = value }
    }
    private fun draft(id: String? = null, name: String = "中转站", url: String = "https://relay.example/v1", key: String = "sk-relay-0123456789abcdef", model: String = "gpt-5.5") =
        LocalProviderDraft(id, name, url, key, model)
    private val provider = LocalProvider("p", "My \"relay\"", "https://relay.example/v1", "sk-secret-0123456789", "gpt-5.5")

    @Test fun addressesAreHttpsUnlessNumericAndNeverCarryCredentialsOrQueries() {
        assertEquals("https://relay.example/v1", LocalProviderRules.baseUrl(" https://relay.example/v1/ "))
        assertEquals("http://192.168.1.20:8080/v1", LocalProviderRules.baseUrl("http://192.168.1.20:8080/v1"))
        assertEquals("http://[::1]:8080/v1", LocalProviderRules.baseUrl("http://[::1]:8080/v1"))
        for (refused in listOf("http://relay.example/v1", "ftp://relay.example", "relay.example/v1", "https://", "https://user:pass@relay.example/v1",
            "https://relay.example/v1?key=1", "https://relay.example/v1#x", "https://relay.example/\"v1", "https://relay.example/v 1", "")) {
            assertNull(refused, LocalProviderRules.baseUrl(refused))
        }
    }

    @Test fun keysModelsAndNamesAreCheckedBeforeAnythingIsSaved() {
        assertEquals("sk-12345678", LocalProviderRules.apiKey("  sk-12345678\n"))
        assertNull(LocalProviderRules.apiKey("short"))
        assertNull(LocalProviderRules.apiKey("sk-1234 5678"))
        assertNull(LocalProviderRules.apiKey("sk-密钥-12345678"))
        assertEquals("", LocalProviderRules.model("  "))
        assertEquals("deepseek/chat-v3:free", LocalProviderRules.model("deepseek/chat-v3:free"))
        assertNull(LocalProviderRules.model("gpt \"5\""))
        assertEquals("我的中转站", LocalProviderRules.name(" 我的中转站 "))
        assertNull(LocalProviderRules.name(""))
        assertNull(LocalProviderRules.name("x".repeat(41)))
    }

    @Test fun savingPutsTheServiceInUseAndItIsThereAfterTheApplicationRestarts() {
        val blob = Memory()
        val store = LocalProviderStore(blob)
        assertEquals(LocalAccess(), store.access.value)
        val id = store.save(draft())!!
        assertEquals(id, store.access.value.activeId)
        assertEquals("sk-relay-0123456789abcdef", store.active()!!.apiKey)
        val shown = store.access.value.providers.single()
        assertEquals(LocalProviderSummary(id, "中转站", "https://relay.example/v1", "gpt-5.5", "sk-…cdef"), shown)
        // What a screen is given never carries the key.
        assertFalse(store.access.value.toString().contains("0123456789"))
        assertFalse(store.active().toString().contains("0123456789"))
        val reopened = LocalProviderStore(blob)
        assertEquals(store.access.value, reopened.access.value)
        assertEquals("sk-relay-0123456789abcdef", reopened.active()!!.apiKey)
    }

    @Test fun editingKeepsTheSavedKeyWhenNoneIsTypedAndReplacesItWhenOneIs() {
        val store = LocalProviderStore(Memory())
        val id = store.save(draft())!!
        assertEquals(id, store.save(draft(id, name = "改名", key = "", model = "")))
        assertEquals("sk-relay-0123456789abcdef", store.active()!!.apiKey)
        assertEquals("改名", store.active()!!.name)
        assertEquals("", store.active()!!.model)
        assertEquals(id, store.save(draft(id, key = "sk-other-0123456789")))
        assertEquals("sk-other-0123456789", store.active()!!.apiKey)
        assertEquals(1, store.access.value.providers.size)
    }

    @Test fun whatCannotBeUsedIsNotSavedAndAFailedWriteLeavesEverythingAsItWas() {
        val blob = Memory()
        val store = LocalProviderStore(blob)
        assertNull(store.save(draft(url = "http://relay.example/v1")))
        assertNull(store.save(draft(key = "")))
        assertNull(store.save(draft(id = "missing")))
        assertNull(blob.value)
        val id = store.save(draft())!!
        blob.failing = true
        assertTrue(runCatching { store.save(draft(name = "第二个")) }.isFailure)
        assertTrue(runCatching { store.use(null) }.isFailure)
        assertEquals(LocalAccess(listOf(store.active()!!.summary), id), store.access.value)
    }

    @Test fun switchingBackToOpenAiKeepsTheServicesAndRemovingTheOneInUseGoesBackToo() {
        val store = LocalProviderStore(Memory())
        val first = store.save(draft())!!
        val second = store.save(draft(name = "第二个", key = "sk-second-0123456789"))!!
        assertEquals(second, store.access.value.activeId)
        assertTrue(store.use(null))
        assertNull(store.active())
        assertEquals(2, store.access.value.providers.size)
        assertFalse(store.use("missing"))
        assertTrue(store.use(first))
        store.remove(second)
        assertEquals(first, store.access.value.activeId)
        store.remove(first)
        assertEquals(LocalAccess(), store.access.value)
    }

    @Test fun aRecordThatCannotBeReadStartsEmptyRatherThanBlockingThePhone() {
        assertEquals(LocalAccess(), LocalProviderStore(Memory("not json")).access.value)
        assertEquals(LocalAccess(), LocalProviderStore(object : LocationBlob {
            override fun read(): String? = error("key lost")
            override fun write(value: String) = Unit
        }).access.value)
    }

    @Test fun configNamesTheServiceAndWhereItsKeyIsReadFromButNeverTheKey() {
        val config = LocalCodexConfig.apply("sandbox_mode = \"danger-full-access\"\n", provider)
        assertEquals("""
            model_provider = "pocket" # pocket-provider
            model = "gpt-5.5" # pocket-provider
            sandbox_mode = "danger-full-access"

            [model_providers.pocket]
            name = "My \"relay\""
            base_url = "https://relay.example/v1"
            wire_api = "responses"
            env_key = "POCKET_PROVIDER_API_KEY"

            [shell_environment_policy]
            exclude = ["POCKET_PROVIDER_API_KEY"]

        """.trimIndent(), config)
        assertFalse(config.contains("sk-secret"))
    }

    @Test fun applyingTwiceChangesNothingAndGoingBackRestoresWhatWasChosenForOpenAi() {
        val original = "model = \"gpt-6.2-sol\"\nsandbox_mode = \"danger-full-access\"\n\n[projects.\"/data/p\"]\ntrust_level = \"trusted\"\n"
        val official = LocalCodexConfig.apply(original, null)
        assertEquals(original + "\n[shell_environment_policy]\nexclude = [\"POCKET_PROVIDER_API_KEY\"]\n", official)
        assertEquals(official, LocalCodexConfig.apply(official, null))
        val custom = LocalCodexConfig.apply(official, provider)
        assertEquals(custom, LocalCodexConfig.apply(custom, provider))
        // One model line is in force at a time; the person's own choice waits as a comment.
        assertEquals(1, custom.lines().count { it.startsWith("model =") })
        assertTrue(custom.contains("# pocket-saved: model = \"gpt-6.2-sol\""))
        assertTrue(custom.contains("[projects.\"/data/p\"]\ntrust_level = \"trusted\""))
        assertEquals(official, LocalCodexConfig.apply(custom, null))
        // Another service replaces the first rather than adding a second table of the same name.
        val other = LocalCodexConfig.apply(custom, LocalProvider("q", "Other", "http://10.0.0.2:8080/v1", "sk-other-0123456789", ""))
        assertEquals(1, Regex("""\[model_providers\.pocket]""").findAll(other).count())
        assertTrue(other.contains("base_url = \"http://10.0.0.2:8080/v1\""))
        // Without a model of its own the service is asked for what the person had chosen.
        assertTrue(other.lines().contains("model = \"gpt-6.2-sol\""))
        assertEquals(official, LocalCodexConfig.apply(other, null))
    }

    @Test fun aShellPolicyThePersonWroteIsLeftAloneAndTablesAfterOursSurvive() {
        val written = "[shell_environment_policy]\ninherit = \"core\"\n\n[model_providers.pocket]\nname = \"stale\"\n\n[model_providers.pocket.http_headers]\nx = \"1\"\n\n[tui]\ntheme = \"dark\"\n"
        val official = LocalCodexConfig.apply(written, null)
        assertEquals("[shell_environment_policy]\ninherit = \"core\"\n\n[tui]\ntheme = \"dark\"\n", official)
        val custom = LocalCodexConfig.apply(written, provider)
        assertEquals(1, Regex("""\[shell_environment_policy]""").findAll(custom).count())
        assertFalse(custom.contains("stale"))
        assertTrue(custom.contains("[tui]\ntheme = \"dark\""))
    }

    @Test fun aModelsPicturesAreThePersonsToSayWhereTheServiceSaysNothingAndStayAsSaid() {
        // Issue #2: a relay whose list names only ids left the model unable to take pictures for good.
        val silent = LocalProviderModel("relay/vision").refreshed(LocalProviderModel("relay/vision"))
        assertNull(silent.images)
        val chosen = silent.withImages(true)
        assertTrue(chosen.native("relay/vision").images)
        // What the service declares later fills what nobody set, and never undoes what the person set.
        assertTrue(chosen.refreshed(LocalProviderModel("relay/vision", images = false)).images!!)
        assertFalse(LocalProviderModel("m").refreshed(LocalProviderModel("m", images = false)).images!!)
        val blob = Memory()
        val id = LocalProviderStore(blob).save(LocalProviderDraft(null, "中转站", "https://relay.example/v1", "sk-relay-0123456789abcdef", "relay/vision",
            listOf(chosen.copy(displayName = "看图模型", contextWindow = 400_000))))!!
        val read = LocalProviderStore(blob).find(id)!!.enabledModels.single()
        assertEquals(chosen.copy(displayName = "看图模型", contextWindow = 400_000), read)
        assertEquals("看图模型", read.native("relay/vision").name)
    }

    @Test fun aModelSaysItsNameSizeAndPicturesTheWayServicesAndCcSwitchWriteThem() {
        fun declared(json: String) = LocalProviderModel.declared("m", kotlinx.serialization.json.Json.parseToJsonElement(json) as kotlinx.serialization.json.JsonObject)
        assertEquals(LocalProviderModel("m", listOf("low", "high"), "high", true, displayName = "Model M", contextWindow = 400_000),
            declared("""{"model":"m","displayName":"Model M","contextWindow":400000,"inputModalities":["text","image"],"reasoningLevels":["low","high"],"defaultReasoningLevel":"high"}"""))
        assertEquals(LocalProviderModel("m", images = false, displayName = "M", contextWindow = 128_000),
            declared("""{"id":"m","name":"M","context_length":128000,"architecture":{"input_modalities":["text"]}}"""))
        assertEquals(LocalProviderModel("m"), declared("""{"id":"m","name":"m","context_window":12}"""))
        assertEquals(400_000L, LocalProviderModel.contextWindow("400k"))
        assertEquals(1_050_000L, LocalProviderModel.contextWindow(" 1.05M "))
        assertEquals(200_000L, LocalProviderModel.contextWindow("200,000"))
        assertNull(LocalProviderModel.contextWindow("lots"))
        assertNull(LocalProviderModel.contextWindow("12"))
        assertEquals("400K", LocalProviderModel.contextLabel(400_000))
        assertEquals("1.05M", LocalProviderModel.contextLabel(1_050_000))
    }

    @Test fun notesWebsiteAndHeadersAreKeptWithTheServiceAndOnlySaneOnesAreTaken() {
        val blob = Memory()
        val store = LocalProviderStore(blob)
        val headers = listOf(LocalProviderHeader("X-Actor", "local image"))
        val id = store.save(LocalProviderDraft(null, "中转站", "https://relay.example/v1", "sk-relay-0123456789abcdef", "gpt-5.5",
            website = "https://relay.example", notes = "每月 1 号续费", headers = headers))!!
        val read = LocalProviderStore(blob).access.value.providers.single()
        assertEquals(listOf("https://relay.example", "每月 1 号续费", headers), listOf(read.website, read.notes, read.headers))
        assertEquals("relay.example", read.host)
        // Editing without saying them again keeps them.
        store.save(LocalProviderDraft(id, "改名", "https://relay.example/v1", "", "gpt-5.5"))
        assertEquals(headers, store.find(id)!!.headers)
        assertFalse("a header's value is not for logs", headers.single().toString().contains("local image"))
        for (refused in listOf("Authorization" to "Bearer x", "Content-Type" to "text/plain", "bad name" to "x", "X-A" to "", "X-A" to "quo\"te", "X-A" to "换行"))
            assertNull(refused.first, LocalProviderRules.header(refused.first, refused.second))
        assertNull(store.save(LocalProviderDraft(id, "改名", "https://relay.example/v1", "", "gpt-5.5", website = "relay.example")))
        assertNull(store.save(LocalProviderDraft(id, "改名", "https://relay.example/v1", "", "gpt-5.5",
            headers = listOf(LocalProviderHeader("X-A", "1"), LocalProviderHeader("x-a", "2")))))
        assertEquals("", LocalProviderRules.website("  "))
    }

    @Test fun headersAndTheChosenModelsSizeReachCodexAndAreTakenBackWithTheService() {
        val service = LocalProvider("p", "relay", "https://relay.example/v1", "sk-secret-0123456789", "big",
            listOf(LocalProviderModel("big", contextWindow = 400_000), LocalProviderModel("small", contextWindow = 32_000)),
            headers = listOf(LocalProviderHeader("X-Actor", "local image")))
        val config = LocalCodexConfig.apply("", service)
        assertTrue(config, config.contains("model_context_window = 400000 # pocket-provider\n"))
        assertTrue(config, config.contains("env_key = \"POCKET_PROVIDER_API_KEY\"\nhttp_headers = { \"X-Actor\" = \"local image\" }\n"))
        val again = LocalCodexConfig.apply(config, service)
        assertEquals(again, LocalCodexConfig.apply(again, service))
        assertEquals(1, Regex("http_headers").findAll(again).count())
        val back = LocalCodexConfig.apply(config, null)
        assertFalse(back, back.contains("model_context_window") || back.contains("http_headers"))
        // A size the person wrote into the file themselves is theirs.
        val own = LocalCodexConfig.apply("model_context_window = 9000\n", service)
        assertEquals(1, Regex("model_context_window").findAll(own).count())
        assertTrue(own.contains("model_context_window = 9000"))
    }

    @Test fun aServiceCanBeCopiedAndMovedWithoutChangingWhichOneIsInUse() {
        val store = LocalProviderStore(Memory())
        val first = store.save(draft(name = "甲"))!!
        val second = store.save(draft(name = "乙"))!!
        val copy = store.duplicate(first)!!
        assertEquals(listOf("甲", "甲 副本", "乙"), store.access.value.providers.map { it.name })
        assertEquals(second, store.access.value.activeId)
        assertEquals(store.find(first)!!.apiKey, store.find(copy)!!.apiKey)
        assertEquals("甲 副本 2", store.find(store.duplicate(first)!!)!!.name)
        assertTrue(store.move(second, -3 + 1))
        assertEquals("乙", store.access.value.providers[1].name)
        assertFalse(store.move(first, -1))
        assertFalse(store.move("nobody", 1))
        assertNull(store.duplicate("nobody"))
    }

    @Test fun aServiceIsReadOutOfACcSwitchLinkItsJsonOrTheLinesOfAConfig() {
        val link = LocalProviderImport.parse("ccswitch://v1/import?resource=provider&app=codex&name=My%20Relay&homepage=https%3A%2F%2Frelay.example&endpoint=https%3A%2F%2Frelay.example%2Fv1&apiKey=sk-relay-0123456789&model=gpt-5.5&notes=hello")!!
        assertEquals(listOf("My Relay", "https://relay.example/v1", "sk-relay-0123456789", "gpt-5.5", "https://relay.example", "hello"),
            listOf(link.name, link.baseUrl, link.apiKey, link.model, link.website, link.notes))
        assertNull("another tool's link is not a Codex service", LocalProviderImport.parse("ccswitch://v1/import?resource=provider&app=claude&name=x&endpoint=https%3A%2F%2Fa.example&apiKey=sk-relay-0123456789"))
        val json = LocalProviderImport.parse("""{"name":"ChatflowsAI","website_url":"https://ai.example","settings_config":{"auth":{"OPENAI_API_KEY":"sk-relay-0123456789"},
            "config":"model = \"gpt-6\"\nmodel_provider = \"custom\"\n\n[model_providers.custom]\nname = \"Inner\"\nbase_url = \"https://ai.example/v1\"\nwire_api = \"responses\"\n",
            "modelCatalog":{"models":[{"model":"gpt-6","displayName":"GPT 6","contextWindow":450000,"inputModalities":["text","image"],"reasoningLevels":["low","high"]}]}}}""")!!
        assertEquals(listOf("ChatflowsAI", "https://ai.example/v1", "sk-relay-0123456789", "gpt-6", "https://ai.example"),
            listOf(json.name, json.baseUrl, json.apiKey, json.model, json.website))
        assertEquals(listOf(LocalProviderModel("gpt-6", listOf("low", "high"), null, true, displayName = "GPT 6", contextWindow = 450_000)), json.models)
        val toml = LocalProviderImport.parse("model = \"gpt-5.5\"\n[model_providers.relay]\nname = \"Relay\"\nbase_url = \"https://relay.example/v1\" # mine\nOPENAI_API_KEY=sk-relay-0123456789\n")!!
        assertEquals(listOf("Relay", "https://relay.example/v1", "sk-relay-0123456789", "gpt-5.5"), listOf(toml.name, toml.baseUrl, toml.apiKey, toml.model))
        // No address is no service; a key that cannot be one is left for the person to type.
        assertNull(LocalProviderImport.parse("just some words"))
        assertNull(LocalProviderImport.parse("""{"name":"x","apiKey":"sk-relay-0123456789"}"""))
        assertEquals("", LocalProviderImport.parse("""{"base_url":"https://relay.example/v1","apiKey":"short"}""")!!.apiKey)
        assertEquals("relay.example", LocalProviderImport.parse("""{"base_url":"https://relay.example/v1"}""")!!.name)
        assertFalse(json.toString().contains("sk-relay"))
    }
}
