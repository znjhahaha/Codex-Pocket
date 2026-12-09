package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

/** An MCP tool about to run: what the phone says of it, and the only answers it gives. */
class McpConsentTest {
    /** As Codex 0.175 sent it for the Playwright server on 2026-12-09. */
    private val toolCall = """{"threadId":"t","turnId":"u","serverName":"playwright","environmentId":null,"mode":"form",
        "_meta":{"codex_approval_kind":"mcp_tool_call","persist":["session","always"],"tool_name":"browser_navigate",
            "tool_annotations":{"readOnlyHint":false,"destructiveHint":true,"openWorldHint":true},"tool_description":"Navigate to a URL",
            "tool_params":{"url":"about:blank"},"tool_params_display":[{"name":"url","value":"about:blank","display_name":"url"}]},
        "message":"Allow the playwright MCP server to run tool \"browser_navigate\"?","requestedSchema":{"type":"object","properties":{}}}"""
    private fun params(change: (MutableMap<String, JsonElement>) -> Unit = {}) =
        JsonObject(pocketJson.parseToJsonElement(toolCall).jsonObject.toMutableMap().also(change))
    private fun meta(change: (MutableMap<String, JsonElement>) -> Unit) = params { it["_meta"] = JsonObject(it.getValue("_meta").jsonObject.toMutableMap().also(change)) }

    @Test fun aToolCallIsNamedWithWhatItIsGivenAndMayBeAllowedOnceOrForTheConversation() {
        val consent = McpConsent.of(PendingApproval("r", JsonPrimitive("token"), McpConsent.METHOD, params()))!!
        assertEquals("playwright · browser_navigate", consent.target)
        assertEquals("Navigate to a URL", consent.description)
        assertEquals(listOf("url" to "about:blank"), consent.arguments)
        assertTrue(consent.simple && consent.session && consent.destructive && !consent.readOnly)
        assertEquals("""{"action":"accept","content":{}}""", McpConsent.allow().toString())
        assertEquals("""{"action":"accept","content":{},"_meta":{"persist":"session"}}""", McpConsent.allow(forConversation = true).toString())
        assertEquals("""{"action":"decline"}""", McpConsent.refuse().toString())
        assertNull(McpConsent.of(PendingApproval("r", JsonPrimitive("token"), "item/fileChange/requestApproval", params())))
    }

    @Test fun rememberingIsOfferedOnlyWhereTheRequestOffersItForTheConversation() {
        assertFalse(McpConsent.of(meta { it.remove("persist") }).session)
        assertFalse(McpConsent.of(meta { it["persist"] = JsonPrimitive("always") }).session)
        assertTrue(McpConsent.of(meta { it["persist"] = JsonPrimitive("session") }).session)
    }

    @Test fun aFormAPageOrASignInIsNotAYesOrNo() {
        val form = params { it["requestedSchema"] = pocketJson.parseToJsonElement("""{"type":"object","properties":{"password":{"type":"string"}},"required":["password"]}""") }
        val page = params { it["mode"] = JsonPrimitive("url") }
        val signIn = meta { it["codex_approval_kind"] = JsonPrimitive("browser_auth") }
        val widget = meta { it["openai/elicitation"] = JsonObject(emptyMap()) }
        val unnamed = params { it["serverName"] = JsonPrimitive("") }
        for (request in listOf(form, page, signIn, widget, unnamed)) McpConsent.of(request).let { assertFalse("$request", it.simple || it.session) }
    }

    @Test fun argumentsAreShownAsCodexOrdersThemAndNeverAtFullLength() {
        val plain = McpConsent.of(meta { it.remove("tool_params_display"); it["tool_params"] = pocketJson.parseToJsonElement("""{"path":"a.txt","lines":[1,2],"text":"${"x".repeat(900)}"}""") })
        assertEquals(listOf("path", "lines", "text"), plain.arguments.map { it.first })
        assertEquals("[1,2]", plain.arguments[1].second)
        assertEquals(601, plain.arguments[2].second.length)
        val app = McpConsent.of(params { it["serverName"] = JsonPrimitive("node_repl"); it["message"] = JsonPrimitive("允许访问 Chrome？")
            it["_meta"] = pocketJson.parseToJsonElement("""{"codex_approval_kind":"mcp_tool_call","connector_id":"computer-use","tool_name":"get_app","tool_params":{}}""") })
        assertTrue(app.simple && !app.session && app.arguments.isEmpty())
        assertEquals("允许访问 Chrome？", app.message)
    }
}
