package dev.codexpocket.app.data

import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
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
    val apk: String?, val apkName: String?, val size: Long, val sums: String?, val sha256: String? = null)

/** One line of a release's notes as the phone shows it: a heading, a point, or a sentence. */
data class AppReleaseLine(val text: String, val heading: Boolean = false, val point: Boolean = false)

object AppReleases {
    const val REPOSITORY = "znjhahaha/Codex-Pocket"
    const val LATEST = "https://github.com/$REPOSITORY/releases/latest/download/release-manifest.json"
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
        if ("tag_name" !in json) return manifest(json)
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

    /** The same inventory already shipped with stable releases; no GitHub API quota is needed. */
    private fun manifest(json: JsonObject): AppRelease? {
        fun JsonObject.text(key: String) = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content.orEmpty()
        if ((json["schema"] as? JsonPrimitive)?.intOrNull != 1 || json.text("product") != "Codex Pocket") return null
        val version = json.text("version").takeIf { it.matches(Regex("\\d+\\.\\d+\\.\\d+")) } ?: return null
        val files = json["files"] as? JsonArray ?: return null
        val apks = files.mapNotNull { it as? JsonObject }.filter { it.text("path").endsWith(".apk") }
        if (apks.size > 1) return null
        val apk = apks.singleOrNull()
        val name = apk?.text("path")
        val bytes = (apk?.get("bytes") as? JsonPrimitive)?.longOrNull ?: 0
        val hash = apk?.text("sha256")
        if (apk != null && (name?.matches(Regex("[A-Za-z0-9][A-Za-z0-9._-]*\\.apk")) != true ||
                bytes !in 1..400L * 1024 * 1024 || hash?.matches(Regex("[a-fA-F0-9]{64}")) != true)) return null
        val base = "https://github.com/$REPOSITORY/releases/download/v$version"
        val release = json["release"] as? JsonObject
        return AppRelease(version, release?.text("title")?.ifBlank { null } ?: "Codex Pocket $version",
            release?.text("notes").orEmpty().replace("\r\n", "\n").take(12_000),
            "https://github.com/$REPOSITORY/releases/tag/v$version", name?.let { "$base/$it" }, name, bytes,
            "$base/SHA256SUMS.txt", hash?.lowercase())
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
 *
 * The look that nobody asked for goes one step further when [automatic] is on: it fetches the package too, on a network
 * that costs nothing, and then has one thing to say ([offer]): it is here, install it?
 */
class AppUpdater(private val context: Context, private val installed: String, client: OkHttpClient? = null,
    private val clock: () -> Long = System::currentTimeMillis,
    /** Whether fetching now costs the user nothing; a download nobody asked for waits for such a network. */
    private val unmetered: () -> Boolean = { runCatching { context.getSystemService(ConnectivityManager::class.java)?.isActiveNetworkMetered == false }.getOrDefault(false) }) {
    // Made when something is first asked of the network: an updater that is only watched (the offer at the root of
    // every screen) costs no connection pool and no reading of the system's certificates.
    private val client by lazy { client ?: defaultClient() }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val preferences = context.getSharedPreferences("app-update", Context.MODE_PRIVATE)
    private val _state = MutableStateFlow<AppUpdateState>(AppUpdateState.Idle)
    val state: StateFlow<AppUpdateState> = _state.asStateFlow()
    /** The newer version last seen, kept so the way in to updating can show there is one before anything is asked. */
    private val _known = MutableStateFlow(preferences.getString(KNOWN, null)?.takeIf { AppReleases.newer(it, installed) })
    val known: StateFlow<String?> = _known.asStateFlow()
    private val _automatic = MutableStateFlow(preferences.getBoolean(AUTOMATIC, true))
    /** Whether a newer version is fetched as soon as it is seen, so all that is left to ask is whether to install it. */
    val automatic: StateFlow<Boolean> = _automatic.asStateFlow()
    private val _offer = MutableStateFlow<AppUpdateState.Ready?>(null)
    /** A version that was fetched without being asked for and has not been offered yet. It is offered once. */
    val offer: StateFlow<AppUpdateState.Ready?> = _offer.asStateFlow()
    /** Reads a downloaded file as a package of this app. A test has no such package to give and puts its own reading here. */
    internal var verify: (AppRelease, File) -> AppUpdateState.Ready? = ::inspect
    private var job: Job? = null

    fun setAutomatic(value: Boolean) { preferences.edit().putBoolean(AUTOMATIC, value).apply(); _automatic.value = value }

    /** The offer was answered, either way: this version is not brought up again by itself. */
    fun answerOffer() {
        _offer.value?.let { preferences.edit().putString(OFFERED, it.release.version).apply() }
        _offer.value = null
    }
    private fun offer(ready: AppUpdateState.Ready) {
        if (preferences.getString(OFFERED, null) != ready.release.version) _offer.value = ready
    }

    /** Once a day at most, and never over something the user is in the middle of. */
    fun checkQuietly() {
        val state = _state.value
        if (state !is AppUpdateState.Idle && state !is AppUpdateState.Current && state !is AppUpdateState.Available) return
        // A version that is known but not on the phone yet is tried again sooner: the network it waited for may be here.
        val waiting = _automatic.value && _known.value?.let { !file(it).isFile } == true
        if (clock() - preferences.getLong(CHECKED, 0) < if (waiting) HOUR else DAY) return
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
                    val ready = ready(release)
                    _state.value = ready ?: AppUpdateState.Available(release)
                    if (quiet) {
                        if (ready != null) offer(ready)
                        else if (_automatic.value && release.apk != null && unmetered()) fetch(release, quiet = true)
                    }
                } else {
                    preferences.edit().remove(KNOWN).apply(); _known.value = null
                    _state.value = AppUpdateState.Current(clock())
                }
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (error: Exception) { _state.value = if (quiet) before else AppUpdateState.Failed(null, updateCheckMessage(error)) }
        }
    }

