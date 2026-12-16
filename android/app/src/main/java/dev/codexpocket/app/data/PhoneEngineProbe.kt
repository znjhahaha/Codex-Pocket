package dev.codexpocket.app.data

import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlinx.serialization.json.*

internal data class PhoneEngineVersions(val linux: String, val codex: String?, val agent: String?)

/** Same PRoot and tools, but a disposable HOME, CODEX_HOME, agent state and loopback listener. */
internal class PhoneEngineProbe(private val layout: LocalRuntimeLayout) {
    private val image = File(layout.root, "linux/rootfs")
    fun inspect(runtime: File, expected: PhoneEngineRelease? = null, validate: Boolean = expected != null): PhoneEngineVersions {
        val scratch = java.nio.file.Files.createTempDirectory(layout.root.toPath(), "engine-probe-").toFile()
        val probe = LocalRuntimeLayout(layout.libraries, scratch).apply { useRuntime(runtime) }
        val output = File(scratch, "result")
        fun command(exe: File, vararg args: String) = ProcessBuilder(phoneLinuxCommand(probe, exe, args.toList(), image))
            .directory(probe.home).redirectError(File("/dev/null")).apply {
                environment().clear()
                environment().putAll(probe.environment("http://127.0.0.1:1"))
            }
        fun read(exe: File, vararg args: String): String {
            val process = command(exe, *args).redirectOutput(output).start()
            try {
                check(process.waitFor(15, TimeUnit.SECONDS) && process.exitValue() == 0)
                require(output.length() <= 1024 * 1024)
                return output.readText().trim()
            } finally { finish(process) }
        }
        fun agent(vararg args: String) = read(probe.agent, *args, "--json", "--state", probe.state.path)
        try {
            probe.prepare("")
            val linux = File(image, "usr/lib/os-release").takeIf { it.isFile }?.useLines { lines ->
                lines.firstOrNull { it.startsWith("PRETTY_NAME=") }?.substringAfter('=')?.trim('"')
            } ?: rootfsVersion(image)
            val version = runCatching { read(probe.codex, "--version").substringAfterLast(" ").also {
                require(it.matches(Regex("[0-9][a-zA-Z0-9.+_-]{0,95}")))
            } }.getOrNull()
            val helper = runCatching { Json.parseToJsonElement(read(probe.agent, "--build-info")).jsonObject.getValue("version").jsonPrimitive.content }.getOrNull()
            if (validate) {
                require(version != null && helper != null)
                if (expected != null) require(version == expected.codex && helper == expected.agent)
                handshake(command(probe.codex, "app-server", "--listen", "stdio://").start())
                val port = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
                agent("init", "--lan-bind", "127.0.0.1:$port", "--policy", "lan")
                val backend = trialBackend(probe, image).apply {
                    environment().clear()
                    environment().putAll(probe.environment("http://127.0.0.1:1"))
                }.redirectErrorStream(true).redirectOutput(File("/dev/null")).start()
                try {
                    awaitReady(backend) { runCatching { agent("health") }.getOrNull() }
                } finally { stopTrial(backend) }
                ServerSocket().use {
                    it.reuseAddress = true
                    it.bind(java.net.InetSocketAddress("127.0.0.1", port))
                }
            }
            return PhoneEngineVersions(linux, version, helper)
        } finally { scratch.deleteRecursively() }
    }

    private fun handshake(process: Process) {
        val response = FutureTask {
            val writer = process.outputStream.bufferedWriter()
            writer.write("""{"method":"initialize","id":1,"params":{"clientInfo":{"name":"codex-pocket","version":"1"}}}""")
            writer.newLine(); writer.flush()
            val reader = process.inputStream.bufferedReader()
            var message: JsonObject
            do { message = Json.parseToJsonElement(requireNotNull(reader.readLine())).jsonObject }
            while (message["id"]?.jsonPrimitive?.intOrNull != 1)
            require(message["error"] == null && message["result"] is JsonObject)
            writer.write("""{"method":"initialized"}""")
            writer.newLine(); writer.flush()
        }
        try {
            thread(isDaemon = true, name = "phone-engine-handshake") { response.run() }
            response.get(20, TimeUnit.SECONDS)
        } finally { finish(process) }
    }

    companion object {
        // Process.destroy() signals PRoot, not the guest. EOF tells the guest
        // shell to interrupt only its own helper job and reap it before exit.
        fun trialBackend(layout: LocalRuntimeLayout, image: File = File(layout.root, "linux/rootfs")) =
            ProcessBuilder(phoneLinuxCommand(layout, File("/bin/bash"), listOf("-c",
                """ "$@" </dev/null & read -r _; kill -INT %1; wait """,
                "trial", layout.agent.path, "run", "--state", layout.state.path), image)).directory(layout.home)

        fun stopTrial(process: Process) {
            process.outputStream.close()
            if (!process.waitFor(5, TimeUnit.SECONDS)) finish(process)
        }

        private fun finish(process: Process) {
            if (!process.isAlive) return
            process.destroy()
            if (!process.waitFor(3, TimeUnit.SECONDS)) {
                process.destroyForcibly()
                check(process.waitFor(3, TimeUnit.SECONDS))
            }
        }

        fun awaitReady(process: Process, health: () -> String?) {
            val until = System.nanoTime() + TimeUnit.SECONDS.toNanos(30)
            while (process.isAlive && System.nanoTime() < until) {
                if (health()?.let(::engineReady) == true && process.isAlive) return
                Thread.sleep(200)
            }
            error("Phone CLI did not come online")
        }

        fun rootfsVersion(image: File): String {
            val data = Json.parseToJsonElement(File(image, ".pocket-environment.json").readText()).jsonObject
            return (data["rootfsRevision"] ?: data.getValue("revision")).jsonPrimitive.content
        }
        fun engineReady(health: String): Boolean {
            if (!LocalRuntimeLayout.listening(health)) return false
            val report = Json.parseToJsonElement(health.lineSequence().last { it.startsWith("{") }).jsonObject
            if ((report["protocol"] as? JsonPrimitive)?.intOrNull != 1) return false
            return (report["runtimes"] as? JsonArray)?.any {
                val runtime = it as? JsonObject ?: return@any false
                runtime["source"] == JsonPrimitive("cli") && runtime["online"] == JsonPrimitive(true)
            } == true
        }
    }
}
