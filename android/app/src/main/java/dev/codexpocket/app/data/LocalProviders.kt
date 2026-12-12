package dev.codexpocket.app.data

import java.util.UUID
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.json.*

/** A model service the person brings their own key for, kept the way CC Switch keeps one: a name, an address, a key and a model. */
internal class LocalProvider(val id: String, val name: String, val baseUrl: String, val apiKey: String, val model: String,
    val enabledModels: List<LocalProviderModel> = LocalProviderModel.initial(model),
    val configuration: Any = Any(), val website: String = "", val notes: String = "", val headers: List<LocalProviderHeader> = emptyList()) {
    /** The same service with some of it changed; what Codex was started with ([configuration]) stays unless said otherwise. */
    fun with(id: String = this.id, name: String = this.name, enabledModels: List<LocalProviderModel> = this.enabledModels,
        configuration: Any = this.configuration) = LocalProvider(id, name, baseUrl, apiKey, model, enabledModels, configuration, website, notes, headers)
    /** Enough of the key to tell two apart, never enough to use. */
    val keyHint: String get() = if (apiKey.length < 12) "••••" else apiKey.take(3) + "…" + apiKey.takeLast(4)
    val summary get() = LocalProviderSummary(id, name, baseUrl, model, keyHint, enabledModels, website, notes, headers)
    // Not a data class: the key must never reach a log line through toString.
    override fun toString() = "LocalProvider($id)"
}

/** What a screen may show of a provider. */
internal data class LocalProviderSummary(val id: String, val name: String, val baseUrl: String, val model: String, val keyHint: String,
    val enabledModels: List<LocalProviderModel> = LocalProviderModel.initial(model), val website: String = "", val notes: String = "",
    val headers: List<LocalProviderHeader> = emptyList()) {
    /** The host alone, which is what tells two services apart in a list. */
    val host: String get() = runCatching { java.net.URI(baseUrl).host }.getOrNull()?.removePrefix("www.") ?: baseUrl
}

/** A header sent with every request to a service, for those that ask for one beside the key. Its value may be a secret. */
internal data class LocalProviderHeader(val name: String, val value: String) {
    override fun toString() = "LocalProviderHeader($name)"
}

/** The saved services and which one Codex on this phone uses; none in use means OpenAI's own sign-in. */
internal data class LocalAccess(val providers: List<LocalProviderSummary> = emptyList(), val activeId: String? = null) {
    val active: LocalProviderSummary? get() = providers.firstOrNull { it.id == activeId }
}

/** What the person typed. A blank key on an existing provider keeps the saved one. */
internal class LocalProviderDraft(val id: String?, val name: String, val baseUrl: String, val apiKey: String, val model: String,
    val enabledModels: List<LocalProviderModel>? = null, val website: String? = null, val notes: String? = null,
    val headers: List<LocalProviderHeader>? = null)

internal object LocalProviderRules {
    const val LIMIT = 32
    fun name(value: String): String? = value.trim().takeIf { it.length in 1..40 && it.none(Char::isISOControl) }

