package dev.codexpocket.app.data

import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.jsonObject
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class AppUpdateTest {
    private val base = "https://github.com/${AppReleases.REPOSITORY}/releases/download/v0.7.1-rc.20261201.89"
    private fun release(tag: String = "v0.7.1-rc.20261201.89", draft: Boolean = false) = """{"tag_name":"$tag","name":"Codex Pocket 0.7.1","draft":$draft,
        "html_url":"https://github.com/${AppReleases.REPOSITORY}/releases/tag/$tag","body":"# 标题\r\n\r\n改进了**灵感**。\r\n\r\n## 安装\r\n\r\n- Android：装 `APK`\r\n- [说明](https://a.b)",
        "assets":[{"name":"codex-pocket-0.7.1-rc.20261201.89.apk","size":2048,"browser_download_url":"$base/codex-pocket-0.7.1-rc.20261201.89.apk"},
        {"name":"evil.apk","size":1,"browser_download_url":"https://example.com/evil.apk"},
        {"name":"SHA256SUMS.txt","size":90,"browser_download_url":"$base/SHA256SUMS.txt"}]}"""

    @Test fun aLaterVersionIsToldFromTheSameOrAnEarlierOne() {
        assertTrue(AppReleases.newer("v0.7.1-rc.20261201.89", "0.7.1-rc.20261130.88"))
        assertTrue(AppReleases.newer("0.7.2-rc.20261101.1", "0.7.1-rc.20261130.88"))
        assertTrue("The version itself follows its release candidates", AppReleases.newer("0.7.1", "0.7.1-rc.20261130.88"))
        assertFalse(AppReleases.newer("0.7.1-rc.20261130.88", "0.7.1-rc.20261130.88"))
        assertFalse(AppReleases.newer("0.7.1-rc.20261129.82", "0.7.1-rc.20261130.88"))
        assertFalse(AppReleases.newer("0.7.1-rc.20261130.88", "0.7.1"))
        assertFalse(AppReleases.newer("0.6.6", "0.7.1-rc.20261130.88"))
        assertFalse(AppReleases.newer("not a version", "0.7.1"))
    }

    @Test fun aReleaseIsReadWithOnlyTheFilesPublishedByTheProjectItself() {
        val read = AppReleases.parse(pocketJson.parseToJsonElement(release()).jsonObject)!!
        assertEquals("0.7.1-rc.20261201.89", read.version)
        assertEquals("$base/codex-pocket-0.7.1-rc.20261201.89.apk", read.apk)
        assertEquals("$base/SHA256SUMS.txt", read.sums)
        assertEquals(2048, read.size)
        assertEquals(listOf(AppReleaseLine("改进了灵感。"), AppReleaseLine("安装", heading = true), AppReleaseLine("Android：装 APK", point = true), AppReleaseLine("说明", point = true)),
            AppReleases.lines(read.notes))
        assertNull(AppReleases.parse(pocketJson.parseToJsonElement(release(draft = true)).jsonObject))
        assertNull(AppReleases.parse(pocketJson.parseToJsonElement(release(tag = "nightly")).jsonObject))
        val sum = "ab".repeat(32)
        assertEquals(sum, AppReleases.checksum("${"cd".repeat(32)}  other.apk\n${sum.uppercase()} *codex-pocket-0.7.1-rc.20261201.89.apk\n", "codex-pocket-0.7.1-rc.20261201.89.apk"))
        assertNull(AppReleases.checksum("short  codex.apk", "codex.apk"))
        assertEquals("56.9 MB", AppReleases.megabytes(59_614_012))
    }

    private fun client(answers: (String) -> Pair<Int, ByteArray>) = OkHttpClient.Builder().addInterceptor(Interceptor { chain ->
        val (code, body) = answers(chain.request().url.toString())
        Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(code).message("x")
            .body(body.toResponseBody("application/octet-stream".toMediaType())).build()
    }).build()

    private fun settled(updater: AppUpdater) = runBlocking { withTimeout(10_000) { updater.state.first { it !is AppUpdateState.Checking && it !is AppUpdateState.Downloading && it !is AppUpdateState.Idle } } }

    @Test fun thePublishedManifestWorksWhenTheAnonymousApiIsRateLimited() {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val manifest = """{"schema":1,"product":"Codex Pocket","version":"1.0.4",
            "release":{"title":"Pocket 1.0.4","notes":"修复图片显示"},
            "files":[{"path":"Codex-Pocket-1.0.4-arm64.apk","bytes":2048,"sha256":"${"ab".repeat(32)}"}]}"""
        val requested = mutableListOf<String>()
        val updater = AppUpdater(context, "1.0.1", client { url ->
            requested.add(url)
            if (url == "https://github.com/${AppReleases.REPOSITORY}/releases/latest/download/release-manifest.json")
                200 to manifest.toByteArray() else 403 to "API rate limit exceeded".toByteArray()
        })
        updater.check()
        val state = settled(updater)
        assertTrue("The static published inventory must not need the API: $state", state is AppUpdateState.Available)
        val found = (state as AppUpdateState.Available).release
        assertEquals("1.0.4", found.version)
        assertEquals("修复图片显示", found.notes)
        assertEquals("https://github.com/${AppReleases.REPOSITORY}/releases/download/v1.0.4/Codex-Pocket-1.0.4-arm64.apk", found.apk)
        assertFalse(requested.any { it.contains("api.github.com") })
    }

    @Test fun malformedReleaseDataCannotSayTheInstalledVersionIsCurrent() {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val updater = AppUpdater(context, "1.0.4", client { 200 to "{}".toByteArray() })
        updater.check()
        val state = settled(updater)
        assertTrue("A missing version is a bad response, not proof of being current: $state", state is AppUpdateState.Failed)
        assertTrue((state as AppUpdateState.Failed).reason.contains("版本信息"))
    }

    @Test fun manifestRejectsForeignOrAmbiguousFilesAndUsesItsDigestForDownloads() {
        fun manifest(path: String = "pocket-1.0.5.apk", hash: String = "ab".repeat(32), version: String = "1.0.5") =
            """{"schema":1,"product":"Codex Pocket","version":"$version","files":[{"path":"$path","bytes":2048,"sha256":"$hash"}]}"""
        for (path in listOf("../pocket.apk", "https://evil.test/pocket.apk", "folder/pocket.apk", "pocket%2fother.apk")) {
            assertNull(AppReleases.parse(pocketJson.parseToJsonElement(manifest(path)).jsonObject))
        }
        assertNull(AppReleases.parse(pocketJson.parseToJsonElement(manifest(hash = "short")).jsonObject))
        assertNull(AppReleases.parse(pocketJson.parseToJsonElement(manifest(version = "1.0.5-preview.1")).jsonObject))
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        java.io.File(context.cacheDir, "update").deleteRecursively()
        val updater = AppUpdater(context, "1.0.4", client { url ->
            when {
                url == AppReleases.LATEST -> 200 to manifest().toByteArray()
                url.endsWith(".apk") -> 200 to ByteArray(2048) { 7 }
                else -> 503 to ByteArray(0)
            }
        })
        updater.check()
        assertTrue(settled(updater) is AppUpdateState.Available)
        updater.download()
        assertTrue((settled(updater) as AppUpdateState.Failed).reason.contains("校验值"))
        assertTrue(java.io.File(context.cacheDir, "update").listFiles().orEmpty().isEmpty())
    }

    @Test fun githubThrottlingIsNotReportedAsNoConnection() {
        val http = OkHttpClient.Builder().addInterceptor { chain ->
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(403).message("Forbidden")
                .header("X-RateLimit-Remaining", "0").header("X-RateLimit-Reset", "1796707293")
                .body("rate limit exceeded".toResponseBody()).build()
        }.build()
        val updater = AppUpdater(ApplicationProvider.getApplicationContext(), "1.0.4", http)
        updater.check()
        val state = settled(updater) as AppUpdateState.Failed
        assertTrue(state.reason, state.reason.contains("频繁"))
        assertFalse(state.reason.contains("没连上"))
    }

    @Test fun lookingFindsANewerVersionOrSaysThereIsNoneAndADownloadThatDoesNotCheckOutIsNotKept() {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val apk = ByteArray(2048) { 7 }
        var sums = "${"00".repeat(32)}  codex-pocket-0.7.1-rc.20261201.89.apk"
        val http = client { url -> when {
            url == AppReleases.LATEST -> 200 to release().toByteArray()
            url.endsWith("SHA256SUMS.txt") -> 200 to sums.toByteArray()
            url.endsWith(".apk") -> 200 to apk
            else -> 404 to ByteArray(0)
        } }
        val current = AppUpdater(context, "0.7.1-rc.20261201.89", http)
        current.check()
        assertTrue(settled(current) is AppUpdateState.Current)
        assertNull(current.known.value)

        val older = AppUpdater(context, "0.7.1-rc.20261130.88", http)
        older.check()
        val available = settled(older) as AppUpdateState.Available
        assertEquals("0.7.1-rc.20261201.89", available.release.version)
        assertEquals("0.7.1-rc.20261201.89", older.known.value)
        // The published checksum does not match what came down: nothing is kept to install.
        older.download()
        val refused = settled(older) as AppUpdateState.Failed
        assertTrue(refused.reason, "校验值" in refused.reason)
        assertTrue(java.io.File(context.cacheDir, "update").listFiles().orEmpty().isEmpty())
        // With the right checksum the bytes arrive, but they are not an installable package of this app: still not kept.
        sums = java.security.MessageDigest.getInstance("SHA-256").digest(apk).joinToString("") { "%02x".format(it) } + "  codex-pocket-0.7.1-rc.20261201.89.apk"
        older.download()
        assertTrue((settled(older) as AppUpdateState.Failed).reason.contains("不是这个应用的安装包"))
        assertTrue(java.io.File(context.cacheDir, "update").listFiles().orEmpty().isEmpty())
        // No network: a look the user asked for says so; the daily one says nothing.
        val offline = AppUpdater(context, "0.7.1-rc.20261130.88", client { 503 to ByteArray(0) })
        offline.check()
        assertTrue(settled(offline) is AppUpdateState.Failed)
    }

    @Test fun theDailyLookFetchesANewerVersionByItselfAndOffersItOnce() {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        context.getSharedPreferences("app-update", android.content.Context.MODE_PRIVATE).edit().clear().commit()
        java.io.File(context.cacheDir, "update").deleteRecursively()
        val apk = ByteArray(2048) { 7 }
        val sums = java.security.MessageDigest.getInstance("SHA-256").digest(apk).joinToString("") { "%02x".format(it) } + "  codex-pocket-0.7.1-rc.20261201.89.apk"
        var downloads = 0
        var fails = false
        val http = client { url -> when {
            url == AppReleases.LATEST -> 200 to release().toByteArray()
            url.endsWith("SHA256SUMS.txt") -> 200 to sums.toByteArray()
            url.endsWith(".apk") -> { downloads++; if (fails) 500 to ByteArray(0) else 200 to apk }
            else -> 404 to ByteArray(0)
        } }
        var now = 10L * 24 * 60 * 60 * 1000
        var wifi = false
        fun updater() = AppUpdater(context, "0.7.1-rc.20261130.88", http, { now }, { wifi }).also { made ->
            made.verify = { release, file -> AppUpdateState.Ready(release, file) }
        }
        // On a network that is paid for nothing is fetched: the newer version is only known.
        val metered = updater()
        metered.checkQuietly()
        assertTrue(settled(metered) is AppUpdateState.Available)
        assertEquals(0, downloads); assertNull(metered.offer.value)
        // It is tried again within the hour only once that hour has passed, and a download that fails says nothing.
        wifi = true; fails = true
        metered.checkQuietly()
        assertEquals("Not again so soon", 0, downloads)
        now += 61L * 60 * 1000
        metered.checkQuietly()
        runBlocking { withTimeout(10_000) { while (downloads == 0 || metered.state.value !is AppUpdateState.Available) kotlinx.coroutines.delay(10) } }
        assertNull(metered.offer.value)
        // On Wi-Fi it comes down, is checked, and is offered.
        fails = false; now += 61L * 60 * 1000
        metered.checkQuietly()
        val ready = runBlocking { withTimeout(10_000) { metered.state.first { it is AppUpdateState.Ready } } } as AppUpdateState.Ready
        assertTrue(ready.file.isFile)
        assertEquals("0.7.1-rc.20261201.89", runBlocking { withTimeout(10_000) { metered.offer.first { it != null } } }!!.release.version)
        // Answered either way, this version is not brought up again, by this look or the next process's.
        metered.answerOffer()
        assertNull(metered.offer.value)
        val later = updater()
        now += 25L * 60 * 60 * 1000
        later.checkQuietly()
        assertTrue(settled(later) is AppUpdateState.Ready)
        assertNull(later.offer.value)
        // With fetching by itself turned off the look only looks.
        java.io.File(context.cacheDir, "update").deleteRecursively()
        val manual = updater().also { it.setAutomatic(false) }
        val before = downloads
        now += 25L * 60 * 60 * 1000
        manual.checkQuietly()
        assertTrue(settled(manual) is AppUpdateState.Available)
        assertEquals(before, downloads)
        manual.setAutomatic(true)
    }
}
