package dev.codexpocket.app.data

import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.UUID
import kotlinx.serialization.json.*

internal data class EngineSelection(val current: String = "base", val previous: String? = null,
    val pending: String? = null, val trial: Boolean = false, val serial: Long = 0)

/** "base" means the existing bootstrap's selection. Neither its pointer nor Ubuntu is changed. */
internal class PhoneEngineStore(private val layout: LocalRuntimeLayout, private val feed: PhoneEngineFeed) {
    private val root = File(layout.root, "linux/engines")
    private val state = File(root, "selection.json")
    private val log = File(root, "events")
    fun events() = if (log.isFile) log.readLines().takeLast(12).reversed() else emptyList()
    fun record(event: String) {
        runCatching { write(log, (listOf("${System.currentTimeMillis()} $event") + events()).take(12).reversed().joinToString("\n")) }
    }
    private fun write(file: File, value: String) {
        root.mkdirs()
        val pending = File.createTempFile("publish", ".tmp", root)
        try {
            pending.outputStream().use { it.write(value.toByteArray()); it.fd.sync() }
            Files.move(pending.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } finally { pending.delete() }
    }
    fun selection(): EngineSelection {
        if (!state.isFile) return EngineSelection()
        val data = Json.parseToJsonElement(state.readText()).jsonObject
        fun id(name: String) = data[name]?.jsonPrimitive?.contentOrNull?.also {
            require(it == "base" || it.matches(Regex("[a-f0-9]{64}")))
        }
        return EngineSelection(requireNotNull(id("current")), id("previous"), id("pending"),
            data.getValue("trial").jsonPrimitive.boolean, data.getValue("serial").jsonPrimitive.long)
    }
    private fun save(next: EngineSelection) = write(state, buildJsonObject {
        put("current", next.current); put("previous", next.previous); put("pending", next.pending)
        put("trial", next.trial); put("serial", next.serial)
    }.toString())
    fun partial(release: PhoneEngineRelease) = File(root, release.id + ".part")
    fun download(release: PhoneEngineRelease, progress: (Long, Long) -> Unit) {
        root.mkdirs()
        val archive = partial(release)
        val size = release.manifest.archiveBytes
        check(root.usableSpace >= release.manifest.unpackedBytes + size - archive.length().coerceAtMost(size) + 64L * 1024 * 1024)
        PhoneEnvironmentDownloader().download(release.source, size, archive, PhonePreparationCancellation(), progress)
    }

    /** Verify and unpack into a new slot. A probe failure cannot select the slot. */
    fun stage(release: PhoneEngineRelease, probe: (File, PhoneEngineRelease) -> Unit) {
        val verified = feed.verify(release.envelope)
        require(verified == release && verified.serial > selection().serial)
        val archive = partial(verified)
        val stage = File(root, "stage-${UUID.randomUUID()}").apply { check(mkdirs()) }
        try {
            PhoneLinuxInstaller.installArchive(verified.manifest, archive, stage, { _, _ -> error("No links") })
            require(stage.listFiles()!!.map { it.name }.toSet() == verified.files.keys + ".pocket-environment.json")
            verified.verifyFiles(stage)
            File(stage, "signed.json").writeText(verified.envelope)
            val destination = File(root, verified.id)
            if (!destination.exists()) Files.move(stage.toPath(), destination.toPath(), StandardCopyOption.ATOMIC_MOVE)
            else require(read(verified.id) == verified)
            probe(destination, verified)
        } finally { stage.deleteRecursively(); archive.delete() }
    }

    private fun read(id: String): PhoneEngineRelease {
        require(id.matches(Regex("[a-f0-9]{64}")))
        val directory = File(root, id)
        require(!Files.isSymbolicLink(directory.toPath()))
        return feed.verify(File(directory, "signed.json").readText()).also {
            require(it.id == id)
            it.verifyFiles(directory)
        }
    }
    fun selectBaseOrVerified(base: File, id: String): File {
        if (id == "base") return base
        read(id)
        return File(root, id)
    }

    fun probePrevious(base: File, previous: String, probe: (File, PhoneEngineRelease?) -> Unit) {
        if (previous == "base") probe(base, null)
        else probe(File(root, previous), read(previous))
    }

    fun request(release: PhoneEngineRelease?) {
        val old = selection()
        require(!old.trial && old.pending == null)
        val id = if (release == null) requireNotNull(old.previous) else {
            require(release.serial > old.serial && read(release.id) == release)
            release.id
        }
        require(id != old.current)
        save(old.copy(pending = id))
        record("queued " + id.take(12))
    }

    /** Only called at a cold start, under the same lock as the real backend launch. */
    fun <T> start(base: File, idle: () -> Boolean, run: () -> T, recover: () -> Unit): T {
        var old = selection()
        if (old.trial) {
            check(idle())
            old = old.copy(pending = null, trial = false)
            save(old)
            record("interrupted")
        }
        val next = old.pending
        if (next != null && idle()) {
            save(old.copy(trial = true))
            try {
                val release = if (next == "base") null else read(next)
                layout.useRuntime(if (release == null) base else File(root, next), mountedAt = base)
                val result = run()
                save(EngineSelection(next, old.current, serial = maxOf(old.serial, release?.serial ?: 0)))
                record("active " + next.take(12))
                return result
            } catch (error: Exception) {
                recover()
                save(old.copy(pending = null))
                record("reverted " + next.take(12))
                if (error is kotlinx.coroutines.CancellationException) throw error
            }
        }
        val current = try { selectBaseOrVerified(base, old.current) }
        catch (error: Exception) {
            if (old.current == "base" || !idle()) throw error
            val fallback = old.previous ?: "base"
            val verified = selectBaseOrVerified(base, fallback)
            save(EngineSelection(current = fallback, serial = old.serial))
            record("reverted " + old.current.take(12))
            verified
        }
        layout.useRuntime(current, mountedAt = base)
        return run()
    }
}
