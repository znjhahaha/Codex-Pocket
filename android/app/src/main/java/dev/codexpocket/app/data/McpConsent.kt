package dev.codexpocket.app.data

import kotlinx.serialization.json.*

/**
 * What an MCP server asks through Codex before one of its tools runs (`mcpServer/elicitation/request`), in the
 * reader's words. Codex 0.175 sends a message, an empty form and, in `_meta`, the tool, its arguments and whether
 * the answer may be remembered. Only that kind, a yes or no, is [simple]: a phone can allow it. A request with fields
 * to fill in, a page to open or a sign-in can only be turned down here; the computer's helper holds the same line
 * (`crates/agent/src/mcp_consent.rs`), so this is what is offered, not what is enforced.
 */
data class McpConsent(
    val server: String,
    val tool: String,
    val description: String,
    val message: String,
    /** The tool's arguments as Codex would show them: a name and a value, in its order. */
    val arguments: List<Pair<String, String>>,
    val simple: Boolean,
    /** The request offers to stop asking for this tool for the rest of the conversation. */
    val session: Boolean,
    /** The tool says of itself that it may change or delete things. */
    val destructive: Boolean,
    val readOnly: Boolean,
) {
    /** The server and its tool as one line: `playwright · browser_navigate`. */
    val target: String get() = listOf(server, tool).filter(String::isNotBlank).joinToString(" · ")

    companion object {
        const val METHOD = "mcpServer/elicitation/request"
        /** A helper that says this takes the answer; an older one forwards the request and cannot. */
        const val CAPABILITY = "approvals.mcpConsent.v1"
        private const val MAX_ARGUMENTS = 24
        private const val MAX_VALUE = 600

        fun of(approval: PendingApproval): McpConsent? = if (approval.method == METHOD) of(approval.params) else null

        fun of(params: JsonObject): McpConsent {
            val meta = params.obj("_meta")
            val schema = params.obj("requestedSchema")
            val required = schema["required"]
            val simple = params.string("mode") == "form" && params.string("serverName").let { it.isNotEmpty() && it.length <= 256 } &&
                params.string("message").let { it.isNotBlank() && it.length <= 16384 } && schema.string("type") == "object" &&
                (schema["properties"] as? JsonObject)?.isEmpty() == true &&
                (required == null || required is JsonNull || (required as? JsonArray)?.isEmpty() == true) &&
                meta.string("codex_approval_kind") !in setOf("browser_auth", "browser_email_otp") && "openai/elicitation" !in meta
            val persist = meta["persist"]
            val session = simple && when (persist) {
                is JsonArray -> persist.any { (it as? JsonPrimitive)?.takeIf(JsonPrimitive::isString)?.content == "session" }
                is JsonPrimitive -> persist.isString && persist.content == "session"
                else -> false
            }
            val annotations = meta.obj("tool_annotations")
            fun words(value: JsonElement?): String = when (value) {
                null, is JsonNull -> ""
                is JsonPrimitive -> value.content
                else -> value.toString()
            }.filterNot { it.isISOControl() && it != '\n' }.trim().let { if (it.length > MAX_VALUE) it.take(MAX_VALUE) + "…" else it }
            val shown = meta.array("tool_params_display").mapNotNull { entry ->
                val row = entry as? JsonObject ?: return@mapNotNull null
                val name = row.string("display_name").ifBlank { row.string("name") }.trim().take(80)
                if (name.isBlank()) null else name to words(row["value"])
            }
            val arguments = shown.ifEmpty { (meta["tool_params"] as? JsonObject)?.map { (name, value) -> name.take(80) to words(value) }.orEmpty() }
            return McpConsent(params.string("serverName").trim().take(120), meta.string("tool_name").trim().take(160),
                meta.string("tool_description").trim().take(400), params.string("message").trim().take(2000),
                arguments.take(MAX_ARGUMENTS), simple, session, annotations.flag("destructiveHint"), annotations.flag("readOnlyHint"))
        }

        /** Yes, this once; or yes and do not ask again in this conversation. Never "always": that changes the computer's settings. */
        fun allow(forConversation: Boolean = false): JsonObject = buildJsonObject {
            put("action", "accept")
            put("content", JsonObject(emptyMap()))
            if (forConversation) put("_meta", buildJsonObject { put("persist", "session") })
        }

        fun refuse(): JsonObject = buildJsonObject { put("action", "decline") }
    }
}
