package dev.codexpocket.app.data

import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.serialization.json.*
import okhttp3.*
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody

/** What a pasted configuration says about a service. Blank where it says nothing; the person reads it over before it is saved. */
internal class LocalProviderImported(val name: String, val baseUrl: String, val apiKey: String, val model: String,
    val website: String = "", val notes: String = "", val models: List<LocalProviderModel> = emptyList()) {
    override fun toString() = "LocalProviderImported($name)"
}

/**
 * Reads a service out of what people already have of it: a CC Switch share link (`ccswitch://v1/import?...`),
 * the JSON CC Switch keeps for a Codex provider (`auth` + `config`, with its model catalogue), a plain JSON object,
 * or the lines of a Codex `config.toml` beside an `OPENAI_API_KEY`. Nothing is fetched and nothing is saved here.
 */
internal object LocalProviderImport {
    private const val LIMIT = 64 * 1024

    fun parse(text: String): LocalProviderImported? {
        val source = text.trim()
        if (source.isEmpty() || source.length > LIMIT) return null
        val found = link(source) ?: json(source) ?: lines(source) ?: return null
        // Only an address makes it a service; everything else can be typed in afterwards.
        val baseUrl = LocalProviderRules.baseUrl(found.baseUrl) ?: return null
        return LocalProviderImported(
            LocalProviderRules.name(found.name) ?: runCatching { java.net.URI(baseUrl).host }.getOrNull()?.take(40).orEmpty(),
            baseUrl, LocalProviderRules.apiKey(found.apiKey).orEmpty(), LocalProviderRules.model(found.model).orEmpty(),
            LocalProviderRules.website(found.website).orEmpty(), LocalProviderRules.notes(found.notes).orEmpty(),
            found.models.filter { it.valid }.distinctBy { it.id }.take(200))
    }

    private fun link(source: String): LocalProviderImported? {
        if (!source.startsWith("ccswitch://", ignoreCase = true)) return null
        val query = source.substringAfter('?', "").substringBefore('#')
        val fields = query.split('&').mapNotNull { pair ->
            val key = pair.substringBefore('=').lowercase()
            val value = runCatching { java.net.URLDecoder.decode(pair.substringAfter('=', ""), "UTF-8") }.getOrNull() ?: return@mapNotNull null
            key.takeIf(String::isNotEmpty)?.let { it to value }
        }.toMap()
        if (fields["resource"]?.lowercase() !in setOf(null, "provider")) return null
        // A link made for another tool carries that tool's address and wire format, which Codex cannot use.
        if (fields["app"]?.lowercase() !in setOf(null, "codex")) return null
        val embedded = fields["config"]?.let { encoded ->
            runCatching { String(java.util.Base64.getMimeDecoder().decode(encoded.replace('-', '+').replace('_', '/')), Charsets.UTF_8) }.getOrNull()
        }?.let { json(it) ?: lines(it) }
        return LocalProviderImported(fields["name"].orEmpty().ifBlank { embedded?.name.orEmpty() },
            fields["endpoint"].orEmpty().substringBefore(',').ifBlank { embedded?.baseUrl.orEmpty() },
            fields["apikey"].orEmpty().ifBlank { embedded?.apiKey.orEmpty() }, fields["model"].orEmpty().ifBlank { embedded?.model.orEmpty() },
            fields["homepage"].orEmpty().ifBlank { embedded?.website.orEmpty() }, fields["notes"].orEmpty().ifBlank { embedded?.notes.orEmpty() },
            embedded?.models.orEmpty())
    }

    private fun json(source: String): LocalProviderImported? {
        val root = runCatching { Json.parseToJsonElement(source) as? JsonObject }.getOrNull() ?: return null
        // CC Switch's own record: the provider around its settings, or the settings alone.
        val settings = (root["settings_config"] ?: root["settingsConfig"]) as? JsonObject ?: root
        val toml = settings.string("config").takeIf(String::isNotBlank)?.let(::lines)
        val auth = settings["auth"] as? JsonObject
        fun first(vararg keys: String) = keys.firstNotNullOfOrNull { key -> root.string(key).takeIf(String::isNotBlank) }.orEmpty()
        val catalogue = ((settings["modelCatalog"] as? JsonObject)?.get("models") as? JsonArray).orEmpty().mapNotNull { entry ->
            val o = entry as? JsonObject ?: return@mapNotNull null
            val id = o.string("model").takeIf { it.isNotEmpty() && LocalProviderRules.model(it) == it } ?: return@mapNotNull null
            LocalProviderModel.declared(id, o)
        }
        return LocalProviderImported(first("name").ifBlank { toml?.name.orEmpty() },
            first("baseUrl", "base_url", "endpoint", "apiBase", "api_base", "url").ifBlank { toml?.baseUrl.orEmpty() },
            auth?.string("OPENAI_API_KEY").orEmpty().ifBlank { first("apiKey", "api_key", "key", "OPENAI_API_KEY") },
            first("model").ifBlank { toml?.model.orEmpty() }, first("websiteUrl", "website_url", "website", "homepage"), first("notes"), catalogue)
    }

