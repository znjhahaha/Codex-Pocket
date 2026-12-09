package dev.codexpocket.app.data

import dev.codexpocket.wire.WireException
import java.net.InetAddress
import java.net.Proxy
import java.net.URI
import java.util.Base64
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.serialization.json.*
import okhttp3.Dns
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import okio.ByteString.Companion.toByteString
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

/** The phone's side of a preview: a real HTTP client and WebSocket against the proxy, a computer that is scripted. */
class PreviewProxyTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val calls = CopyOnWriteArrayList<Pair<String, JsonObject>>()
    private val toPage = Channel<JsonObject>(Channel.UNLIMITED)
    private val fromPage = CopyOnWriteArrayList<JsonObject>()
    private var opens = 0
    @Volatile private var lost = false
    @Volatile private var offline = false
    private val big = ByteArray(7_000_000) { (it % 251).toByte() }

    /** The computer: `preview/…` answered the way the helper answers them. */
    private suspend fun computer(method: String, params: JsonObject, timeout: Long): JsonObject {
        calls += method to params
        if (offline) throw WireException("offline", "Tunnel is offline")
        if (method != "preview/open" && lost) { lost = false; throw WireException("not_found", "Remote request failed") }
        return when (method) {
            "preview/open" -> buildJsonObject { put("previewId", "preview-${++opens}"); put("port", params.number("port")); put("title", "商店"); put("path", "/") }
            "preview/http" -> when (params.string("path").substringBefore('?')) {
                "/" -> buildJsonObject { put("status", 200); put("headers", headers("content-type" to "text/html; charset=utf-8", "content-length" to "999",
                    "set-cookie" to "sid=1; Path=/; Domain=localhost; Secure; HttpOnly")); put("text", "<html>你好</html>") }
                "/cookies" -> buildJsonObject {
                    put("status", 200)
                    put("headers", headers(
                        "set-cookie" to "domain=chosen; Domain = localhost; Path=/; SameSite=Lax",
                        "set-cookie" to "sid=1; doMAIN = .localhost; Secure; Path=/; Max-Age=60; HttpOnly",
                    ))
                }
                "/logo.png" -> buildJsonObject { put("status", 200); put("headers", headers("content-type" to "image/png")); put("base64", Base64.getEncoder().encodeToString(byteArrayOf(-119, 80, 78, 71))) }
                "/echo" -> buildJsonObject { put("status", 201); put("headers", headers("content-type" to "text/plain"))
                    put("text", params.string("method") + "|" + String(Base64.getDecoder().decode(params.string("body"))) + "|" +
                        params.array("headers").joinToString(";") { it.jsonArray[0].jsonPrimitive.content.lowercase() + "=" + it.jsonArray[1].jsonPrimitive.content }) }
                "/big" -> buildJsonObject { put("status", 200); put("headers", headers("content-type" to "application/octet-stream")); put("totalBytes", big.size)
                    put("base64", Base64.getEncoder().encodeToString(big.copyOf(3_000_000))); put("bodyId", "body-1") }
                else -> buildJsonObject { put("status", 404); put("headers", headers("content-type" to "text/plain")); put("text", "missing") }
            }
            "preview/body" -> { val offset = params.number("offset").toInt(); val end = minOf(big.size, offset + 3_000_000)
                buildJsonObject { put("base64", Base64.getEncoder().encodeToString(big.copyOfRange(offset, end))); put("offset", offset); put("eof", end == big.size) } }
            "preview/ws/open" -> buildJsonObject { put("socketId", "socket-1"); put("protocol", "vite-hmr") }
            "preview/ws/send" -> { fromPage += params; if (params.string("text") == "ping") toPage.send(buildJsonObject { put("messages", buildJsonArray { add(buildJsonObject { put("text", "pong") }) }) }); buildJsonObject {} }
            "preview/ws/read" -> withTimeoutOrNull(params.number("waitMillis").coerceAtMost(2_000)) { toPage.receive() } ?: buildJsonObject { put("messages", buildJsonArray {}) }
            "preview/ws/close" -> { toPage.send(buildJsonObject { put("messages", buildJsonArray {}); put("closed", buildJsonObject { put("code", 1000) }) }); buildJsonObject {} }
            else -> buildJsonObject {}
        }
    }
    private fun headers(vararg pairs: Pair<String, String>) = buildJsonArray { pairs.forEach { (name, value) -> add(buildJsonArray { add(name); add(value) }) } }
    private val proxy = PreviewProxy(5173, ::computer, scope)
    // Test the real socket and Host header; Chromium, not JVM DNS, resolves .localhost names in production.
    private val http = OkHttpClient.Builder().proxy(Proxy.NO_PROXY)
        .dns(object : Dns { override fun lookup(hostname: String) = listOf(InetAddress.getByName("127.0.0.1")) })
        .readTimeout(20, TimeUnit.SECONDS).build()
    private fun get(path: String, agent: String = "Mozilla/5.0 (Linux; Android 15) Chrome/130" + proxy.agentSuffix, edit: Request.Builder.() -> Unit = {}): Response =
        http.newCall(Request.Builder().url(proxy.origin + path).header("User-Agent", agent).apply(edit).build()).execute()

    @After fun stop() { proxy.close(); scope.cancel() }

    @Test fun aPageIsFetchedThroughTheComputerAndOnlyByTheWebViewThatWasGivenTheSecret() = runBlocking {
        proxy.open()
        assertEquals("商店", proxy.title)
        get("/").use { response ->
            assertEquals(200, response.code)
            assertEquals("<html>你好</html>", response.body!!.string())
            assertEquals("text/html; charset=utf-8", response.header("Content-Type"))
            // A cookie pinned to the computer's name would be dropped by the WebView; it is kept for this address instead.
            assertEquals("sid=1; Path=/; HttpOnly", response.header("Set-Cookie"))
        }
        get("/logo.png").use { assertArrayEquals(byteArrayOf(-119, 80, 78, 71), it.body!!.bytes()) }
        get("/nothing").use { assertEquals(404, it.code) }
        // Another app that finds the port has no secret, and reaches nothing.
        val before = calls.size
        get("/", agent = "curl/8").use { assertEquals(403, it.code) }
        get("/", agent = "Mozilla/5.0 PocketPreview/000000").use { assertEquals(403, it.code) }
        assertEquals(before, calls.size)
    }

    @Test fun everyNewPreviewGetsItsOwnCookieHostEvenOnTheSameComputerPort() {
        PreviewProxy(5173, ::computer, scope).use { other ->
            val first = URI(proxy.origin)
            val second = URI(other.origin)
            assertEquals("http", first.scheme)
            assertEquals(proxy.localPort, first.port)
            assertTrue(first.host.matches(Regex("preview-[a-f0-9-]+\\.localhost")))
            assertTrue(second.host.matches(Regex("preview-[a-f0-9-]+\\.localhost")))
            assertNotEquals(first.host, second.host)
            assertFalse(proxy.secret in first.host)
        }
    }

    @Test fun theSecretDoesNotPermitAnAliasForTheCookieHost() = runBlocking {
        proxy.open()
        val before = calls.size
        get("/") { header("Host", "127.0.0.1:${proxy.localPort}") }.use { assertEquals(403, it.code) }
        assertEquals(before, calls.size)
    }

    @Test fun theCookieHostIsServedOnBothAddressesChromiumCanResolve() = runBlocking {
        proxy.open()
        val ipv6 = Request.Builder().url("http://[::1]:${proxy.localPort}/")
            .header("Host", URI(proxy.origin).rawAuthority).header("User-Agent", "Chrome" + proxy.agentSuffix).build()
        http.newCall(ipv6).execute().use { assertEquals(200, it.code) }
        get("/").use { assertEquals(200, it.code) }
    }

    @Test fun responseCookiesAreHostOnlyWithoutChangingTheirNamesOrHttpLoginAttributes() = runBlocking {
        proxy.open()
        get("/cookies").use { response ->
            assertEquals(listOf(
                "domain=chosen; Path=/; SameSite=Lax",
                "sid=1; Path=/; Max-Age=60; HttpOnly",
            ), response.headers("Set-Cookie"))
        }
    }

    @Test fun aRequestKeepsItsMethodBodyAndHeadersButNotTheSecretOrThePhonesAddress() = runBlocking {
        proxy.open()
        val seen = get("/echo?x=1") { post("名字=值".toRequestBody("application/x-www-form-urlencoded".toMediaType())); header("X-Kept", "yes"); header("Cookie", "sid=1") }
            .use { assertEquals(201, it.code); it.body!!.string() }
        assertTrue(seen, seen.startsWith("POST|名字=值|"))
        assertTrue(seen, "x-kept=yes" in seen && "cookie=sid=1" in seen)
        assertTrue(seen, "user-agent=Mozilla/5.0 (Linux; Android 15) Chrome/130" in seen)
        assertFalse(seen, proxy.secret in seen || "PocketPreview" in seen || "host=" in seen || "accept-encoding" in seen || "content-length" in seen)
        assertEquals("/echo?x=1", calls.last { it.first == "preview/http" }.second.string("path"))
    }

    @Test fun aLargeBodyIsPutTogetherFromItsPartsAndALostPreviewIsOpenedAgainByItself() = runBlocking {
        proxy.open()
        get("/big").use { assertArrayEquals(big, it.body!!.bytes()) }
        assertEquals(listOf(3_000_000L, 6_000_000L), calls.filter { it.first == "preview/body" }.map { it.second.number("offset") })
        // The computer was restarted or the preview sat idle: the page does not notice.
        val origin = proxy.origin
        lost = true
        get("/").use { assertEquals(200, it.code) }
        assertEquals(origin, proxy.origin)
        assertEquals(2, opens)
        assertEquals("preview-2", calls.last { it.first == "preview/http" }.second.string("previewId"))
        // With no connection the page is told so in words, and the proxy goes on serving.
        offline = true
        get("/").use { assertEquals(502, it.code); assertEquals(PreviewProxy.OFFLINE, it.body!!.string()) }
        offline = false
        get("/").use { assertEquals(200, it.code) }
    }

    @Test fun aWebSocketCarriesHotReloadBothWays() = runBlocking {
        proxy.open()
        val received = Channel<String>(Channel.UNLIMITED)
        val closed = CompletableDeferred<Int>()
        val opened = CompletableDeferred<Response>()
        val socket = http.newWebSocket(Request.Builder().url(proxy.origin.replaceFirst("http:", "ws:") + "/hmr?token=abc")
            .header("User-Agent", "Chrome" + proxy.agentSuffix).header("Sec-WebSocket-Protocol", "vite-hmr").build(), object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) { opened.complete(response) }
            override fun onMessage(webSocket: WebSocket, text: String) { received.trySend(text) }
            override fun onMessage(webSocket: WebSocket, bytes: ByteString) { received.trySend("bytes:" + bytes.hex()) }
            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { closed.complete(code); webSocket.close(1000, null) }
            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) { opened.completeExceptionally(t); closed.completeExceptionally(t) }
        })
        assertEquals("vite-hmr", withTimeout(10_000) { opened.await() }.header("Sec-WebSocket-Protocol"))
        val open = calls.first { it.first == "preview/ws/open" }.second
        assertEquals("/hmr?token=abc", open.string("path"))
        assertEquals(listOf("vite-hmr"), open.array("protocols").map { it.jsonPrimitive.content })
        // The server speaks first, and at once.
        toPage.send(buildJsonObject { put("messages", buildJsonArray { add(buildJsonObject { put("text", "{\"type\":\"connected\"}") }); add(buildJsonObject { put("base64", "AP8H") }) }) })
        assertEquals("{\"type\":\"connected\"}", withTimeout(10_000) { received.receive() })
        assertEquals("bytes:00ff07", withTimeout(10_000) { received.receive() })
        // The page speaks; text and bytes keep their kind, and a long message is one message.
        socket.send("ping")
        assertEquals("pong", withTimeout(10_000) { received.receive() })
        socket.send(byteArrayOf(1, 2, 3).toByteString())
        val long = "更新".repeat(40_000)
        socket.send(long)
        withTimeout(10_000) { while (fromPage.size < 3) delay(20) }
        assertEquals("ping", fromPage[0].string("text"))
        assertEquals("AQID", fromPage[1].string("base64"))
        assertEquals(long, fromPage[2].string("text"))
        // The server closing closes the page's socket.
        toPage.send(buildJsonObject { put("messages", buildJsonArray {}); put("closed", buildJsonObject { put("code", 1001) }) })
        assertEquals(1001, withTimeout(10_000) { closed.await() })
    }

    @Test fun onlyNumbersThatArePortsAreOffered() {
        assertEquals(5173, PreviewProxy.validPort(" 5173 "))
        for (text in listOf("", "0", "65536", "-1", "abc", "51 73", "5173/")) assertNull(text, PreviewProxy.validPort(text))
    }
}
