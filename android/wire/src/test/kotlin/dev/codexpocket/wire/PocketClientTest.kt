package dev.codexpocket.wire

import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.take
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class PocketClientTest {
    @Test fun projectReadsCrossEncryptedTransportWithoutMutationIdsButWritesStillRequireThem() = runBlocking {
        Relay().use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            for (method in listOf("project/list", "project/read")) {
                client.request("codex/request", buildJsonObject {
                    put("runtimeId", "runtime"); put("method", method)
                    put("params", buildJsonObject { if (method == "project/read") put("projectId", "project") else put("limit", 100) })
                })
            }
            assertEquals(2, relay.requests.size)
            assertTrue(relay.requests.all { !it["params"]!!.jsonObject.containsKey("commandId") })
            for (method in listOf("project/create", "fs/createDirectory", "thread/start")) {
                val error=runCatching { client.request("codex/request", buildJsonObject { put("method", method) }) }.exceptionOrNull()
                assertEquals("invalid_request", (error as WireException).code)
            }
            assertEquals(2, relay.requests.size)
        } }
    }
    @Test fun negotiatedReplyChunksReassembleInsidePinnedTlsAndPreserveNotifications() = runBlocking {
        Relay(replyText = "fixture 测试".repeat(12_000), chunk = 4096, chunkReplies = true).use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            client.request("hello", buildJsonObject { put("protocol", 1); put("deviceId", "fixture"); put("deviceSecret", "fixture-secret") })
            val event = async(start = CoroutineStart.UNDISPATCHED) { client.notifications.first() }
            val result = client.request("threads/list", timeoutMillis = 15_000)
            assertEquals("fixture 测试".repeat(12_000), result.jsonPrimitive.content)
            assertEquals("fixture/event", withTimeout(5_000) { event.await() }["method"]!!.jsonPrimitive.content)
            assertEquals(LinkState.ONLINE, client.state.value)
            assertEquals(1, relay.requests.count { it["method"]?.jsonPrimitive?.content == "threads/list" })
        } }
    }
    @Test fun nativeQueueReadDoesNotRequireMutationCommandId() = runBlocking {
        Relay().use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            client.request("codex/request", buildJsonObject { put("runtimeId", "runtime"); put("method", "thread/queue/list"); put("params", buildJsonObject { put("threadId", "t"); put("limit", 100) }) })
            assertFalse(relay.requests.single()["params"]!!.jsonObject.containsKey("commandId"))
        } }
    }
    @Test fun negotiatedZlibRepliesPreserveCompleteContentAndEventsThroughTls() = runBlocking {
        val text = "完整工具输出测试🚀".repeat(20_000)
        Relay(replyText = text, chunk = 4096, chunkReplies = true, zlibReplies = true).use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            client.request("hello", buildJsonObject { put("protocol", 1) })
            val offered = relay.requests.first()["params"]!!.jsonObject["capabilities"]!!.jsonArray
            assertTrue(offered.contains(JsonPrimitive(ReplyChunks.ZLIB_CAPABILITY)))
            val event = async(start = CoroutineStart.UNDISPATCHED) { client.notifications.first() }
            assertEquals(text, client.request("threads/list", timeoutMillis = 15_000).jsonPrimitive.content)
            assertEquals("fixture/event", withTimeout(5_000) { event.await() }["method"]!!.jsonPrimitive.content)
            assertEquals(LinkState.ONLINE, client.state.value)
        } }
    }
    @Test fun helloKeepsWhatTheApplicationDeclaresBesideTheTransportCapabilities() = runBlocking {
        Relay().use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            client.request("hello", buildJsonObject {
                put("protocol", 1)
                put("capabilities", buildJsonArray { add("agents.v1"); add(P2pCandidate.CAPABILITY); add(ReplyChunks.CAPABILITY); add(7) })
            })
            val offered = relay.requests.single()["params"]!!.jsonObject["capabilities"]!!.jsonArray.map { it.jsonPrimitive.content }
            assertTrue("agents.v1" in offered)
            assertTrue(ReplyChunks.CAPABILITY in offered && ReplyChunks.ZLIB_CAPABILITY in offered && ReplyChunks.BINARY_CAPABILITY in offered)
            assertEquals(offered.distinct(), offered)
            // A transport capability is this library's to offer: the application cannot add one it withheld.
            assertEquals(DataChannelTransport.available(), P2pCandidate.CAPABILITY in offered)
            assertFalse("7" in offered)
        } }
    }
    @Test fun aRefusedAgentStartIsADefiniteAnswerNotAnUnknownOutcome() = runBlocking {
        Relay(errorCode = "agent_start_failed").use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            val failure = runCatching { client.request("runtime/ensure", buildJsonObject { put("source", "cli"); put("agent", "claude") }, commandId = "command") }.exceptionOrNull()
            assertEquals("agent_start_failed", (failure as WireException).code)
        } }
    }
    @Test fun everyRefusalTheComputerGivesOfAnAgentKeepsItsCodeOnACommand() = runBlocking {
        // docs/WIRE.md, Other agents: each of these says nothing was begun. One the client does not know would reach
        // the app as an unknown outcome, and the reader would be told to wait for a result that is never coming.
        for (code in listOf("agent_not_installed", "agent_adapter_missing", "agent_start_failed", "agent_auth_required")) {
            Relay(errorCode = code).use { relay -> PocketClient(relay).use { client ->
                client.connect(relay.config)
                val failure = runCatching { client.request("codex/request", buildJsonObject { put("method", "thread/start") }, commandId = "command") }.exceptionOrNull()
                assertEquals(code, (failure as? WireException)?.code)
            } }
        }
    }
    @Test fun zlibWithoutServerNegotiationFailsClosed() = runBlocking {
        Relay(chunkReplies = true, zlibReplies = true, advertiseZlib = false).use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            client.request("hello", buildJsonObject { put("protocol", 1) })
            val failure = runCatching { client.request("threads/list", timeoutMillis = 5_000) }.exceptionOrNull()
            assertTrue(failure is WireException)
            assertEquals("invalid_reply", (failure as WireException).code)
            assertEquals(LinkState.OFFLINE, client.state.value)
        } }
    }
    @Test fun largeFragmentedHistoryRemainsConnectedAndCanPing() = runBlocking {
        Relay(replyText = "x".repeat(512 * 1024)).use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            val result = client.request("codex/request", buildJsonObject { put("method", "thread/read") }, timeoutMillis = 15_000)
            assertEquals(512 * 1024, result.jsonPrimitive.content.length)
            assertEquals(LinkState.ONLINE, client.state.value)
            client.request("ping", timeoutMillis = 15_000)
            assertEquals(LinkState.ONLINE, client.state.value)
        } }
    }
    @Test fun slowButActiveReplyOutlastsItsQuietTimeout() = runBlocking {
        // ~1.2s of steady delivery against a 400ms request window: a slow uplink, not a dead link.
        Relay(replyText = "x".repeat(320 * 1024), chunk = 4096, pacingMillis = 15).use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            val started = System.nanoTime()
            val result = client.request("codex/request", buildJsonObject { put("method", "thread/read") }, timeoutMillis = 400)
            assertEquals(320 * 1024, result.jsonPrimitive.content.length)
            assertTrue((System.nanoTime() - started) / 1_000_000 > 400)
            assertEquals(LinkState.ONLINE, client.state.value)
        } }
    }
    @Test fun silentReplyStillTimesOutOnSchedule() = runBlocking {
        Relay(respond = false).use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            val started = System.nanoTime()
            val error = runCatching { client.request("threads/list", timeoutMillis = 300) }.exceptionOrNull()
            assertEquals("timeout", (error as WireException).code)
            assertTrue((System.nanoTime() - started) / 1_000_000 < 1_500)
        } }
    }
    internal class Relay(val respond: Boolean = true, val disconnect: Boolean = false, val errorCode: String? = null, val replyText: String = "ok",
        val chunk: Int = 23, val pacingMillis: Long = 0,
        val notificationsBeforeReply: List<JsonObject> = emptyList(), val chunkReplies: Boolean = false,
        val zlibReplies: Boolean = false, val advertiseZlib: Boolean = zlibReplies,
        /** Replies leave as raw frames; [advertiseBinary] false sends them to a client that was never told. */
        val binaryReplies: Boolean = false, val advertiseBinary: Boolean = binaryReplies) : TransportConnector, AutoCloseable {
        val cert = certificate()
        val config = ConnectionConfig("wss://relay.example/prefix", "room", "secret", fingerprint(cert))
        val requests = CopyOnWriteArrayList<JsonObject>()
        val encrypted = CopyOnWriteArrayList<ByteArray>()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        val input = Channel<ByteArray>(256)
        val cancelled = AtomicBoolean()
        lateinit var listener: TransportListener
        lateinit var server: TlsPump
        override fun open(config: ConnectionConfig, listener: TransportListener): BinaryTransport {
            this.listener = listener
            scope.launch {
                val frames = FrameCodec()
                server = TlsPump(serverEngine(cert), { bytes ->
                    bytes.toList().chunked(chunk).forEach {
                        if (pacingMillis > 0) Thread.sleep(pacingMillis)
                        listener.onBinary(it.toByteArray())
                    }
                    TransportSendResult.ACCEPTED
                }, { bytes ->
                    frames.feed(bytes).forEach { request ->
                        requests += request
                        if (disconnect) listener.onFailure()
                        else if (respond) {
                            val reply = buildJsonObject {
                                put("id", request.getValue("id"))
                                if (errorCode != null || request["method"]?.jsonPrimitive?.content == "error") put("error", buildJsonObject {
                                    put("code", errorCode ?: "not_found"); put("message", "SECRET_PAYLOAD")
                                }) else if (chunkReplies && request["method"]?.jsonPrimitive?.content == "hello") put("result", buildJsonObject { put("capabilities", buildJsonArray {
                                    add(ReplyChunks.CAPABILITY); if (advertiseZlib) add(ReplyChunks.ZLIB_CAPABILITY)
                                    if (advertiseBinary) add(ReplyChunks.BINARY_CAPABILITY)
                                }) })
                                else put("result", JsonPrimitive(replyText))
                            }
                            scope.launch { input.send(byteArrayOf()) } // response is sent below on owner
                            replies.addAll(notificationsBeforeReply.map(FrameCodec::encode))
                            if (binaryReplies && request["method"]?.jsonPrimitive?.content != "hello") {
                                val raw = reply.toString().toByteArray()
                                val body = java.io.ByteArrayOutputStream().also { output ->
                                    java.util.zip.DeflaterOutputStream(output).use { it.write(raw) }
                                }.toByteArray()
                                rawFrames(request.getValue("id").jsonPrimitive.content, body, raw.size, zlib = true).forEachIndexed { index, frame ->
                                    replies.add(frame)
                                    if (index == 0) replies.add(FrameCodec.encode(buildJsonObject { put("method", "fixture/event"); put("params", buildJsonObject {}) }))
                                }
                            } else if (chunkReplies && request["method"]?.jsonPrimitive?.content != "hello") {
                                val raw = reply.toString().toByteArray()
                                val body = if (zlibReplies) java.io.ByteArrayOutputStream().also { output ->
                                    java.util.zip.DeflaterOutputStream(output).use { it.write(raw) }
                                }.toByteArray() else raw
                                body.asList().chunked(ReplyChunks.BLOCK).forEachIndexed { index, block ->
                                    replies.add(FrameCodec.encode(buildJsonObject { put("method", ReplyChunks.METHOD); put("params", buildJsonObject {
                                        put("replyId", request.getValue("id")); put("sequence", index); put("totalBytes", body.size)
                                        if (zlibReplies) { put("encoding", "zlib"); put("decodedBytes", raw.size) }
                                        put("data", java.util.Base64.getEncoder().encodeToString(block.toByteArray()))
                                    }) }))
                                    if (index == 0) replies.add(FrameCodec.encode(buildJsonObject { put("method", "fixture/event"); put("params", buildJsonObject {}) }))
                                }
                            } else replies.add(FrameCodec.encode(reply))
                        }
                    }
                }, {}, {})
                server.begin()
                listener.onOpen()
                for (bytes in input) {
                    if (bytes.isNotEmpty()) server.receive(bytes)
                    while (replies.isNotEmpty()) server.write(replies.removeAt(0))
                }
            }
            return object : BinaryTransport {
                override fun send(bytes: ByteArray): Boolean { encrypted += bytes; return input.trySend(bytes).isSuccess }
                override fun close(graceful: Boolean) { cancelled.set(true); scope.cancel() }
            }
        }
        /** Complete frames, in the order they leave. */
        private val replies = CopyOnWriteArrayList<ByteArray>()
        suspend fun enqueueNotification(message: JsonObject) { replies.add(FrameCodec.encode(message)); input.send(byteArrayOf()) }
        suspend fun enqueueManyNotifications(count: Int) {
            repeat(count) {
                enqueueNotification(buildJsonObject { put("method", "event"); put("params", buildJsonObject { put("n", it) }) })
                delay(5) // isolate the notification queue from the separately bounded TLS input queue
            }
        }
        override fun close() { scope.cancel() }
    }

    @Test fun encryptedRequestsCommandIdsAndNotifications() = runBlocking {
        Relay().use { relay ->
            PocketClient(relay).use { client ->
                client.connect(relay.config)
                assertEquals(LinkState.ONLINE, client.state.value)
                val note = async(start = CoroutineStart.UNDISPATCHED) { client.notifications.first() }
                relay.listener.onBinary(byteArrayOf()) // arbitrary empty stream chunk is harmless
                assertEquals(JsonPrimitive("ok"), client.request("codex/request", buildJsonObject { put("method", "turn/start") }, "command-1"))
                assertEquals("command-1", relay.requests.single()["params"]!!.jsonObject["commandId"]!!.jsonPrimitive.content)
                assertTrue(relay.requests.single()["id"]!!.jsonPrimitive.content.matches(Regex("[a-f0-9-]{36}")))
                assertFalse(relay.encrypted.any { String(it).contains("turn/start") })
                // Inject notifications through the actual server engine, on its owner.
                relay.enqueueNotification(buildJsonObject { put("method", "codex/event"); put("params", buildJsonObject {}) })
                assertEquals("codex/event", withTimeout(5000) { note.await() }["method"]!!.jsonPrimitive.content)
            }
            withTimeout(5000) { while (!relay.cancelled.get()) delay(5) }
        }
    }

    @Test fun mutationTimeoutAndDisconnectAreUnknownAndNeverReplayed() = runBlocking {
        for (disconnect in listOf(false, true)) Relay(respond = false, disconnect = disconnect).use { relay ->
            PocketClient(relay).use { client ->
                client.connect(relay.config)
                val error = try { client.request("codex/request", commandId = "stable-command", timeoutMillis = 200); null } catch (e: Exception) { e }
                assertTrue(error is UnknownOutcomeException)
                assertEquals("stable-command", (error as UnknownOutcomeException).commandId)
                delay(100)
                assertEquals(1, relay.requests.size)
            }
        }
    }

    @Test fun nonmutationFailuresAndRemoteErrorsAreSanitized() = runBlocking {
        Relay(respond = false).use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            val error = try { client.request("threads/list", timeoutMillis = 100); null } catch (e: Exception) { e }
            assertTrue(error is WireException)
        } }
        Relay().use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            val error = try { client.request("error"); null } catch (e: Exception) { e }
            assertTrue(error is WireException)
            assertEquals("not_found", (error as WireException).code)
            assertFalse(error.toString().contains("SECRET_PAYLOAD"))
        } }
        PocketClient().use { client ->
            val error = try { client.request("threads/list"); null } catch (e: Exception) { e }
            assertTrue(error is WireException)
        }
    }

    @Test fun genericMutationErrorsRetainUnknownOutcomeAndNeverReplay() = runBlocking {
        for (code in listOf("unknown", "not_found", "request_failed", "internal_error", "future_error")) Relay(errorCode = code).use { relay ->
            PocketClient(relay).use { client ->
                client.connect(relay.config)
                val error = runCatching { client.request("codex/request", buildJsonObject { put("method", "turn/start") }, "stable-id") }.exceptionOrNull()
                assertTrue("$code is not proof of rejection: $error", error is UnknownOutcomeException)
                assertEquals("stable-id", (error as UnknownOutcomeException).commandId)
                assertFalse(error.toString().contains("SECRET_PAYLOAD"))
                assertEquals(1, relay.requests.size)
            }
        }
    }

    @Test fun historyFailureRetainsSafeReasonWithoutNativePayload() = runBlocking {
        Relay(errorCode="native_history_unavailable").use {relay -> PocketClient(relay).use {client ->
            client.connect(relay.config)
            val error=runCatching {client.request("threads/history/read")}.exceptionOrNull()
            assertTrue(error is WireException)
            assertEquals("native_history_unavailable",(error as WireException).code)
            assertFalse(error.toString().contains("SECRET_PAYLOAD"))
        }}
    }

    @Test fun definiteMutationRejectionRemainsRejectedAndSanitized() = runBlocking {
        for (code in listOf("invalid_params", "rejected", "unauthorized", "expired")) Relay(errorCode = code).use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            val error = runCatching { client.request("devices/revoke", commandId = "rejected-id") }.exceptionOrNull()
            assertTrue(error is WireException)
            assertEquals(code, (error as WireException).code)
            assertFalse(error.toString().contains("SECRET_PAYLOAD"))
        } }
    }

    @Test fun briefNotificationConsumerStallPreservesOrderAndCanPing() = runBlocking {
        Relay(chunk = 65536).use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            val entered = CompletableDeferred<Unit>()
            val release = CompletableDeferred<Unit>()
            val received = mutableListOf<Int>()
            val consumer = async(start = CoroutineStart.UNDISPATCHED) {
                client.notifications.take(96).collect {
                    if (received.isEmpty()) { entered.complete(Unit); release.await() }
                    received += it["params"]!!.jsonObject["n"]!!.jsonPrimitive.int
                }
            }
            try {
                relay.enqueueManyNotifications(96)
                withTimeout(5000) { entered.await() }
                // More than the fixed 64 slots arrived while the consumer could not proceed.
                assertEquals(LinkState.ONLINE, client.state.value)
                release.complete(Unit)
                withTimeout(5000) { consumer.await() }
                assertEquals((0 until 96).toList(), received)
                client.request("ping", timeoutMillis = 5000)
                assertEquals(LinkState.ONLINE, client.state.value)
            } finally { release.complete(Unit); consumer.cancel() }
        } }
    }

    @Test fun notificationOverflowFailsClosedAndRetainsQueuedNotifications() = runBlocking {
        Relay(respond = false).use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            val mutation = async {
                runCatching { client.request("devices/revoke", commandId = "blocked-command", timeoutMillis = 15000) }.exceptionOrNull()
            }
            withTimeout(5000) { while (relay.requests.isEmpty()) delay(5) }
            relay.enqueueManyNotifications(65)
            withTimeout(8000) { client.state.first { it == LinkState.OFFLINE } }
            var received = 0
            val failure = try { client.notifications.collect { received++ }; null } catch (e: Exception) { e }
            assertEquals(64, received)
            assertTrue(failure is WireException)
            assertEquals("backpressure", client.failureCode)
            assertEquals("wire_notifications", client.backpressureSource)
            assertEquals("backpressure", (failure as WireException).code)
            assertTrue(withTimeout(1000) { mutation.await() } is UnknownOutcomeException)
            assertEquals(1, relay.requests.size)
        } }
    }

    @Test fun mutationWithoutCommandIdFailsBeforeSend() = runBlocking {
        Relay().use { relay -> PocketClient(relay).use { client ->
            client.connect(relay.config)
            val failure = try { client.request("codex/request", buildJsonObject { put("method", "turn/start") }); null } catch (e: Exception) { e }
            assertTrue(failure is WireException)
            assertTrue(relay.requests.isEmpty())
        } }
    }

    @Test fun closeFailsPendingMutationUnknownAndDoesNotAllowReconnect() = runBlocking {
        Relay(respond = false).use { relay ->
            val client = PocketClient(relay)
            client.connect(relay.config)
            val result = async { try { client.request("attachment/upload", commandId = "cmd"); null } catch (e: Exception) { e } }
            withTimeout(5000) { while (relay.requests.isEmpty()) delay(5) }
            client.close()
            assertTrue(withTimeout(5000) { result.await() } is UnknownOutcomeException)
            assertEquals(LinkState.OFFLINE, client.state.value)
            val reconnect = try { client.connect(relay.config); null } catch (e: Exception) { e }
            assertTrue(reconnect is WireException)
        }
    }

    companion object {
        /** A reply as the helper's raw frames (docs/WIRE.md, "Raw reply frames"). */
        internal fun rawFrames(id: String, stream: ByteArray, decoded: Int, zlib: Boolean): List<ByteArray> =
            stream.asList().chunked(ReplyChunks.BINARY_BLOCK).mapIndexed { sequence, block ->
                val name = id.toByteArray()
                val body = java.nio.ByteBuffer.allocate(2 + name.size + 13 + block.size)
                    .put(ReplyChunks.BINARY_REPLY.toByte()).put(name.size.toByte()).put(name).put(if (zlib) 1 else 0)
                    .putInt(sequence).putInt(stream.size).putInt(decoded).put(block.toByteArray()).array()
                java.nio.ByteBuffer.allocate(4 + body.size).putInt(body.size or Int.MIN_VALUE).put(body).array()
            }
    }
}
