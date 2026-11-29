package dev.codexpocket.app.data

import android.app.Application
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import dev.codexpocket.wire.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.serialization.json.*
import org.junit.*
import org.junit.Assert.*
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
class StashRepositoryTest {
    private lateinit var repo: PocketRepository
    private lateinit var db: PocketDatabase
    private val calls = mutableListOf<Pair<String, JsonObject>>()
    private fun assign(name: String, value: Any?) = PocketRepository::class.java.getDeclaredField(name).apply { isAccessible = true }.set(repo, value)
    @Suppress("UNCHECKED_CAST")
    private fun state() = PocketRepository::class.java.getDeclaredField("_state").apply { isAccessible = true }.get(repo) as MutableStateFlow<PocketState>
    private fun runtime(id: String, source: String, role: String) = RuntimeInfo(id, source, "1", "account", true, emptySet(), setOf("model/list"), role = role)

    @Before fun prepare() = runBlocking<Unit> {
        val app = ApplicationProvider.getApplicationContext<Application>()
        db = Room.inMemoryDatabaseBuilder(app, PocketDatabase::class.java).build()
        val storage = object : PairingStorage {
            override fun load(): PairedComputer? = null
            override fun save(pair: PairedComputer) = Unit
            override fun forget() = Unit
        }
        repo = PocketRepository(app, { error("No network in fixture") }, storage, db, emptyFlow())
        withTimeout(5_000) { repo.state.first { it.initialized } }
        assign("pair", PairedComputer(ConnectionConfig("wss://fixture.invalid", "room", "fixture-token", "00".repeat(32)), "phone", "fixture-secret", "pc", "fixture"))
        assign("client", object : PocketConnection {
            override val state = MutableStateFlow(LinkState.ONLINE)
            override val notifications = emptyFlow<JsonObject>()
            override suspend fun connect(config: ConnectionConfig): Unit = error("No network in fixture")
            override suspend fun request(method: String, params: JsonObject, commandId: String?, timeoutMillis: Long): JsonElement {
                calls += method to params
                return when (method) {
                    "stash/ai" -> buildJsonObject { put("text", "读书笔记") }
                    "codex/request" -> buildJsonObject { put("data", buildJsonArray {
                        add(buildJsonObject { put("id", "ordinary-model"); put("model", "ordinary-model") })
                    }) }
                    else -> error("Unexpected request: $method")
                }
            }
            override fun close() = Unit
        })
        state().update { it.copy(paired = true, online = true, computerId = "pc", capabilities = setOf("stash/ai", "model/list")) }
    }

    @After fun close() = runBlocking<Unit> {
        val scope = PocketRepository::class.java.getDeclaredField("scope").apply { isAccessible = true }.get(repo) as CoroutineScope
        scope.coroutineContext[Job]!!.cancelAndJoin()
        db.close()
    }

    @Test fun aiAndModelDirectorySkipTheAssistantHostAndAuxiliaryDesktop() = runBlocking {
        state().update { it.copy(runtimes = listOf(runtime("assistant", "cli", "managedHost"),
            runtime("auxiliary", "desktop", "desktopAuxiliary"), runtime("cli", "cli", "cliDaemon"))) }
        assertEquals("读书笔记", repo.stashAi("title", "读书的感想", emptyList(), null))
        assertEquals("ordinary-model", repo.stashModels().single().model)
        assertEquals(listOf("cli", "cli"), calls.map { it.second.string("runtimeId") })
    }

    @Test fun ordinaryDesktopRemainsUsableWithoutACliDaemon() = runBlocking {
        state().update { it.copy(runtimes = listOf(runtime("assistant", "cli", "managedHost"), runtime("desktop", "desktop", "desktop"))) }
        repo.stashAi("title", "读书的感想", emptyList(), null)
        repo.stashModels()
        assertEquals(listOf("desktop", "desktop"), calls.map { it.second.string("runtimeId") })
    }

    @Test fun onlyPrivateHostsUseTheBackendDefaultWithoutPassingAPrivateIdentity() = runBlocking {
        state().update { it.copy(runtimes = listOf(runtime("assistant", "cli", "managedHost"))) }
        repo.stashAi("title", "读书的感想", emptyList(), null)
        assertFalse(calls.single().second.containsKey("runtimeId"))
        assertTrue(repo.stashModels().isEmpty())
        assertEquals(1, calls.size)
    }
}
