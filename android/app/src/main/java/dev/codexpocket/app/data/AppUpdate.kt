package dev.codexpocket.app.data

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.json.*
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

/** A published version of the app, as its release on GitHub describes it. */
data class AppRelease(val version: String, val title: String, val notes: String, val page: String,
    val apk: String?, val apkName: String?, val size: Long, val sums: String?)

/** One line of a release's notes as the phone shows it: a heading, a point, or a sentence. */
data class AppReleaseLine(val text: String, val heading: Boolean = false, val point: Boolean = false)

object AppReleases {
    const val REPOSITORY = "znjhahaha/Codex-Pocket"
    const val LATEST = "https://api.github.com/repos/$REPOSITORY/releases/latest"
    const val PAGE = "https://github.com/$REPOSITORY/releases/latest"

    /** The numbers of a version in order: `0.7.1-rc.20261130.88` is 0, 7, 1, 20261130, 88. */
    fun numbers(version: String): List<Long> = Regex("""\d+""").findAll(version.removePrefix("v")).mapNotNull { it.value.toLongOrNull() }.toList()

    /**
     * Whether [candidate] is a later version than [installed]. The first three numbers are the version proper; after
     * them a release candidate carries its date and build, and the version without them is the one they lead up to.
     */
    fun newer(candidate: String, installed: String): Boolean {
        val a = numbers(candidate); val b = numbers(installed)
        if (a.isEmpty() || b.isEmpty()) return false
        for (index in 0 until 3) {
            val left = a.getOrElse(index) { 0 }; val right = b.getOrElse(index) { 0 }
            if (left != right) return left > right
        }
        val left = a.drop(3); val right = b.drop(3)
        if (left.isEmpty() || right.isEmpty()) return left.isEmpty() && right.isNotEmpty()
        for (index in 0 until maxOf(left.size, right.size)) {
            val x = left.getOrElse(index) { 0 }; val y = right.getOrElse(index) { 0 }
            if (x != y) return x > y
        }
        return false
    }

    /** The release GitHub answered with, or null when it is not one this app can read (a draft, no tag). */
    fun parse(json: JsonObject): AppRelease? {
        fun text(key: String) = (json[key] as? JsonPrimitive)?.takeIf { it.isString }?.content.orEmpty()
        if ((json["draft"] as? JsonPrimitive)?.booleanOrNull == true) return null
        val tag = text("tag_name").takeIf { numbers(it).size >= 3 } ?: return null
        val assets = (json["assets"] as? JsonArray).orEmpty().mapNotNull { it as? JsonObject }
        fun JsonObject.field(key: String) = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content.orEmpty()
        fun trusted(url: String) = url.startsWith("https://github.com/$REPOSITORY/releases/download/")
        val apk = assets.firstOrNull { it.field("name").endsWith(".apk") && trusted(it.field("browser_download_url")) }
        val sums = assets.firstOrNull { it.field("name") == "SHA256SUMS.txt" && trusted(it.field("browser_download_url")) }
        return AppRelease(tag.removePrefix("v"), text("name").ifBlank { tag }, text("body").replace("\r\n", "\n").take(12_000),
            text("html_url").takeIf { it.startsWith("https://github.com/$REPOSITORY/") } ?: PAGE,
            apk?.field("browser_download_url"), apk?.field("name"), (apk?.get("size") as? JsonPrimitive)?.longOrNull ?: 0, sums?.field("browser_download_url"))
    }

    /** The SHA-256 a `SHA256SUMS.txt` gives for [name], lower case; null when it does not list it. */
    fun checksum(sums: String, name: String): String? = sums.lineSequence().mapNotNull { line ->
        val parts = line.trim().split(Regex("""\s+"""), limit = 2)
        if (parts.size == 2 && parts[1].trimStart('*').substringAfterLast('/').substringAfterLast('\\') == name &&
            parts[0].matches(Regex("[0-9a-fA-F]{64}"))) parts[0].lowercase() else null
    }.firstOrNull()

    /** The notes without their Markdown: headings, points and sentences, in order; the title line is left out. */
    fun lines(notes: String): List<AppReleaseLine> = notes.lineSequence().map(String::trim).filter(String::isNotEmpty).mapNotNull { line ->
        fun plain(text: String) = text.replace(Regex("""\*\*(.+?)\*\*"""), "$1").replace(Regex("""`([^`]+)`"""), "$1").replace(Regex("""\[([^\]]+)]\([^)]+\)"""), "$1").trim()
        when {
            line.startsWith("# ") -> null
            line.startsWith("#") -> AppReleaseLine(plain(line.trimStart('#')), heading = true)
            line.startsWith("- ") || line.startsWith("* ") -> AppReleaseLine(plain(line.drop(2)), point = true)
            else -> AppReleaseLine(plain(line))
        }
    }.filter { it.text.isNotEmpty() }.take(60).toList()

