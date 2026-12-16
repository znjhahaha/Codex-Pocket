package dev.codexpocket.app.data

import java.io.File
import java.util.Base64
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class PhoneEngineStoreTest {
    @get:Rule val temporary = TemporaryFolder()
    private val fixture = Json.parseToJsonElement(requireNotNull(javaClass.getResourceAsStream("/phone-engine-fixture.json"))
        .bufferedReader().use { it.readText() }).jsonObject
    private fun value(key: String) = fixture.getValue(key).jsonPrimitive.content
    private fun feed(abi: String = "arm64-v8a", client: Int = 99, root: String = "ubuntu") =
        PhoneEngineFeed(abi, client, root, value("config"))
    private val release = feed().verify(value("envelope"))
    private val layout by lazy { LocalRuntimeLayout(temporary.newFolder(), temporary.newFolder()) }
    private val store by lazy { PhoneEngineStore(layout, feed()) }
    private fun archive() = store.partial(release).apply {
        parentFile!!.mkdirs()
        writeBytes(Base64.getDecoder().decode(value("archive")))
    }
    private fun queue() {
        archive()
        store.stage(release) { directory, signed ->
            assertEquals("1.0.9", signed.agent)
            assertTrue(File(directory, "libcodex-code-mode-host.so").isFile)
        }
        store.request(release)
    }

    @Test fun releaseGateIsClosedOutsideQa() {
        assertFalse(PhoneEngineUpdates.allowed(false, "dev.codexpocket.app"))
        assertFalse(PhoneEngineUpdates.allowed(false, "dev.codexpocket.app.qa1215"))
        assertFalse(PhoneEngineUpdates.allowed(true, "dev.codexpocket.app"))
        assertTrue(PhoneEngineUpdates.allowed(true, "dev.codexpocket.app.qa1215"))
    }

    @Test fun pythonSignatureBindsAbiClientImageAndContent() {
        for (wrong in listOf(feed(abi = "x86_64"), feed(client = 98), feed(root = "other"))) {
            assertThrows(IncompatiblePhoneEngine::class.java) { wrong.verify(value("envelope")) }
        }
        val signed = Json.parseToJsonElement(value("envelope")).jsonObject
        val bytes = Base64.getDecoder().decode(signed.getValue("payload").jsonPrimitive.content)
        val edited = bytes.toString(Charsets.UTF_8).replace("Fixture notes", "Different notes")
        val tampered = JsonObject(signed + ("payload" to JsonPrimitive(Base64.getEncoder().encodeToString(edited.toByteArray()))))
        assertThrows(IllegalArgumentException::class.java) { feed().verify(tampered.toString()) }
    }

    @Test fun aListenerAloneCannotCommitATrialBeforeTheCliIsOnline() {
        fun health(runtimes: String, protocol: Int = 1, listening: Boolean = true) =
            """{"protocol":$protocol,"routeStatus":[{"kind":"lan","listenerReady":$listening}],"runtimes":$runtimes}"""
        val online = """[{"source":"cli","online":true}]"""
        assertTrue(PhoneEngineProbe.engineReady("notice\n" + health(online)))
        assertFalse(PhoneEngineProbe.engineReady(health(online, protocol = 2)))
        assertFalse(PhoneEngineProbe.engineReady(health(online, listening = false)))
        assertFalse(PhoneEngineProbe.engineReady(health("[]")))
        assertFalse(PhoneEngineProbe.engineReady(health("""[{"source":"cli","online":false},{"source":"desktop","online":true}]""")))
        assertFalse(PhoneEngineProbe.engineReady("""{"protocol":1,"routeStatus":[{"kind":"lan","listenerReady":true}]}"""))
    }

    @Test fun signedSlotKeepsTheOriginalGuestPathsForEveryColdLaunch() {
        val base = File(layout.root, "linux/runtimes/initial")
        layout.useRuntime(base)
        val originalCli = layout.codex
        val originalAgent = layout.agent
        val originalCommand = phoneLinuxCommand(layout, originalAgent, listOf("run"))
        queue()
        repeat(2) {
            layout.useRuntime(base)
            PhoneEngineStore(layout, feed()).start(base, { true }, {
                val slot = File(layout.root, "linux/engines/${release.id}")
                assertEquals(slot, layout.runtime)
                assertEquals(originalCli.path, layout.environment("http://localhost")["CODEX_CLI_PATH"])
                assertEquals(originalAgent, layout.agent)
                val command = phoneLinuxCommand(layout, layout.agent, listOf("run"))
                assertTrue(command.contains("$slot:$base"))
                assertTrue(command.contains("${File(slot, "libcodex-code-mode-host.so")}:${File(base, "codex-code-mode-host")}"))
                assertEquals(originalCommand.takeLast(2), command.takeLast(2))
            }, { fail() })
        }
        store.request(null)
        store.start(base, { true }, {
            assertEquals(base, layout.runtime)
            assertEquals(originalCommand, phoneLinuxCommand(layout, layout.agent, listOf("run")))
        }, { fail() })
    }

    @Test fun corruptDownloadOrFailedHandshakeKeepsTheSelectedVersion() {
        archive().appendText("changed")
        assertThrows(PhoneEnvironmentIntegrityException::class.java) { store.stage(release) { _, _ -> fail() } }
        assertFalse(store.partial(release).exists())
        archive()
        assertThrows(IllegalStateException::class.java) { store.stage(release) { _, _ -> error("no handshake") } }
        assertEquals(EngineSelection(), store.selection())
    }

    @Test fun busyDefersAndRollbackRestoresBaseWithoutReplacingAnyData() {
        val retained = listOf("home/.codex/config.toml", "home/.codex/auth.json", "home/projects/code", "agent/state",
            "linux/rootfs/usr/bin/tool", "linux/current-runtime").map {
            File(layout.root, it).apply { parentFile!!.mkdirs(); writeText("fixture-$name") }
        }
        val base = layout.libraries
        queue()
        assertEquals(base, store.start(base, { false }, { layout.runtime }, { fail() }))
        assertEquals(release.id, store.selection().pending)
        assertEquals(release.id, store.start(base, { true }, { layout.runtime.name }, { fail() }))
        assertEquals("base", store.selection().previous)
        store.request(null)
        assertEquals(base, store.start(base, { true }, { layout.runtime }, { fail() }))
        assertEquals(release.id, store.selection().previous)
        assertThrows(IllegalArgumentException::class.java) { store.request(release) }
        retained.forEach { assertEquals("fixture-" + it.name, it.readText()) }
        assertTrue(store.events().any { it.contains("active") })
    }

    @Test fun coldStartFailureRecoversOnlyTrialThenRunsPrevious() {
        queue()
        val order = mutableListOf<String>()
        store.start(layout.libraries, { true }, {
            if (layout.runtime != layout.libraries) { order += "candidate"; error("startup") }
            order += "original"
        }, { order += "recover" })
        assertEquals(listOf("candidate", "recover", "original"), order)
        assertEquals(EngineSelection(), store.selection())
    }

    @Test fun damagedActiveSlotCannotExecuteAfterAColdStart() {
        queue()
        store.start(layout.libraries, { true }, { true }, { fail() })
        File(layout.runtime, "libcodex.so").appendText("damage")
        val opened = store.start(layout.libraries, { true }, { layout.runtime }, { fail() })
        assertEquals(layout.libraries, opened)
        assertEquals("base", store.selection().current)
        assertEquals(41L, store.selection().serial)
    }

    @Test fun anInterruptedTrialCannotBecomeTheDefault() {
        queue()
        assertThrows(AssertionError::class.java) { store.start(layout.libraries, { true }, { throw AssertionError("interrupted") }, { fail() }) }
        val reopened = PhoneEngineStore(layout, feed())
        assertTrue(reopened.selection().trial)
        assertEquals(layout.libraries, reopened.start(layout.libraries, { true }, { layout.runtime }, { fail() }))
        assertEquals(EngineSelection(), reopened.selection())
    }
}
