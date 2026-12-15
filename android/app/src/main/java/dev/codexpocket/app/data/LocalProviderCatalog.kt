package dev.codexpocket.app.data

import kotlinx.serialization.json.*

/**
 * A configured model, kept the way CC Switch keeps a row of its model catalogue: the id the service knows it by,
 * the name shown for it, how much it can read, whether it takes pictures and which reasoning efforts it accepts.
 * Null capabilities mean neither the service nor the person has said.
 */
internal data class LocalProviderModel(
    val id: String,
    val efforts: List<String>? = null,
    val defaultEffort: String? = null,
    val images: Boolean? = null,
    /** The person said whether it takes pictures: what a service declares later does not undo that. */
    val imagesChosen: Boolean = false,
    val displayName: String? = null,
    val contextWindow: Long? = null,
) {
    val label: String get() = displayName?.takeIf(String::isNotBlank) ?: id
    fun native(defaultModel: String) = NativeModel(id, id, label, "", efforts.orEmpty(), defaultEffort.orEmpty(), images == true, id == defaultModel)
    fun json() = buildJsonObject {
        put("id", id)
        efforts?.let { put("efforts", JsonArray(it.map(::JsonPrimitive))) }
        defaultEffort?.let { put("defaultEffort", it) }
        images?.let { put("images", it) }
        if (imagesChosen) put("imagesChosen", true)
        displayName?.let { put("displayName", it) }
        contextWindow?.let { put("contextWindow", it) }
    }
    /** New declarations replace old capabilities; absent fields, and what the person set by hand, are left as they are. */
    fun refreshed(declared: LocalProviderModel?) = if (declared == null) this else copy(
        efforts = declared.efforts ?: efforts,
        defaultEffort = declared.defaultEffort ?: defaultEffort?.takeIf { declared.efforts == null || it in declared.efforts },
        images = if (imagesChosen) images else declared.images ?: images,
        displayName = displayName ?: declared.displayName,
        contextWindow = contextWindow ?: declared.contextWindow,
    )
    /** The person's own word on pictures. */
    fun withImages(value: Boolean) = copy(images = value, imagesChosen = true)
    /** Whether everything about it could be saved as it is. */
    val valid: Boolean get() = id.isNotBlank() && LocalProviderRules.model(id) == id &&
        efforts?.any { it !in effortOptions(id) } != true && (defaultEffort == null || defaultEffort in efforts.orEmpty()) &&
        (displayName == null || displayName(displayName) == displayName) && (contextWindow == null || contextWindow in CONTEXT)

    companion object {
        val EFFORTS = listOf("none", "minimal", "low", "medium", "high", "xhigh", "max")
        private val gpt63Efforts = EFFORTS + PersistentEffort
        fun effortOptions(id: String) = if (isGpt63(id)) gpt63Efforts else EFFORTS
        /** Tokens. Below a thousand is a typing mistake, above ten million is not a model. */
        val CONTEXT = 1_000L..10_000_000L
        fun displayName(value: String): String? = value.trim().takeIf { it.length in 1..60 && it.none(Char::isISOControl) }
        /** "400000", "400k", "1m" and "1.5M" all say a size in tokens. */
        fun contextWindow(value: String): Long? {
            val text = value.trim().lowercase().replace(",", "").replace("_", "")
            val scale = when { text.endsWith("k") -> 1_000.0; text.endsWith("m") -> 1_000_000.0; else -> 1.0 }
            val number = text.trimEnd('k', 'm').toDoubleOrNull()?.takeIf { it.isFinite() && it > 0 } ?: return null
            return (number * scale).toLong().takeIf { it in CONTEXT }
        }
        /** 400000 reads "400K", 1050000 reads "1.05M". */
        fun contextLabel(tokens: Long): String = when {
            tokens >= 1_000_000 -> trimmed(tokens / 1_000_000.0) + "M"
            tokens >= 1_000 -> trimmed(tokens / 1_000.0) + "K"
            else -> tokens.toString()
        }
        private fun trimmed(value: Double) = String.format(java.util.Locale.ROOT, "%.2f", value).trimEnd('0').trimEnd('.')

        fun initial(model: String) = model.takeIf(String::isNotBlank)?.let { listOf(LocalProviderModel(it)) }.orEmpty()
        fun from(o: JsonObject): LocalProviderModel? {
            val id = o.string("id").takeIf { it.isNotEmpty() && LocalProviderRules.model(it) == it } ?: return null
            val efforts = (o["efforts"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }
                ?.filter { it in effortOptions(id) }?.distinct()
            val images = (o["images"] as? JsonPrimitive)?.booleanOrNull
            return LocalProviderModel(id, efforts, o.string("defaultEffort").takeIf { it in efforts.orEmpty() }, images,
                images != null && (o["imagesChosen"] as? JsonPrimitive)?.booleanOrNull == true,
                o.string("displayName").let(::displayName), (o["contextWindow"] as? JsonPrimitive)?.longOrNull?.takeIf { it in CONTEXT })
        }
        fun configured(o: JsonObject, defaultModel: String): List<LocalProviderModel> =
            (o["enabledModels"] as? JsonArray)?.mapNotNull { (it as? JsonObject)?.let(::from) }
                ?.distinctBy { it.id } ?: initial(defaultModel)

        /** What one entry of a service's model list says about the model. Services name these things in several ways. */
        fun declared(id: String, o: JsonObject): LocalProviderModel {
            val raw = o["supportedReasoningEfforts"] ?: o["supported_reasoning_efforts"] ?: o["supported_reasoning_levels"] ?: o["reasoning_efforts"]
                ?: o["reasoningLevels"]
            val efforts = (raw as? JsonArray)?.mapNotNull { entry ->
                (entry as? JsonPrimitive)?.contentOrNull ?: (entry as? JsonObject)?.let {
                    it.string("reasoningEffort", it.string("reasoning_effort", it.string("effort"))).takeIf(String::isNotBlank)
                }
            }?.filter { it in effortOptions(id) }?.distinct()
            val default = o.string("defaultReasoningEffort", o.string("default_reasoning_effort", o.string("default_reasoning_level", o.string("defaultReasoningLevel"))))
            val modalities = (o["inputModalities"] ?: o["input_modalities"] ?: (o["architecture"] as? JsonObject)?.get("input_modalities")) as? JsonArray
            val name = sequenceOf("display_name", "displayName", "name").map { o.string(it) }.firstOrNull { it.isNotBlank() && it != id }?.let(::displayName)
            val context = sequenceOf("context_window", "contextWindow", "context_length", "max_context_length")
                .mapNotNull { (o[it] as? JsonPrimitive)?.longOrNull }.firstOrNull { it in CONTEXT }
            return LocalProviderModel(id, efforts, default.takeIf { it in efforts.orEmpty() }, modalities?.any { it == JsonPrimitive("image") },
                displayName = name, contextWindow = context)
        }
    }
}