    /**
     * The address Codex appends `/responses` to. Codex on a phone cannot look names up itself: it reaches
     * them through the application's tunnel, which carries HTTPS only, so plain HTTP is for numeric addresses.
     */
    fun baseUrl(value: String): String? {
        val trimmed = value.trim().trimEnd('/')
        if (trimmed.length !in 8..512 || trimmed.any { it.code !in 0x21..0x7e || it == '"' || it == '\\' }) return null
        val uri = runCatching { java.net.URI(trimmed) }.getOrNull() ?: return null
        val host = uri.host?.takeIf(String::isNotEmpty) ?: return null
        if (uri.userInfo != null || uri.query != null || uri.fragment != null) return null
        return when (uri.scheme?.lowercase()) {
            "https" -> trimmed
            "http" -> trimmed.takeIf { host.startsWith("[") || NUMERIC.matches(host) }
            else -> null
        }
    }
    fun apiKey(value: String): String? = value.trim().takeIf { it.length in 8..4096 && it.all { c -> c.code in 0x21..0x7e } }
    /** Blank asks for whatever model Codex would use by default. */
    fun model(value: String): String? = value.trim().takeIf { it.length <= 128 && it.all { c -> c.code in 0x21..0x7e && c != '"' && c != '\\' } }
    /** Where the service's own pages are. Blank is none. */
    fun website(value: String): String? {
        val trimmed = value.trim()
        if (trimmed.isEmpty()) return ""
        if (trimmed.length > 512 || trimmed.any { it.code !in 0x21..0x7e }) return null
        val uri = runCatching { java.net.URI(trimmed) }.getOrNull() ?: return null
        return trimmed.takeIf { uri.scheme?.lowercase() in setOf("https", "http") && !uri.host.isNullOrEmpty() }
    }
    /** A line or two of the person's own, kept on this phone only. */
    fun notes(value: String): String? = value.trim().takeIf { it.length <= 200 && it.none { c -> c.isISOControl() && c != '\n' } }
    const val HEADER_LIMIT = 8
    /** One request header. The key has its own field, and the body's type is Codex's to set. */
    fun header(name: String, value: String): LocalProviderHeader? {
        val key = name.trim(); val content = value.trim()
        if (!HEADER_NAME.matches(key) || key.lowercase() in setOf("authorization", "content-type", "content-length", "host")) return null
        if (content.length !in 1..1024 || content.any { it.code !in 0x20..0x7e || it == '"' || it == '\\' }) return null
        return LocalProviderHeader(key, content)
    }
    fun headers(values: List<LocalProviderHeader>): List<LocalProviderHeader>? {
        val checked = values.map { header(it.name, it.value) ?: return null }
        return checked.takeIf { it.size <= HEADER_LIMIT && it.map { h -> h.name.lowercase() }.toSet().size == it.size }
    }
    private val HEADER_NAME = Regex("[A-Za-z0-9-]{1,64}")
    private val NUMERIC = Regex("""\d{1,3}(\.\d{1,3}){3}""")
}

/** Providers and their keys commit together in one Keystore-encrypted record; nothing of them is written anywhere else. */
internal class LocalProviderStore(private val blob: LocationBlob) {
    private var providers: List<LocalProvider> = emptyList()
    private var activeId: String? = null
    private val changes = MutableStateFlow(LocalAccess())
    val access = changes.asStateFlow()

