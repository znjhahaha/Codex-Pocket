package dev.codexpocket.app.data

import android.content.res.AssetManager
import android.os.Build
import dev.codexpocket.app.BuildConfig
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

internal data class PhoneEngineState(val versions: PhoneEngineVersions? = null, val enabled: Boolean = false,
    val offer: PhoneEngineRelease? = null, val previous: Boolean = false, val pending: Boolean = false,
    val busy: Boolean = false, val message: String? = null, val events: List<String> = emptyList())

internal class PhoneEngineUpdates(private val layout: LocalRuntimeLayout, private val assets: AssetManager,
    private val scope: CoroutineScope, private val linux: PhoneLinuxEnvironment, private val lock: Any,
    private val idle: () -> Boolean) {
    private val view = MutableStateFlow(PhoneEngineState())
    val state = view.asStateFlow()
    private val probe = PhoneEngineProbe(layout)
    private val image = File(layout.root, "linux/rootfs")
    private var checking = false
    private var store: PhoneEngineStore? = null
    private var feed: PhoneEngineFeed? = null

    private fun configured(): PhoneEngineStore? {
        store?.let { return it }
        if (!allowed(BuildConfig.DEBUG, BuildConfig.APPLICATION_ID)) return null
        if (!File(image, ".pocket-environment.json").isFile) return null
        val abi = PhoneLinuxManifest.parse(File(image, ".pocket-environment.json").readText()).abi
        if (abi !in Build.SUPPORTED_ABIS) return null
        val prefix = "phone-linux/$abi"
        if ("engine-feed.json" !in assets.list(prefix).orEmpty()) return null
        val config = assets.open("$prefix/engine-feed.json").bufferedReader().use { it.readText() }
        val channel = PhoneEngineFeed(abi, BuildConfig.VERSION_CODE, PhoneEngineProbe.rootfsVersion(image), config)
        feed = channel
        return PhoneEngineStore(layout, channel).also { store = it }
    }

    fun applyCurrent() {
        val storage = configured() ?: return
        val selection = storage.selection()
        val base = layout.guestRuntime
        layout.useRuntime(storage.selectBaseOrVerified(base, selection.current), mountedAt = base)
    }

    fun start(base: File, recover: () -> Unit, run: (Boolean) -> Int): Int {
        val storage = configured() ?: return run(false)
        val before = storage.selection()
        return try {
            storage.start(base, idle, { run(storage.selection().trial) }, recover)
        } finally {
            val selected = storage.selection()
            if (before.pending != null || before.current != selected.current) {
                view.value = view.value.copy(previous = selected.previous != null, pending = selected.pending != null,
                    versions = null, events = storage.events(), message = when {
                        selected.pending != null -> "等待下次空闲启动"
                        selected.current == before.pending -> "已切换运行版本"
                        else -> "启动未通过，已恢复原版"
                    })
                inspect()
            }
        }
    }

    private fun task(work: () -> Unit) {
        synchronized(this) {
            if (checking) return
            checking = true
        }
        view.value = view.value.copy(busy = true)
        scope.launch {
            try { work() }
            catch (_: IncompatiblePhoneEngine) { failure("此版本与手机环境不兼容", "incompatible") }
            catch (_: Exception) { failure("操作未完成，原版本已保留", "failed") }
            finally { view.value = view.value.copy(busy = false); synchronized(this@PhoneEngineUpdates) { checking = false } }
        }
    }
    private fun failure(message: String, event: String) {
        store?.record(event)
        view.value = view.value.copy(message = message, offer = null, events = store?.events().orEmpty())
    }

    fun inspect() = task {
        val base = linux.installedBase() ?: return@task
        val (storage, selected, active) = synchronized(lock) {
            val storage = configured()
            val selected = storage?.selection()
            Triple(storage, selected, if (storage == null) base else storage.selectBaseOrVerified(base, selected!!.current))
        }
        val versions = probe.inspect(active)
        synchronized(lock) {
            val current = storage?.selection()
            val latest = if (current?.current == selected?.current) versions else probe.inspect(layout.runtime)
            view.value = view.value.copy(versions = latest, enabled = storage != null, previous = current?.previous != null,
                pending = current?.pending != null, events = storage?.events().orEmpty())
        }
    }

    fun checkUpdates() = task {
        val storage = requireNotNull(store)
        view.value = view.value.copy(offer = null, message = "正在检查引擎更新")
        val release = requireNotNull(feed).check()
        val selected = storage.selection()
        val update = release.takeIf { it.serial > selected.serial && it.id != selected.current && selected.pending == null }
        storage.record("checked " + release.codex)
        view.value = view.value.copy(offer = update, events = storage.events(),
            message = if (update == null) "没有可用的引擎更新" else null)
    }

    fun install() = task {
        val storage = requireNotNull(store)
        val release = requireNotNull(view.value.offer)
        storage.download(release) { count, total ->
            val percent = (count * 100 / total).toInt()
            view.value = view.value.copy(message = "正在下载引擎 · $percent%")
        }
        view.value = view.value.copy(message = "正在验证引擎和助手")
        storage.stage(release) { dir, expected -> probe.inspect(dir, expected) }
        queue(storage, release)
    }

    fun restore() = task {
        val storage = requireNotNull(store)
        val previous = requireNotNull(storage.selection().previous)
        val base = requireNotNull(linux.installedBase())
        storage.probePrevious(base, previous) { dir, expected -> probe.inspect(dir, expected, validate = true) }
        queue(storage, null)
    }

    private fun queue(storage: PhoneEngineStore, release: PhoneEngineRelease?) = synchronized(lock) {
        storage.request(release)
        view.value = view.value.copy(offer = null, pending = true, events = storage.events(), message = "等待下次空闲启动")
    }

    companion object {
        // No release opt-in until upgrade, failure recovery and existing data pass on physical ARM64.
        fun allowed(debug: Boolean, packageName: String) = debug && packageName.startsWith("dev.codexpocket.app.qa")
    }
}
