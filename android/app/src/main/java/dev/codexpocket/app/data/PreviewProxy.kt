package dev.codexpocket.app.data

import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.InputStream
import java.io.OutputStream
import java.net.BindException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit
import kotlinx.serialization.json.*

/**
 * A page on the computer, served to this phone's own WebView. The WebView talks plain HTTP and WebSocket to a port
 * on this phone's loopback addresses; every request is carried to the computer as a `preview/…` request inside
 * the paired connection, and the computer speaks to its dev server. Each proxy has its own cookie host. Only
 * requests for that host with [secret] in the User-Agent reach the computer.
 */
internal class PreviewProxy(
    /** The computer's port being looked at. */
    val port: Int,
    /** `preview/…` on the current connection to the same computer; throws when there is none. */
    private val call: suspend (method: String, params: JsonObject, timeoutMillis: Long) -> JsonObject,
    scope: CoroutineScope,
) : Closeable {
    private val servers = listenOnLoopback()
    private val jobs = CoroutineScope(scope.coroutineContext + SupervisorJob(scope.coroutineContext[Job]) + Dispatchers.IO)
    private val clients = ConcurrentHashMap.newKeySet<Socket>()
    /** The WebView opens six connections a host; the paired connection takes sixteen requests at a time for everything. */
    private val requests = Semaphore(6)
    private val sockets = Semaphore(3)
    @Volatile private var previewId: String? = null
    private val opening = Mutex()
    val secret: String = ByteArray(18).also(SecureRandom()::nextBytes).joinToString("") { "%02x".format(it.toInt() and 255) }
    val localPort: Int = servers.first().localPort
    // Cookies ignore the port. A single label directly under .localhost also prevents sharing via Domain=localhost.
    // Keep the host for reconnects within this proxy, but never reuse it for another preview, even on the same port.
    val localHost = "preview-${UUID.randomUUID()}.localhost"
    private val authority = "$localHost:$localPort"
    val origin = "http://$authority"
    /** What the WebView adds to its User-Agent; the computer's server never sees it. */
    val agentSuffix: String get() = " PocketPreview/$secret"
    /** The page's title and first path, once the computer has agreed to the port. */
    @Volatile var title: String? = null
        private set
    @Volatile var startPath: String = "/"
        private set

    /** Ask the computer for the port. Fails with the computer's own refusal: not allowed, nothing there, not a page. */
    suspend fun open() { ensure(force = true) }

    private suspend fun ensure(force: Boolean = false): String = opening.withLock {
        previewId?.takeUnless { force }?.let { return@withLock it }
        val reply = call("preview/open", buildJsonObject { put("port", port) }, 15_000)
        title = reply.string("title").takeIf(String::isNotBlank)
        startPath = reply.string("path").takeIf { it.startsWith("/") } ?: "/"
        reply.string("previewId").also { require(it.isNotBlank()); previewId = it }
    }

    /** A request on the preview; one that finds it gone (the computer restarted, it sat idle) opens it again once. */
    private suspend fun preview(method: String, params: JsonObject, timeoutMillis: Long = 40_000): JsonObject {
        val id = ensure()
        return try { call(method, JsonObject(params + ("previewId" to JsonPrimitive(id))), timeoutMillis) }
        catch (failure: dev.codexpocket.wire.WireException) {
            if (failure.code != "not_found") throw failure
            previewId = null
            call(method, JsonObject(params + ("previewId" to JsonPrimitive(ensure()))), timeoutMillis)
        }
    }

    init {
        for (server in servers) {
            jobs.launch {
                while (isActive && !server.isClosed) {
                    val client = try { server.accept() } catch (_: Exception) { break }
                    clients += client
                    launch { try { serve(client) } catch (_: Exception) { } finally { clients -= client; runCatching { client.close() } } }
                }
            }
        }
    }

    private class Head(val method: String, val target: String, val headers: List<Pair<String, String>>) {
        fun header(name: String) = headers.firstOrNull { it.first.equals(name, ignoreCase = true) }?.second
    }

    private fun line(input: InputStream, limit: Int): String? {
        val bytes = ByteArrayOutputStream()
        while (true) {
            val b = input.read()
            if (b < 0) return if (bytes.size() == 0) null else throw IllegalStateException("truncated")
            if (b == '\n'.code) break
            if (bytes.size() >= limit) throw IllegalStateException("line too long")
            bytes.write(b)
        }
        return bytes.toString(Charsets.ISO_8859_1.name()).trimEnd('\r')
    }
    private fun head(input: InputStream): Head? {
        val first = line(input, 16_384) ?: return null
        val parts = first.split(' ')
        if (parts.size != 3 || !parts[2].startsWith("HTTP/1.")) throw IllegalStateException("request line")
        val headers = mutableListOf<Pair<String, String>>()
        var total = 0
        while (true) {
            val next = line(input, 16_384) ?: throw IllegalStateException("truncated")
            if (next.isEmpty()) break
            total += next.length
            if (total > 64 * 1024 || headers.size >= 96) throw IllegalStateException("headers too large")
            val colon = next.indexOf(':')
            if (colon <= 0) throw IllegalStateException("header")
            headers += next.substring(0, colon).trim() to next.substring(colon + 1).trim()
        }
        return Head(parts[0], parts[1], headers)
    }

    private fun reply(output: OutputStream, status: Int, headers: List<Pair<String, String>>, body: ByteArray, withBody: Boolean = true) {
        val text = StringBuilder("HTTP/1.1 $status ${reason(status)}\r\n")
        headers.forEach { (name, value) -> text.append(name).append(": ").append(value.replace("\r", "").replace("\n", "")).append("\r\n") }
        text.append("Content-Length: ").append(body.size).append("\r\nConnection: keep-alive\r\n\r\n")
        output.write(text.toString().toByteArray(Charsets.ISO_8859_1))
        if (withBody) output.write(body)
        output.flush()
    }
    private fun plain(output: OutputStream, status: Int, message: String) =
        reply(output, status, listOf("Content-Type" to "text/plain; charset=utf-8", "Cache-Control" to "no-store"), message.toByteArray())

    private suspend fun serve(client: Socket) {
        client.tcpNoDelay = true
        val input = BufferedInputStream(client.getInputStream(), 16_384)
        val output = client.getOutputStream()
        while (true) {
            val head = try { head(input) ?: return } catch (_: IllegalStateException) { plain(output, 400, "Bad request"); return }
            val agent = head.header("User-Agent").orEmpty()
            if (agentSuffix.trim() !in agent || !authority.equals(head.header("Host"), ignoreCase = true)) {
                plain(output, 403, "This preview belongs to Codex Pocket."); return
            }
            if (!head.target.startsWith("/")) { plain(output, 400, "Bad request"); return }
            if (head.header("Transfer-Encoding") != null) { plain(output, 411, "Length required"); return }
            val length = head.header("Content-Length")?.toIntOrNull() ?: 0
            if (length !in 0..MAX_BODY) { plain(output, 413, "Too large"); return }
            val body = ByteArray(length)
            var read = 0
            while (read < length) { val n = input.read(body, read, length - read); if (n < 0) return; read += n }
            val forwarded = head.headers.filter { (name, _) -> name.lowercase() !in dropped }
                .map { (name, value) -> name to if (name.equals("User-Agent", true)) value.replace(agentSuffix, "").replace(agentSuffix.trim(), "").trim() else value }
            if (head.header("Upgrade")?.equals("websocket", ignoreCase = true) == true) { socket(client, input, output, head, forwarded); return }
            val answer = try {
                requests.withPermit { preview("preview/http", buildJsonObject {
                    put("method", head.method); put("path", head.target)
                    put("headers", buildJsonArray { forwarded.forEach { (name, value) -> add(buildJsonArray { add(name); add(value) }) } })
                    if (length > 0) put("body", Base64.getEncoder().encodeToString(body))
                }) }
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (failure: Exception) {
                plain(output, 502, if ((failure as? dev.codexpocket.wire.WireException)?.code in setOf("offline", "timeout", "disconnected", "closed")) OFFLINE else UNAVAILABLE)
                continue
            }
            val bytes = ByteArrayOutputStream()
            answer["text"]?.let { bytes.write((it as JsonPrimitive).content.toByteArray()) }
            answer["base64"]?.let { bytes.write(Base64.getDecoder().decode((it as JsonPrimitive).content)) }
            val more = answer.string("bodyId")
            if (more.isNotBlank()) try {
                val total = answer.number("totalBytes")
                while (bytes.size() < total) {
                    val part = requests.withPermit { call("preview/body", buildJsonObject { put("bodyId", more); put("offset", bytes.size()) }, 40_000) }
                    val block = Base64.getDecoder().decode(part.string("base64"))
                    if (block.isEmpty()) break
                    bytes.write(block)
                    if (part.flag("eof")) break
                }
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (_: Exception) { plain(output, 502, UNAVAILABLE); continue }
            val headers = answer.array("headers").mapNotNull { row ->
                val pair = row as? JsonArray ?: return@mapNotNull null
                val name = (pair.getOrNull(0) as? JsonPrimitive)?.content ?: return@mapNotNull null
                val value = (pair.getOrNull(1) as? JsonPrimitive)?.content ?: return@mapNotNull null
                when (name.lowercase()) {
                    "content-length", "connection", "transfer-encoding", "keep-alive" -> null
                    "set-cookie" -> name to hostOnlyCookie(value)
                    else -> name to value
                }
            }
            reply(output, answer.number("status", 502).toInt().coerceIn(100, 599), headers, bytes.toByteArray(), withBody = head.method != "HEAD")
        }
    }

    // ---- WebSocket: the handshake is answered here, the frames are carried as messages. ----

    private suspend fun socket(client: Socket, input: InputStream, output: OutputStream, head: Head, forwarded: List<Pair<String, String>>) {
        val key = head.header("Sec-WebSocket-Key")
        if (key == null || head.header("Sec-WebSocket-Version") != "13") { plain(output, 400, "Bad request"); return }
        val protocols = head.header("Sec-WebSocket-Protocol").orEmpty().split(',').map(String::trim).filter(String::isNotEmpty)
        if (!sockets.tryAcquire()) { plain(output, 503, "Too many sockets"); return }
        try {
            val opened = try {
                preview("preview/ws/open", buildJsonObject {
                    put("path", head.target)
                    put("protocols", buildJsonArray { protocols.forEach(::add) })
                    put("headers", buildJsonArray { forwarded.forEach { (name, value) -> add(buildJsonArray { add(name); add(value) }) } })
                }, 15_000)
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (_: Exception) { plain(output, 502, UNAVAILABLE); return }
            val id = opened.string("socketId")
            val accept = Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-1").digest((key + WS_GUID).toByteArray(Charsets.ISO_8859_1)))
            val text = StringBuilder("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: $accept\r\n")
            opened.string("protocol").takeIf { it.isNotBlank() && it in protocols }?.let { text.append("Sec-WebSocket-Protocol: $it\r\n") }
            text.append("\r\n")
            val write = Any()
            fun frame(opcode: Int, payload: ByteArray) = synchronized(write) {
                val header = ByteArrayOutputStream()
                header.write(0x80 or opcode)
                when {
                    payload.size < 126 -> header.write(payload.size)
                    payload.size < 65536 -> { header.write(126); header.write(payload.size shr 8); header.write(payload.size and 255) }
                    else -> { header.write(127); for (shift in 56 downTo 0 step 8) header.write(((payload.size.toLong() shr shift) and 255).toInt()) }
                }
                output.write(header.toByteArray()); output.write(payload); output.flush()
            }
            synchronized(write) { output.write(text.toString().toByteArray(Charsets.ISO_8859_1)); output.flush() }
            coroutineScope {
                // What the server says: asked for and waited on, so a hot update arrives the moment it is sent.
                val down = launch {
                    try {
                        while (isActive) {
                            val batch = call("preview/ws/read", buildJsonObject { put("socketId", id); put("waitMillis", 20_000) }, 40_000)
                            batch.array("messages").forEach { message ->
                                val entry = message.asObject()
                                entry["text"]?.let { frame(1, (it as JsonPrimitive).content.toByteArray()) }
                                entry["base64"]?.let { frame(2, Base64.getDecoder().decode((it as JsonPrimitive).content)) }
                            }
                            if (batch["closed"] is JsonObject) {
                                val code = batch.obj("closed").number("code", 1000).toInt().takeIf { it in 1000..4999 && it !in setOf(1005, 1006) } ?: 1000
                                runCatching { frame(8, byteArrayOf((code shr 8).toByte(), (code and 255).toByte())) }
                                break
                            }
                        }
                    } catch (cancelled: CancellationException) { throw cancelled }
                    catch (_: Exception) { runCatching { frame(8, byteArrayOf(0x03, 0xF3.toByte())) } } // 1011
                    finally { runCatching { client.close() } }
                }
                // What the page says.
                try {
                    val message = ByteArrayOutputStream()
                    var kind = 0
                    while (true) {
                        val first = input.read(); val second = input.read()
                        if (first < 0 || second < 0) break
                        val opcode = first and 0x0f
                        var size = (second and 0x7f).toLong()
                        if (size == 126L) size = ((input.read() shl 8) or input.read()).toLong()
                        else if (size == 127L) { size = 0; repeat(8) { size = (size shl 8) or input.read().toLong() } }
                        if (second and 0x80 == 0 || size !in 0..MAX_BODY) break // browsers always mask
                        val mask = ByteArray(4).also { var n = 0; while (n < 4) { val r = input.read(it, n, 4 - n); if (r < 0) return@coroutineScope; n += r } }
                        val payload = ByteArray(size.toInt())
                        var read = 0
                        while (read < payload.size) { val n = input.read(payload, read, payload.size - read); if (n < 0) return@coroutineScope; read += n }
                        for (i in payload.indices) payload[i] = (payload[i].toInt() xor mask[i and 3].toInt()).toByte()
                        when (opcode) {
                            8 -> break
                            9 -> frame(10, payload)
                            10 -> Unit
                            0, 1, 2 -> {
                                if (opcode != 0) { kind = opcode; message.reset() }
                                if (message.size() + payload.size > MAX_BODY) break
                                message.write(payload)
                                if (first and 0x80 != 0) {
                                    val bytes = message.toByteArray(); message.reset()
                                    call("preview/ws/send", buildJsonObject {
                                        put("socketId", id)
                                        if (kind == 1) put("text", String(bytes, Charsets.UTF_8)) else put("base64", Base64.getEncoder().encodeToString(bytes))
                                    }, 15_000)
                                }
                            }
                            else -> break
                        }
                    }
                } catch (cancelled: CancellationException) { throw cancelled }
                catch (_: Exception) { }
                finally {
                    // The read that is waiting is not cancelled (a request abandoned half way can cost the whole
                    // connection its route): the computer is told the socket is done, and the read comes back closed.
                    withContext(NonCancellable) {
                        runCatching { withTimeout(5_000) { call("preview/ws/close", buildJsonObject { put("socketId", id) }, 5_000) } }
                        withTimeoutOrNull(25_000) { down.join() }
                    }
                }
            }
        } finally { sockets.release() }
    }

    override fun close() {
        servers.forEach { runCatching { it.close() } }
        clients.forEach { runCatching { it.close() } }
        val id = previewId
        previewId = null
        // Told to the computer if it can still be reached; an idle preview is dropped there anyway.
        // Requests already on their way are left to come back rather than cut off; then everything stops.
        jobs.launch(NonCancellable) {
            if (id != null) runCatching { withTimeout(5_000) { call("preview/close", buildJsonObject { put("previewId", id) }, 5_000) } }
            delay(30_000)
            jobs.cancel()
        }
    }

    companion object {
        const val MAX_BODY = 8 * 1024 * 1024
        private const val WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        const val OFFLINE = "和电脑的连接断开了，连上后刷新即可。"
        const val UNAVAILABLE = "电脑上的页面暂时取不到。"

        private fun listenOnLoopback(attempts: Int = 3): List<ServerSocket> {
            // Chromium supplies both loopback addresses for .localhost. Own both ends of the port or neither.
            val ipv4 = ServerSocket(0, 64, InetAddress.getByName("127.0.0.1"))
            val ipv6 = try { ServerSocket(ipv4.localPort, 64, InetAddress.getByName("::1")) } catch (failure: Exception) {
                runCatching { ipv4.close() }
                if (failure is BindException && attempts > 1) return listenOnLoopback(attempts - 1)
                throw failure
            }
            return listOf(ipv4, ipv6)
        }

        private fun hostOnlyCookie(value: String): String = value.split(';').filterIndexed { index, part ->
            // Keep the name/value, even for a cookie named "domain". Older WebViews reject Secure on plain HTTP.
            val attribute = part.substringBefore('=').trim()
            index == 0 || (!attribute.equals("Domain", true) && !attribute.equals("Secure", true))
        }.joinToString(";")

        /** Set by this proxy or by the computer, or meaningless past this hop. */
        private val dropped = setOf("host", "connection", "proxy-connection", "keep-alive", "content-length", "accept-encoding", "upgrade",
            "sec-websocket-key", "sec-websocket-version", "sec-websocket-extensions", "sec-websocket-protocol", "sec-websocket-accept")
        private fun reason(status: Int) = when (status) {
            200 -> "OK"; 201 -> "Created"; 204 -> "No Content"; 301 -> "Moved Permanently"; 302 -> "Found"; 304 -> "Not Modified"
            400 -> "Bad Request"; 403 -> "Forbidden"; 404 -> "Not Found"; 500 -> "Internal Server Error"; 502 -> "Bad Gateway"; else -> "Status"
        }
        /** A port a preview may be asked for. The computer decides which of these it will actually serve. */
        fun validPort(text: String): Int? = text.trim().toIntOrNull()?.takeIf { it in 1..65535 }
    }
}