    /** `key = "value"` lines, wherever they stand: only the handful that describe a service are read. */
    private fun lines(source: String): LocalProviderImported? {
        var name = ""; var baseUrl = ""; var model = ""; var key = ""
        var table = ""
        for (raw in source.lineSequence()) {
            val line = raw.trim()
            if (line.startsWith("[")) { table = line.trim('[', ']', ' '); continue }
            val field = line.substringBefore('=').trim().trim('"').removePrefix("export ").trim()
            val value = line.substringAfter('=', "").trim().substringBefore(" #").trim().trim('"', '\'', ',')
            if (!line.contains('=') || value.isEmpty()) continue
            when {
                field == "base_url" && baseUrl.isEmpty() -> baseUrl = value
                field == "name" && table.startsWith("model_providers") && name.isEmpty() -> name = value
                field == "model" && table.isEmpty() && model.isEmpty() -> model = value
                field == "OPENAI_API_KEY" && key.isEmpty() -> key = value
            }
        }
        return if (baseUrl.isEmpty()) null else LocalProviderImported(name, baseUrl, key, model)
    }
}

/** Whether one model of a service answers the way Codex will ask it. */
internal sealed interface LocalProviderCheck {
    /** It began to answer; [millis] is how long the first of the answer took. */
    data class Answered(val millis: Long) : LocalProviderCheck
    data class Failed(val reason: String) : LocalProviderCheck
}

internal typealias LocalProviderModelChecker = suspend (LocalProviderModelRequest, String) -> LocalProviderCheck

/**
 * Asks a model for a word over the Responses interface, streamed, which is how Codex asks. A listed model is no
 * evidence that it answers there; this is. It spends a few tokens of the person's key, so it runs only when asked.
 */
internal class LocalProviderModelCheck(private val providers: LocalProviderStore, client: OkHttpClient = OkHttpClient()) {
    private val http = client.newBuilder().followRedirects(false).followSslRedirects(false)
        .callTimeout(40, TimeUnit.SECONDS).build()

    suspend fun check(input: LocalProviderModelRequest, model: String): LocalProviderCheck {
        val base = LocalProviderRules.baseUrl(input.baseUrl) ?: return LocalProviderCheck.Failed(LocalProviderModelProblem.Address.message)
        val secret = if (input.apiKey.isBlank() && input.providerId != null) providers.find(input.providerId)?.apiKey else input.apiKey
        val key = secret?.let(LocalProviderRules::apiKey) ?: return LocalProviderCheck.Failed(LocalProviderModelProblem.Key.message)
        val id = LocalProviderRules.model(model)?.takeIf(String::isNotEmpty) ?: return LocalProviderCheck.Failed("请先选择要测试的模型。")
        val endpoint = "$base/responses".toHttpUrlOrNull() ?: return LocalProviderCheck.Failed(LocalProviderModelProblem.Address.message)
        val body = buildJsonObject {
            put("model", id); put("input", "Reply with the single word: ok"); put("stream", true); put("store", false)
        }.toString().toRequestBody("application/json".toMediaType())
        val builder = Request.Builder().url(endpoint).header("Authorization", "Bearer $key").header("Accept", "text/event-stream")
        input.headers.forEach { builder.header(it.name, it.value) }
        val started = System.nanoTime()
        return suspendCancellableCoroutine { continuation ->
            val call = http.newCall(builder.post(body).build())
            continuation.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    continuation.resume(LocalProviderCheck.Failed(if (e is java.io.InterruptedIOException) "模型在 40 秒内没有开始回答。" else LocalProviderModelProblem.Network.message))
                }
                override fun onResponse(call: Call, response: Response) {
                    continuation.resume(response.use { read(it, started) })
                }
            })
        }
    }

    companion object {
        internal fun read(response: Response, started: Long): LocalProviderCheck = when {
            response.code == 401 || response.code == 403 -> LocalProviderCheck.Failed(LocalProviderModelProblem.Authentication.message)
            response.code in 300..399 -> LocalProviderCheck.Failed(LocalProviderModelProblem.Redirect.message)
            response.code == 404 || response.code == 405 -> LocalProviderCheck.Failed("这个地址没有 Responses 接口（/responses），Codex 无法使用它。")
            response.code == 429 -> LocalProviderCheck.Failed(LocalProviderModelProblem.RateLimited.message)
            !response.isSuccessful -> LocalProviderCheck.Failed(said(response)?.let { "服务拒绝了请求（${response.code}）：$it" } ?: "服务返回了错误（${response.code}）。")
            else -> try {
                // The first bytes of a stream are the answer beginning; an error can still arrive as its first event.
                val source = response.body?.source()
                val first = source?.readUtf8Line().orEmpty() + "\n" + source?.readUtf8Line().orEmpty()
                val millis = (System.nanoTime() - started) / 1_000_000
                if (first.contains("\"error\"") && !first.contains("response.")) LocalProviderCheck.Failed("服务返回了错误：" + first.replace('\n', ' ').take(160))
                else if (first.isBlank()) LocalProviderCheck.Failed("服务没有返回任何内容。")
                else LocalProviderCheck.Answered(millis)
            } catch (_: IOException) { LocalProviderCheck.Failed(LocalProviderModelProblem.Network.message) }
        }
        /** The service's own words for a refusal, bounded and without markup. */
        private fun said(response: Response): String? = runCatching {
            val source = response.body?.source() ?: return null
            source.request(8 * 1024)
            val text = source.buffer.clone().readUtf8(minOf(source.buffer.size, 8L * 1024))
            val o = Json.parseToJsonElement(text) as? JsonObject
            val error = o?.get("error")
            ((error as? JsonObject)?.string("message") ?: (error as? JsonPrimitive)?.contentOrNull ?: o?.string("message"))
                ?.filterNot(Char::isISOControl)?.take(160)?.takeIf(String::isNotBlank)
        }.getOrNull()
    }
}
