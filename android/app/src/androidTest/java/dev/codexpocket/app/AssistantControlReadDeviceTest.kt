package dev.codexpocket.app

import android.content.Intent
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.codexpocket.app.data.*
import dev.codexpocket.wire.PocketConnection
import dev.codexpocket.wire.WireException
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.*
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Opt-in metadata probe over the app's authenticated channel. Never selects, prepares or sends. */
@RunWith(AndroidJUnit4::class)
class AssistantControlReadDeviceTest {
    @Test fun readOriginalControl() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val args = InstrumentationRegistry.getArguments()
        assumeTrue("Requires -e pocketAssistantControlRead true", args.getString("pocketAssistantControlRead") == "true")
        assumeTrue("QA application only", context.packageName.startsWith("dev.codexpocket.app.qa"))
        assertEquals("Keep the Luna-only live guard", "gpt-6-luna", args.getString("pocketLiveModel"))
        val runId = args.getString("pocketIntelligenceRun").orEmpty()
        require(runId.matches(Regex("[A-Za-z0-9_-]{1,64}"))) { "Supply the original pocketIntelligenceRun" }
        val directory = File(checkNotNull(context.getExternalFilesDir(null)), "assistant-intelligence/$runId")
        require(directory.isDirectory) { "The original run directory is missing" }
        val output = File(directory, "control-read.json")
        val report = linkedMapOf<String, JsonElement>("runId" to JsonPrimitive(runId), "status" to JsonPrimitive("running"))
        fun save() { report["checkedAtMs"] = JsonPrimitive(System.currentTimeMillis()); output.writeText(JsonObject(report).toString()) }
        save()
        try {
            // No pending local AI queue is allowed to drain when MainActivity connects normally.
            requireLunaLivePreconditions(context, "assistant-control-read-preflight.json")
            val run = AssistantIntelligenceLiveDeviceTest.readJson(File(directory, "run.json"))
            val delegate = AssistantIntelligenceLiveDeviceTest.readJson(File(directory, "delegate.json"))
            val original = ThreadKey.decode(delegate.obj("nativeNavigation").string("selectedKey"))
            assertEquals("The original execution thread must match the run", run.string("reportThreadId"), original.nativeId)
            val project = pocketJson.parseToJsonElement(run.string("projectChoice")).jsonArray.map { it.jsonPrimitive.content }
            require(project.size == 3 && project.all { it.isNotBlank() }) { "Original project identity is missing" }
            assertEquals("Only the recorded project is in scope", "01a21c9f-42ea-76b0-a0e1-4c5f585bbb77", project[2])
            val selector = buildJsonObject {
                put("computerId", original.computerId); put("configStoreId", original.configStoreId); put("threadId", original.nativeId)
            }
            report["controlSelector"] = selector
            report["projectSelector"] = buildJsonObject {
                put("computerId", original.computerId); put("configStoreId", project[1]); put("threadId", project[2]); put("previousRuntimeId", project[0])
            }
            save()
            val app = context.applicationContext as PocketApplication
            ActivityScenario.launch<MainActivity>(Intent(context, MainActivity::class.java)).use {
                runBlocking {
                    val repository = withTimeout(30_000) { app.locations.active.filterNotNull().first() }
                    withTimeout(30_000) { repository.state.first { it.online } }
                    assertEquals("Do not probe a different computer", original.computerId, repository.state.value.computerId)
                    // Test-only access to the already-authenticated transport; no pairing/config fields are read.
                    val field = PocketRepository::class.java.getDeclaredField("client").apply { isAccessible = true }
                    val transport = checkNotNull(field.get(repository) as? PocketConnection) { "No authenticated PocketConnection" }
                    val link = repository.state.value.mediaConnectionEpoch
                    fun connected() = app.locations.active.value === repository && field.get(repository) === transport &&
                        repository.state.value.online && repository.state.value.computerId == original.computerId &&
                        repository.state.value.mediaConnectionEpoch == link
                    fun connection() = buildJsonObject {
                        val state = repository.state.value
                        put("computerId", state.computerId); put("online", state.online); put("connection", state.connection)
                        put("phase", state.connectionPhase); put("epoch", state.mediaConnectionEpoch)
                        put("selectedKey", state.selected?.key?.encoded); put("selectedRuntimeId", state.selected?.runtimeId)
                    }
                    report["connectionBefore"] = connection(); save()
                    var failures = 0
                    suspend fun read(label: String, method: String, params: JsonObject = buildJsonObject {}): JsonElement? {
                        report["step"] = JsonPrimitive(label); save()
                        return try {
                            check(connected()) { "Connection changed before read" }
                            val response = withTimeout(15_000) { transport.request(method, params, timeoutMillis = 12_000) }
                            check(connected()) { "Connection changed during read" }
                            val captured = if (method == "threads/list" && response is JsonObject)
                                JsonObject(response.filterKeys { it != "data" }) else response
                            report[label] = buildJsonObject { put("method", method); put("params", params); put("response", metadata(captured)) }
                            save(); response
                        } catch (failure: Exception) {
                            failures++
                            report[label] = buildJsonObject { put("method", method); put("params", params); put("error", error(failure)) }
                            save(); null
                        }
                    }
                    read("controlRead", "threads/control/read", selector)
                    read("runtimes", "runtimes/list")
                    val matches = mutableListOf<JsonElement>()
                    val pages = mutableListOf<JsonElement>()
                    // Directory search does not promise ID matching. Walk bounded real pages and retain only the requested project's rows.
                    try {
                        withTimeout(30_000) {
                            for (archived in listOf(false, true)) {
                                var cursor: JsonElement? = null
                                val seen = mutableSetOf<JsonElement>()
                                var count = 0
                                do {
                                    check(++count <= 16) { "Directory page limit reached" }
                                    val response = read("directoryPage", "threads/list", buildJsonObject {
                                        put("limit", 100); put("search", ""); put("archived", archived); cursor?.let { put("cursor", it) }
                                    }) as? JsonObject ?: break
                                    matches += response.array("data").filter {
                                        it.asObject().string("id") == project[2]
                                    }.map(::metadata)
                                    pages += buildJsonObject {
                                        put("archived", archived); put("page", count); put("rowCount", response.array("data").size)
                                        put("nextCursor", metadata(response["nextCursor"] ?: JsonNull)); put("errors", metadata(response["errors"] ?: JsonNull))
                                    }
                                    report["projectDirectoryRows"] = JsonArray(matches); report["directoryPages"] = JsonArray(pages)
                                    report.remove("directoryPage"); save() // Do not retain unrelated conversation rows.
                                    cursor = response["nextCursor"]?.takeUnless { it is JsonNull }
                                    if (cursor != null) check(seen.add(cursor)) { "Repeated directory cursor" }
                                } while (cursor != null)
                            }
                        }
                    } catch (failure: Exception) { failures++; report["directoryError"] = error(failure) }
                    report["projectDirectoryRows"] = JsonArray(matches); report["directoryPages"] = JsonArray(pages)
                    report["connectionAfter"] = connection()
                    report["status"] = JsonPrimitive(if (failures == 0) "captured" else "partial")
                    save()
                    assertTrue("Read errors were captured in ${output.name}", failures == 0)
                }
            }
        } catch (failure: Throwable) {
            report["failure"] = error(failure)
            if (report["status"] == JsonPrimitive("running")) report["status"] = JsonPrimitive("failed")
            save(); throw failure
        }
    }

    private fun error(failure: Throwable) = buildJsonObject {
        put("type", failure.javaClass.name); put("code", (failure as? WireException)?.code)
        // Raw exception messages may include transport/config payloads; typed codes remain safe.
    }

    private fun metadata(value: JsonElement): JsonElement = when (value) {
        is JsonObject -> JsonObject(value.mapValues { (key, item) ->
            if (Regex("(?i)(password|secret|credential|api.?key|authorization|access.?token|refresh.?token|private.?key|cookie)").containsMatchIn(key))
                JsonPrimitive("[redacted]") else metadata(item)
        })
        is JsonArray -> JsonArray(value.map(::metadata))
        else -> value
    }
}