    /** A size the way it is said: `56.9 MB`. */
    fun megabytes(bytes: Long): String = "%.1f MB".format(bytes / 1024.0 / 1024.0)
}

sealed interface AppUpdateState {
    data object Idle : AppUpdateState
    data object Checking : AppUpdateState
    data class Current(val checkedAt: Long) : AppUpdateState
    data class Available(val release: AppRelease) : AppUpdateState
    data class Downloading(val release: AppRelease, val received: Long, val total: Long) : AppUpdateState
    /** Downloaded and checked. [note] says what installing it will do when that is not simply "update this app". */
    data class Ready(val release: AppRelease, val file: File, val note: String? = null) : AppUpdateState
    data class Failed(val release: AppRelease?, val reason: String) : AppUpdateState
}

/**
 * Looks for a newer version among the releases on GitHub, downloads its APK and checks it before it is offered to the
 * system installer. Nothing is installed without the user: the last step is the system's own install screen.
 */
class AppUpdater(private val context: Context, private val installed: String, private val client: OkHttpClient = defaultClient(),
    private val clock: () -> Long = System::currentTimeMillis) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val preferences = context.getSharedPreferences("app-update", Context.MODE_PRIVATE)
    private val _state = MutableStateFlow<AppUpdateState>(AppUpdateState.Idle)
    val state: StateFlow<AppUpdateState> = _state.asStateFlow()
    /** The newer version last seen, kept so the way in to updating can show there is one before anything is asked. */
    private val _known = MutableStateFlow(preferences.getString(KNOWN, null)?.takeIf { AppReleases.newer(it, installed) })
    val known: StateFlow<String?> = _known.asStateFlow()
    private var job: Job? = null

    /** Once a day at most, and never over something the user is in the middle of. */
    fun checkQuietly() {
        if (_state.value !is AppUpdateState.Idle && _state.value !is AppUpdateState.Current) return
        if (clock() - preferences.getLong(CHECKED, 0) < DAY) return
        check(quiet = true)
    }

    fun check(quiet: Boolean = false) {
        if (job?.isActive == true) return
        val before = _state.value
        if (!quiet) _state.value = AppUpdateState.Checking
        job = scope.launch {
            try {
                val release = latest()
                preferences.edit().putLong(CHECKED, clock()).apply()
                if (release != null && AppReleases.newer(release.version, installed)) {
                    preferences.edit().putString(KNOWN, release.version).apply(); _known.value = release.version
                    _state.value = ready(release) ?: AppUpdateState.Available(release)
                } else {
                    preferences.edit().remove(KNOWN).apply(); _known.value = null
                    _state.value = AppUpdateState.Current(clock())
                }
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (_: Exception) { _state.value = if (quiet) before else AppUpdateState.Failed(null, "没连上 GitHub，稍后再试，或者直接打开发布页") }
        }
    }

    fun download() {
        val release = when (val current = _state.value) {
            is AppUpdateState.Available -> current.release
            is AppUpdateState.Failed -> current.release ?: return
            else -> return
        }
        val url = release.apk ?: run { _state.value = AppUpdateState.Failed(release, "这个版本没有提供安装包，可以打开发布页看看"); return }
        if (job?.isActive == true) return
        _state.value = AppUpdateState.Downloading(release, 0, release.size)
        job = scope.launch {
            val target = file(release)
            val partial = File(target.parentFile, target.name + ".part")
            try {
                target.parentFile?.mkdirs()
                // Older downloads are of no use once a newer version is being fetched.
                target.parentFile?.listFiles()?.filter { it != target && it != partial }?.forEach { it.delete() }
                val expected = release.sums?.let { sums -> runCatching { AppReleases.checksum(text(sums), release.apkName.orEmpty()) }.getOrNull() }
                client.newCall(Request.Builder().url(url).build()).execute().use { response ->
                    if (!response.isSuccessful) throw java.io.IOException("HTTP ${response.code}")
                    val body = response.body ?: throw java.io.IOException("empty")
                    val total = body.contentLength().takeIf { it > 0 } ?: release.size
                    val digest = MessageDigest.getInstance("SHA-256")
                    var received = 0L
                    var shown = 0L
                    body.byteStream().use { source -> partial.outputStream().use { sink ->
                        val buffer = ByteArray(128 * 1024)
                        while (true) {
                            ensureActive()
                            val read = source.read(buffer)
                            if (read < 0) break
                            sink.write(buffer, 0, read); digest.update(buffer, 0, read); received += read
                            if (received > MAX_BYTES) throw java.io.IOException("too large")
                            if (received - shown >= 256 * 1024) { shown = received; _state.value = AppUpdateState.Downloading(release, received, total) }
                        }
                    } }
                    val actual = digest.digest().joinToString("") { "%02x".format(it) }
                    if (expected != null && expected != actual) { partial.delete(); _state.value = AppUpdateState.Failed(release, "下载的安装包和发布的校验值对不上，没有保留"); return@launch }
                }
                if (!partial.renameTo(target)) { target.delete(); if (!partial.renameTo(target)) throw java.io.IOException("rename") }
                _state.value = ready(release) ?: AppUpdateState.Failed(release, "下载的文件不是这个应用的安装包，没有保留").also { target.delete() }
            } catch (cancelled: CancellationException) { partial.delete(); throw cancelled }
            catch (_: Exception) { partial.delete(); _state.value = AppUpdateState.Failed(release, "下载中断了，可以再试一次，或者从发布页下载") }
        }
    }

    /** Stops a download, or leaves a finished check: the next look starts from nothing. */
    fun cancel() {
        val release = (_state.value as? AppUpdateState.Downloading)?.release
        job?.cancel(); job = null
        if (release != null) _state.value = AppUpdateState.Available(release)
    }

    private fun file(release: AppRelease) = File(context.cacheDir, "update/codex-pocket-${release.version.filter { it.isLetterOrDigit() || it in ".-" }}.apk")

    /** A download already on the phone that is this release's APK for this app, with what installing it means. */
    private fun ready(release: AppRelease): AppUpdateState.Ready? {
        val file = file(release).takeIf { it.isFile && it.length() > 0 } ?: return null
        val manager = context.packageManager
        @Suppress("DEPRECATION")
        val archive = runCatching {
            if (Build.VERSION.SDK_INT >= 33) manager.getPackageArchiveInfo(file.path, PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong()))
            else manager.getPackageArchiveInfo(file.path, PackageManager.GET_SIGNING_CERTIFICATES)
        }.getOrNull() ?: return null
        if (!archive.packageName.orEmpty().startsWith("dev.codexpocket.app")) return null
        if (archive.packageName != context.packageName) return AppUpdateState.Ready(release, file, "这是测试版；安装包会装成正式版，和这个测试版并存")
        @Suppress("DEPRECATION")
        val own = runCatching {
            if (Build.VERSION.SDK_INT >= 33) manager.getPackageInfo(context.packageName, PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong()))
            else manager.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
        }.getOrNull()
        fun android.content.pm.PackageInfo.signers() = signingInfo?.let { info -> (if (info.hasMultipleSigners()) info.apkContentsSigners else info.signingCertificateHistory) }
            .orEmpty().map { it.toByteArray().contentHashCode() }.toSet()
        val same = own != null && archive.signers().isNotEmpty() && archive.signers().intersect(own.signers()).isNotEmpty()
        return AppUpdateState.Ready(release, file, if (same) null else "安装包的签名和已装的版本不同，系统不会让它覆盖安装；需要先卸载现在的版本")
    }

    private fun latest(): AppRelease? = AppReleases.parse(pocketJson.parseToJsonElement(text(AppReleases.LATEST)).jsonObject)

    private fun text(url: String): String = client.newCall(Request.Builder().url(url).header("Accept", "application/vnd.github+json")
        .header("User-Agent", "CodexPocket/$installed").build()).execute().use { response ->
        if (!response.isSuccessful) throw java.io.IOException("HTTP ${response.code}")
        response.body?.string().orEmpty().also { if (it.length > 2_000_000) throw java.io.IOException("too large") }
    }

    companion object {
        private const val KNOWN = "known"
        private const val CHECKED = "checked"
        private const val DAY = 24L * 60 * 60 * 1000
        private const val MAX_BYTES = 400L * 1024 * 1024
        private fun defaultClient() = OkHttpClient.Builder().connectTimeout(12, TimeUnit.SECONDS).readTimeout(30, TimeUnit.SECONDS).build()
    }
}