    init {
        // A record this phone can no longer decrypt holds keys nobody can recover; the person enters them again.
        runCatching { blob.read()?.let(Json::parseToJsonElement)?.jsonObject }.getOrNull()?.let { record ->
            providers = (record["providers"] as? JsonArray).orEmpty().mapNotNull { entry ->
                val o = entry as? JsonObject ?: return@mapNotNull null
                fun text(key: String) = (o[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
                LocalProvider(text("id") ?: return@mapNotNull null, text("name") ?: return@mapNotNull null,
                    text("baseUrl") ?: return@mapNotNull null, text("apiKey") ?: return@mapNotNull null, text("model").orEmpty(),
                    LocalProviderModel.configured(o, text("model").orEmpty()),
                    website = text("website")?.let(LocalProviderRules::website).orEmpty(), notes = text("notes")?.let(LocalProviderRules::notes).orEmpty(),
                    headers = (o["headers"] as? JsonArray).orEmpty().mapNotNull { h ->
                        (h as? JsonObject)?.let { LocalProviderRules.header(it.string("name"), it.string("value")) }
                    }.distinctBy { it.name.lowercase() }.take(LocalProviderRules.HEADER_LIMIT))
            }.take(LocalProviderRules.LIMIT)
            activeId = (record["active"] as? JsonPrimitive)?.takeIf { it.isString }?.content?.takeIf { id -> providers.any { it.id == id } }
        }
        publish()
    }
    private fun publish() { changes.value = LocalAccess(providers.map { it.summary }, activeId) }
    private fun commit(next: List<LocalProvider>, active: String?) {
        blob.write(buildJsonObject {
            put("version", 2); put("active", active?.let(::JsonPrimitive) ?: JsonNull)
            putJsonArray("providers") { next.forEach { p -> addJsonObject {
                put("id", p.id); put("name", p.name); put("baseUrl", p.baseUrl); put("apiKey", p.apiKey); put("model", p.model)
                put("enabledModels", JsonArray(p.enabledModels.map { it.json() }))
                if (p.website.isNotEmpty()) put("website", p.website)
                if (p.notes.isNotEmpty()) put("notes", p.notes)
                if (p.headers.isNotEmpty()) putJsonArray("headers") { p.headers.forEach { h -> addJsonObject { put("name", h.name); put("value", h.value) } } }
            } } }
        }.toString())
        providers = next; activeId = active; publish()
    }

    @Synchronized fun active(): LocalProvider? = providers.firstOrNull { it.id == activeId }
    /** Data-layer lookups only; screens receive summaries, never this saved credential. */
    @Synchronized fun find(id: String): LocalProvider? = providers.firstOrNull { it.id == id }
    /** Saves what was typed and puts it in use. Null when something typed cannot be used as it is. */
    @Synchronized fun save(draft: LocalProviderDraft): String? {
        val existing = draft.id?.let { id -> providers.firstOrNull { it.id == id } ?: return null }
        val name = LocalProviderRules.name(draft.name) ?: return null
        val baseUrl = LocalProviderRules.baseUrl(draft.baseUrl) ?: return null
        val model = LocalProviderRules.model(draft.model) ?: return null
        val key = if (existing != null && draft.apiKey.isBlank()) existing.apiKey else LocalProviderRules.apiKey(draft.apiKey) ?: return null
        if (existing == null && providers.size >= LocalProviderRules.LIMIT) return null
        val configured = draft.enabledModels ?: existing?.enabledModels?.takeIf { model == existing.model } ?: LocalProviderModel.initial(model)
        if (configured.size > 200 || configured.any { !it.valid }) return null
        val enabled = (configured + LocalProviderModel.initial(model)).distinctBy { it.id }
        if (enabled.size > 200) return null
        val website = draft.website?.let { LocalProviderRules.website(it) ?: return null } ?: existing?.website.orEmpty()
        val notes = draft.notes?.let { LocalProviderRules.notes(it) ?: return null } ?: existing?.notes.orEmpty()
        val headers = draft.headers?.let { LocalProviderRules.headers(it) ?: return null } ?: existing?.headers.orEmpty()
        val saved = LocalProvider(existing?.id ?: UUID.randomUUID().toString(), name, baseUrl, key, model, enabled,
            website = website, notes = notes, headers = headers)
        commit(if (existing == null) providers + saved else providers.map { if (it.id == saved.id) saved else it }, saved.id)
        return saved.id
    }
    /** A late discovery response may only enrich the same saved service; it never enables models. */
    @Synchronized fun refreshCapabilities(captured: LocalProvider, declared: Map<String, LocalProviderModel>): LocalProvider? {
        if (active() !== captured) return null
        val models = captured.enabledModels.map { it.refreshed(declared[it.id]) }
        if (models == captured.enabledModels) return captured
        val next = captured.with(enabledModels = models)
        commit(providers.map { if (it === captured) next else it }, activeId)
        return next
    }
    /** Null goes back to OpenAI's own sign-in; the saved services stay. */
    @Synchronized fun use(id: String?): Boolean {
        if (id != null && providers.none { it.id == id }) return false
        if (id != activeId) commit(providers, id)
        return true
    }
    /** A second copy to change, as CC Switch offers: the same address, key and models under a name that says it is a copy. Not put in use. */
    @Synchronized fun duplicate(id: String): String? {
        val source = providers.firstOrNull { it.id == id } ?: return null
        if (providers.size >= LocalProviderRules.LIMIT) return null
        val taken = providers.map { it.name }.toSet()
        val base = source.name.take(34)
        val name = generateSequence(1) { it + 1 }.map { if (it == 1) "$base 副本" else "$base 副本 $it" }.first { it !in taken }
        val copy = source.with(id = UUID.randomUUID().toString(), name = name, configuration = Any())
        val at = providers.indexOf(source) + 1
        commit(providers.take(at) + copy + providers.drop(at), activeId)
        return copy.id
    }
    /** Moves a service up (negative) or down the list the person sees. */
    @Synchronized fun move(id: String, by: Int): Boolean {
        val from = providers.indexOfFirst { it.id == id }
        val to = from + by
        if (from < 0 || to !in providers.indices || by == 0) return false
        commit(providers.toMutableList().apply { add(to, removeAt(from)) }, activeId)
        return true
    }
    @Synchronized fun remove(id: String) {
        if (providers.any { it.id == id }) commit(providers.filter { it.id != id }, activeId.takeIf { it != id })
    }
}

/**
 * Tells Codex on this phone which service to use by editing only what belongs to Pocket in its
 * `config.toml`. The key is not written there: Codex reads it from [KEY_VARIABLE] in its environment.
 */
internal object LocalCodexConfig {
    const val PROVIDER = "pocket"
    const val KEY_VARIABLE = "POCKET_PROVIDER_API_KEY"
    private const val MANAGED = "# pocket-provider"
    private const val SAVED = "# pocket-saved: "
    private val HEADER = Regex("""^\s*\[\[?\s*([^\[\],=]+?)\s*]]?\s*(#.*)?$""")
    private val MODEL = Regex("""^\s*model\s*=""")
    private val MODEL_PROVIDER = Regex("""^\s*model_provider\s*=""")
    private val SHELL_POLICY = Regex("""^\s*shell_environment_policy\s*[.=]""")
    private val CONTEXT = Regex("""^\s*model_context_window\s*=""")

    fun apply(existing: String, provider: LocalProvider?): String {
        val top = mutableListOf<String>()
        val tables = mutableListOf<String>()
        val restored = sortedSetOf<Int>()
        var inTables = false; var skipping = false; var guarded = false
        for (line in existing.lineSequence()) {
            HEADER.matchEntire(line)?.groupValues?.get(1)?.filterNot { it == ' ' || it == '"' || it == '\'' }?.let { name ->
                inTables = true
                skipping = name == "model_providers.$PROVIDER" || name.startsWith("model_providers.$PROVIDER.")
                if (name == "shell_environment_policy" || name.startsWith("shell_environment_policy.")) guarded = true
            }
            when {
                skipping -> Unit
                inTables -> tables += line
                MODEL_PROVIDER.containsMatchIn(line) || line.trimEnd().endsWith(MANAGED) -> Unit
                line.startsWith(SAVED) -> { restored += top.size; top += line.removePrefix(SAVED) }
                else -> { if (SHELL_POLICY.containsMatchIn(line)) guarded = true; top += line }
            }
        }
        // What the person had chosen for OpenAI comes back unless Codex has since been given another.
        val chosen = top.indices.any { it !in restored && MODEL.containsMatchIn(top[it]) }
        val kept = top.filterIndexedTo(mutableListOf()) { index, _ -> index !in restored || (!chosen && index == restored.first()) }
        val head = mutableListOf<String>()
        if (provider != null) {
            head += "model_provider = \"$PROVIDER\" $MANAGED"
            if (provider.model.isNotEmpty()) {
                head += "model = ${quote(provider.model)} $MANAGED"
                kept.replaceAll { if (MODEL.containsMatchIn(it)) SAVED + it else it }
                // How much the chosen model reads, where the person or the service has said. One written there by hand stays.
                provider.enabledModels.firstOrNull { it.id == provider.model }?.contextWindow?.takeIf { kept.none(CONTEXT::containsMatchIn) }
                    ?.let { head += "model_context_window = $it $MANAGED" }
            }
            tables += listOf("", "[model_providers.$PROVIDER]", "name = ${quote(provider.name)}", "base_url = ${quote(provider.baseUrl)}",
                "wire_api = \"responses\"", "env_key = \"$KEY_VARIABLE\"")
            if (provider.headers.isNotEmpty())
                tables += "http_headers = { " + provider.headers.joinToString(", ") { "${quote(it.name)} = ${quote(it.value)}" } + " }"
        }
        // Commands Codex runs inherit its environment; the key is not theirs to read.
        if (!guarded) tables += listOf("", "[shell_environment_policy]", "exclude = [\"$KEY_VARIABLE\"]")
        val lines = (head + kept + listOf("") + tables).dropWhile(String::isBlank).dropLastWhile(String::isBlank)
        return buildString {
            var blank = false
            for (line in lines) {
                if (line.isBlank() && blank) continue
                blank = line.isBlank()
                append(line.trimEnd('\r')).append('\n')
            }
        }
    }

    private fun quote(value: String) = buildString {
        append('"')
        for (c in value) when {
            c == '"' || c == '\\' -> append('\\').append(c)
            c.code < 0x20 || c.code == 0x7f -> append("\\u%04X".format(c.code))
            else -> append(c)
        }
        append('"')
    }
}
