package dev.codexpocket.wire

import java.util.concurrent.TimeUnit
import okhttp3.*
import okio.ByteString
import okio.ByteString.Companion.toByteString

internal interface BinaryTransport { fun send(bytes: ByteArray): Boolean; fun close(graceful: Boolean) }
internal interface TransportListener { fun onOpen(); fun onBinary(bytes: ByteArray); fun onFailure(); fun onWritable() {}; fun onRelayVersion(value: RelayVersion?) {} }
internal fun interface TransportConnector { fun open(config: ConnectionConfig, listener: TransportListener): BinaryTransport }

/**
 * Sockets that send what they are given at once. OkHttp leaves Nagle's algorithm on, and every frame here is a small
 * write of its own: of several requests sent together (opening a conversation sends about ten) all but the first then
 * wait for the relay to acknowledge the first, a round trip or a delayed ACK each time.
 */
internal object PromptSockets : javax.net.SocketFactory() {
    private val system = getDefault()
    private fun prompt(socket: java.net.Socket) = socket.apply { tcpNoDelay = true }
    override fun createSocket(): java.net.Socket = prompt(system.createSocket())
    override fun createSocket(host: String?, port: Int): java.net.Socket = prompt(system.createSocket(host, port))
    override fun createSocket(host: String?, port: Int, localHost: java.net.InetAddress?, localPort: Int): java.net.Socket =
        prompt(system.createSocket(host, port, localHost, localPort))
    override fun createSocket(host: java.net.InetAddress?, port: Int): java.net.Socket = prompt(system.createSocket(host, port))
    override fun createSocket(address: java.net.InetAddress?, port: Int, localAddress: java.net.InetAddress?, localPort: Int): java.net.Socket =
        prompt(system.createSocket(address, port, localAddress, localPort))
}

/** Outer TLS uses platform trust and hostname verification, independently of the inner pin. */
internal class WssConnector(private val endpoint: String? = null) : TransportConnector {
    override fun open(config: ConnectionConfig, listener: TransportListener): BinaryTransport {
        val client = OkHttpClient.Builder().socketFactory(PromptSockets).followRedirects(false).followSslRedirects(false)
            .retryOnConnectionFailure(false).connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS).pingInterval(45, TimeUnit.SECONDS).build()
        val request = Request.Builder().url(endpoint ?: config.phoneUrl()).header("Authorization", "Bearer ${config.phoneToken}").build()
        val socket = client.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                listener.onRelayVersion(RelayVersion.parse(response.header("x-pocket-relay-version"), response.header("x-pocket-relay-protocol"), response.header("x-pocket-relay-build")))
                listener.onOpen()
            }
            override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                if (bytes.size > 65536) { listener.onFailure(); webSocket.cancel() }
                else listener.onBinary(bytes.toByteArray())
            }
            override fun onMessage(webSocket: WebSocket, text: String) { listener.onFailure(); webSocket.cancel() }
            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { listener.onFailure() }
            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) { listener.onFailure(); release() }
            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) { listener.onFailure(); release() }
            private fun release() { client.connectionPool.evictAll(); client.dispatcher.executorService.shutdown() }
        })
        val closed = java.util.concurrent.atomic.AtomicBoolean(false)
        return object : BinaryTransport {
            override fun send(bytes: ByteArray): Boolean {
                if (bytes.size > 65536 || closed.get()) return false
                val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
                // The OkHttp writer drains independently. Bound memory while allowing an 8 MiB upload.
                while (socket.queueSize() + bytes.size > 4L * 1024 * 1024) {
                    if (closed.get() || System.nanoTime() >= deadline) return false
                    Thread.sleep(4)
                }
                return !closed.get() && socket.send(bytes.toByteString())
            }
            override fun close(graceful: Boolean) {
                closed.set(true)
                if (graceful) { if (!socket.close(1000, "")) socket.cancel() } else socket.cancel()
                client.connectionPool.evictAll()
                client.dispatcher.executorService.shutdown()
            }
        }
    }
}
