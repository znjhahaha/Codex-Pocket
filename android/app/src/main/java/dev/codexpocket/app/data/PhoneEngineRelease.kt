package dev.codexpocket.app.data

import java.io.File
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.Signature
import java.security.spec.X509EncodedKeySpec
import java.util.Base64
import java.util.concurrent.TimeUnit
import kotlinx.serialization.json.*
import okhttp3.OkHttpClient
import okhttp3.Request

/** The APK, never the server, supplies the verification key and the index URL. */
internal class PhoneEngineFeed(private val abi: String, private val clientVersion: Int,
    private val rootfs: String, config: String) {
    private val index = Json.parseToJsonElement(config).jsonObject
    private val url = PhoneEnvironmentDownload.parse(config).url
    private val key = KeyFactory.getInstance("EC").generatePublic(
        X509EncodedKeySpec(Base64.getDecoder().decode(index.getValue("publicKey").jsonPrimitive.content)))
    private val client = OkHttpClient.Builder().followSslRedirects(false).callTimeout(30, TimeUnit.SECONDS).build()

    fun check(): PhoneEngineRelease = client.newCall(Request.Builder().url(url).build()).execute().use { response ->
        check(response.isSuccessful && response.request.url.isHttps)
        val input = requireNotNull(response.body).byteStream()
        val buffer = ByteArray(64 * 1024 + 1)
        var used = 0
        while (used < buffer.size) {
            val count = input.read(buffer, used, buffer.size - used)
            if (count < 0) break
            used += count
        }
        require(used < buffer.size)
        verify(String(buffer, 0, used, Charsets.UTF_8))
    }

    fun verify(envelope: String): PhoneEngineRelease {
        require(envelope.length <= 64 * 1024)
        val signed = Json.parseToJsonElement(envelope).jsonObject
        val bytes = Base64.getDecoder().decode(signed.getValue("payload").jsonPrimitive.content)
        val signature = Base64.getDecoder().decode(signed.getValue("signature").jsonPrimitive.content)
        require(Signature.getInstance("SHA256withECDSA").run { initVerify(key); update(bytes); verify(signature) })
        val raw = bytes.toString(Charsets.UTF_8)
        val data = Json.parseToJsonElement(raw).jsonObject
        fun field(name: String) = data.getValue(name).jsonPrimitive
        val manifest = PhoneLinuxManifest.parse(raw)
        require(field("product").content == "codex-pocket-phone-engine")
        if (manifest.abi != abi || field("minimumClient").int !in 1..clientVersion ||
            field("protocol").int != 1 || field("rootfsRevision").content != rootfs) throw IncompatiblePhoneEngine()
        val expected = LocalRuntimeLayout.RUNTIME_FILES.toSet()
        require(manifest.links.isEmpty() && manifest.entryCount == expected.size &&
            manifest.executables.toSet() == expected - "libpocket-runtime-manifest.so")
        val digests = data.getValue("files").jsonObject.mapValues { it.value.jsonPrimitive.content }
        require(digests.keys == expected && digests.values.all { it.matches(Regex("[a-f0-9]{64}")) })
        val serial = field("serial").long.also { require(it > 0) }
        fun version(name: String) = field(name).content.also { require(it.matches(Regex("[0-9][A-Za-z0-9.+_-]{0,95}"))) }
        val notes = field("notes").content.also { require(it.isNotBlank() && it.length <= 4096) }
        return PhoneEngineRelease(manifest, PhoneEnvironmentDownload.parse(raw), envelope, serial,
            version("codex"), version("agent"), notes, digests)
    }
}

internal class IncompatiblePhoneEngine : Exception()

internal data class PhoneEngineRelease(val manifest: PhoneLinuxManifest, val source: PhoneEnvironmentDownload,
    val envelope: String, val serial: Long, val codex: String, val agent: String, val notes: String, val files: Map<String, String>) {
    val id get() = manifest.archiveSha256
    fun verifyFiles(directory: File) {
        for ((name, expected) in files) {
            val file = File(directory, name)
            require(file.isFile && !java.nio.file.Files.isSymbolicLink(file.toPath()))
            val digest = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { input ->
                val buffer = ByteArray(128 * 1024)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    digest.update(buffer, 0, count)
                }
            }
            require(digest.digest().joinToString("") { "%02x".format(it) } == expected)
        }
        val inventory = Json.parseToJsonElement(File(directory, "libpocket-runtime-manifest.so").readText()).jsonObject
        require(inventory["version"]?.jsonPrimitive?.content == agent)
        val arch = if (manifest.abi == "arm64-v8a") "aarch64" else "x86_64"
        require(inventory["architecture"]?.jsonPrimitive?.content == arch)
        val rows = inventory.getValue("files").jsonArray.associate { row ->
            val entry = row.jsonObject
            entry.getValue("path").jsonPrimitive.content to entry.getValue("sha256").jsonPrimitive.content
        }
        for (name in listOf("libpocket-agent.so", "libpocket-runtime-host.so")) require(rows[name] == files[name])
    }
}
