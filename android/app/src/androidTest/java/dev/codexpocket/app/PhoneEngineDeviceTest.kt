package dev.codexpocket.app

import androidx.test.platform.app.InstrumentationRegistry
import dev.codexpocket.app.data.*
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.file.Files
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test

/** Explicit test on a QA phone only; inputs are the locked bootstrap and a signed QA archive. */
class PhoneEngineDeviceTest {
    @Test fun signedColdStartAndRecovery() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val ctx = instrumentation.targetContext
        assumeTrue(InstrumentationRegistry.getArguments().getString("engineQa") == "true")
        require(ctx.packageName == "dev.codexpocket.app.qa" && BuildConfig.DEBUG)
        require(android.os.Build.SUPPORTED_ABIS.first() == "arm64-v8a")
        val input = File(ctx.filesDir, "signed-engine-qa")
        val root = Files.createTempDirectory(ctx.cacheDir.canonicalFile.toPath(), "engine-").toFile()
        try {
            exercise(ctx, input, root)
        } finally {
            // Do not follow any of Ubuntu's links out of this run's temporary image.
            Files.walk(root.toPath()).use { paths ->
                paths.sorted(Comparator.reverseOrder()).forEach { Files.deleteIfExists(it) }
            }
        }
    }

    private fun exercise(ctx: android.content.Context, input: File, root: File) {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val layout = LocalRuntimeLayout(File(ctx.applicationInfo.nativeLibraryDir), root)
        fun progress(name: String) = instrumentation.sendStatus(0, android.os.Bundle().apply {
            putString("stream", "engine: $name\n")
        })
        check(layout.bootstrapAvailable)
        val assets = ctx.assets
        fun bundled(name: String) = assets.open("phone-linux/arm64-v8a/$name").bufferedReader().use { it.readText() }
        val manifest = PhoneLinuxManifest.parse(bundled("manifest.json"))
        val linux = PhoneLinuxEnvironment(layout, assets) {}
        val environment = PhoneEnvironmentStore(layout,manifest) { target,link -> android.system.Os.symlink(target,link.path) }
        layout.prepare("")
        if (!environment.reuseCurrent(false)) {
            environment.checkSpace()
            File(input,"base.zip").copyTo(environment.partial,overwrite = true)
            environment.install(PhonePreparationCancellation())
        }
        val image = linux.prepare()
        val base = checkNotNull(linux.installedBase())
        val probe = PhoneEngineProbe(layout)
        val original = probe.inspect(base,validate = true)
        progress("base: $original")
        val feed = PhoneEngineFeed("arm64-v8a", BuildConfig.VERSION_CODE, PhoneEngineProbe.rootfsVersion(image), bundled("engine-feed.json"))
        val release = feed.verify(File(input,"engine-arm64-v8a.json").readText())
        val store = PhoneEngineStore(layout,feed)
        assertEquals("base",store.selection().current)
        val oldVersion = requireNotNull(original.codex)
        assertNotEquals(oldVersion, release.codex)
        val port = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
        command(layout, layout.agent, "init", "--lan-bind", "127.0.0.1:$port", "--policy", "lan",
            "--json", "--state", layout.state.path)
        fun verifyChain(version: String) {
            assertEquals(base, layout.guestRuntime)
            assertEquals(version, command(layout, layout.codex, "--version").substringAfterLast(" "))
            val backend = PhoneEngineProbe.trialBackend(layout).apply {
                environment().clear()
                environment().putAll(layout.environment("http://127.0.0.1:1"))
            }.redirectErrorStream(true).redirectOutput(File("/dev/null")).start()
            try {
                PhoneEngineProbe.awaitReady(backend) {
                    runCatching { command(layout, layout.agent, "health", "--json", "--state", layout.state.path) }.getOrNull()
                }
                progress("same state: CLI $version online")
            } finally { PhoneEngineProbe.stopTrial(backend) }
            ServerSocket().use {
                it.reuseAddress = true
                it.bind(java.net.InetSocketAddress("127.0.0.1", port))
            }
        }
        verifyChain(oldVersion)
        val config = File(layout.codexHome,"config.toml").readText()
        val project = File(layout.projects,"engine-test.txt").apply { writeText("before") }
        val marker = File(image,"usr/local/share/pocket-qa").apply { parentFile!!.mkdirs(); writeText("ubuntu") }
        val transcript = File(layout.codexHome,"sessions/qa-note.txt").apply { parentFile!!.mkdirs(); writeText("previous session") }
        fun checkData() {
            assertEquals(config, File(layout.codexHome,"config.toml").readText())
            assertEquals("previous session", transcript.readText())
            assertEquals("ubuntu", marker.readText())
            assertEquals(base, linux.installedBase())
        }
        val archive = File(input,"phone-engine-${release.serial}-arm64-v8a.zip")
        archive.copyTo(store.partial(release),overwrite = true)
        store.stage(release) { path, expected -> probe.inspect(path,expected,validate = true) }
        progress("signed stage + initialize + health: ${release.codex}")
        store.request(release)
        store.start(base,{ false },{
            assertEquals(base, layout.runtime)
        },{ fail("busy recovery") })
        assertEquals(release.id,store.selection().pending)
        var recovered = false
        store.start(base,{ true },{
            if (layout.runtime != base) error("injected launch failure")
            probe.inspect(base,validate = true)
        },{ recovered = true })
        assertTrue(recovered)
        assertEquals("base",store.selection().current)
        assertNull(store.selection().pending)
        checkData()
        progress("busy deferred, failed launch restored base")
        store.request(release)
        store.start(base,{ true },{
            assertEquals(release.id,layout.runtime.name)
            verifyChain(release.codex)
            assertEquals("before",project.readText())
            val tool = ProcessBuilder(phoneLinuxCommand(layout,File("/bin/bash"),listOf("-lc",
                "set -e; git --version; node --version; python3 -c 'print(42)'; printf after > projects/engine-test.txt")))
                .directory(layout.home).apply { environment().putAll(layout.environment("http://127.0.0.1:1")) }
                .redirectErrorStream(true).start()
            try {
                check(tool.waitFor(40,TimeUnit.SECONDS))
                val output = tool.inputStream.bufferedReader().readText()
                assertEquals(output,0,tool.exitValue())
                assertTrue(output.contains("42"))
            } finally { if (tool.isAlive) tool.destroyForcibly() }
        },{ fail("candidate failed") })
        checkData()
        assertEquals(release.id,PhoneEngineStore(layout,feed).selection().current)
        progress("candidate active; git, Node, Python OK")
        store.probePrevious(base,"base") { path,expected -> probe.inspect(path,expected,true) }
        store.request(null)
        store.start(base,{ true },{
            assertEquals(base,layout.runtime)
            verifyChain(oldVersion)
        },{ fail("failure restoring base") })
        assertEquals("base",store.selection().current)
        assertEquals(release.serial,store.selection().serial)
        assertEquals("after",project.readText())
        checkData()
        progress("restored, project write and markers preserved")
    }

    private fun command(layout: LocalRuntimeLayout, exe: File, vararg args: String): String {
        val output = File(layout.temporary, "command.out")
        val process = ProcessBuilder(phoneLinuxCommand(layout, exe, args.toList()))
            .directory(layout.home).apply {
                environment().clear()
                environment().putAll(layout.environment("http://127.0.0.1:1"))
            }.redirectError(File("/dev/null")).redirectOutput(output).start()
        try {
            check(process.waitFor(10, TimeUnit.SECONDS) && process.exitValue() == 0)
            return output.readText().trim()
        } finally {
            if (process.isAlive) process.destroyForcibly()
            output.delete()
        }
    }
}