    fun download() {
        val release = when (val current = _state.value) {
            is AppUpdateState.Available -> current.release
            is AppUpdateState.Failed -> current.release ?: return
            else -> return
        }
        if (release.apk == null) { _state.value = AppUpdateState.Failed(release, "这个版本没有提供安装包，可以打开发布页看看"); return }
        if (job?.isActive == true) return
        _state.value = AppUpdateState.Downloading(release, 0, release.size)
        job = scope.launch { fetch(release, quiet = false) }
    }

    /**
     * Brings the package of [release] down and checks it. A download the user asked for says what went wrong; one that
     * was started for them goes back to "there is a newer version" and is tried again another time.
     */
    private suspend fun fetch(release: AppRelease, quiet: Boolean) {
        val url = release.apk ?: return
        fun failed(reason: String) { _state.value = if (quiet) AppUpdateState.Available(release) else AppUpdateState.Failed(release, reason) }
        _state.value = AppUpdateState.Downloading(release, 0, release.size)
        run {
            val target = file(release)
            val partial = File(target.parentFile, target.name + ".part")
            try {
                target.parentFile?.mkdirs()
                // Older downloads are of no use once a newer version is being fetched.
                target.parentFile?.listFiles()?.filter { it != target && it != partial }?.forEach { it.delete() }
                val expected = release.sha256 ?: release.sums?.let { sums -> runCatching { AppReleases.checksum(text(sums), release.apkName.orEmpty()) }.getOrNull() }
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
                            currentCoroutineContext().ensureActive()
                            val read = source.read(buffer)
                            if (read < 0) break
                            sink.write(buffer, 0, read); digest.update(buffer, 0, read); received += read
                            if (received > MAX_BYTES) throw java.io.IOException("too large")
                            if (received - shown >= 256 * 1024) { shown = received; _state.value = AppUpdateState.Downloading(release, received, total) }
                        }
                    } }
                    val actual = digest.digest().joinToString("") { "%02x".format(it) }
                    if (expected != null && expected != actual) { partial.delete(); failed("下载的安装包和发布的校验值对不上，没有保留"); return }
                }
                if (!partial.renameTo(target)) { target.delete(); if (!partial.renameTo(target)) throw java.io.IOException("rename") }
                val ready = ready(release)
                if (ready == null) { target.delete(); failed("下载的文件不是这个应用的安装包，没有保留"); return }
                _state.value = ready
                if (quiet) offer(ready)
            } catch (cancelled: CancellationException) { partial.delete(); throw cancelled }
            catch (_: Exception) { partial.delete(); failed("下载中断了，可以再试一次，或者从发布页下载") }
        }
    }

    /** Stops a download, or leaves a finished check: the next look starts from nothing. */
    fun cancel() {
        val release = (_state.value as? AppUpdateState.Downloading)?.release
        job?.cancel(); job = null
        if (release != null) _state.value = AppUpdateState.Available(release)
    }

    private fun file(release: AppRelease) = file(release.version)
    private fun file(version: String) = File(context.cacheDir, "update/codex-pocket-${version.filter { it.isLetterOrDigit() || it in ".-" }}.apk")

    /** A download already on the phone that is this release's APK for this app, with what installing it means. */
    private fun ready(release: AppRelease): AppUpdateState.Ready? = file(release).takeIf { it.isFile && it.length() > 0 }?.let { verify(release, it) }

    private fun inspect(release: AppRelease, file: File): AppUpdateState.Ready? {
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

    private fun latest(): AppRelease = requireNotNull(AppReleases.parse(pocketJson.parseToJsonElement(text(AppReleases.LATEST)).jsonObject)) { "Invalid release metadata" }

    private fun text(url: String): String = client.newCall(Request.Builder().url(url).header("Accept", "application/vnd.github+json")
        .header("User-Agent", "CodexPocket/$installed").build()).execute().use { response ->
        if (!response.isSuccessful) throw UpdateRequestFailure(response.code,
            response.code == 429 || response.code == 403 && (response.header("X-RateLimit-Remaining") == "0" || response.header("Retry-After") != null))
        response.body?.string().orEmpty().also { if (it.length > 2_000_000) throw java.io.IOException("too large") }
    }

    companion object {
        private const val KNOWN = "known"
        private const val CHECKED = "checked"
        private const val AUTOMATIC = "automatic"
        private const val OFFERED = "offered"
        private const val HOUR = 60L * 60 * 1000
        private const val DAY = 24L * 60 * 60 * 1000
        private const val MAX_BYTES = 400L * 1024 * 1024
        private fun defaultClient() = OkHttpClient.Builder().connectTimeout(12, TimeUnit.SECONDS).readTimeout(30, TimeUnit.SECONDS).build()
    }
}
