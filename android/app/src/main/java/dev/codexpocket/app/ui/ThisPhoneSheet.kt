package dev.codexpocket.app.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.codexpocket.app.PocketApplication
import dev.codexpocket.app.data.PhoneEngineState
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import dev.codexpocket.app.data.LocalAccess
import dev.codexpocket.app.data.LocalAccount
import dev.codexpocket.app.data.LocalProviderDraft
import dev.codexpocket.app.data.LocalProviderModelLoader
import dev.codexpocket.app.data.LocalProviderModelResult
import dev.codexpocket.app.data.LocalProviderModelProblem
import dev.codexpocket.app.data.LocalProjects
import dev.codexpocket.app.data.PhoneLinuxProgress
import dev.codexpocket.app.ui.kit.*

/** Running Codex on this phone: start it, choose the model service it uses, stop it. */
@Composable
internal fun ThisPhoneSheet(added: Boolean, account: LocalAccount, progress: String?, onDismiss: () -> Unit, onStart: () -> Unit,
    onChatGpt: () -> Unit, onRefresh: () -> Unit, onStop: () -> Unit,
    access: LocalAccess = LocalAccess(), applying: Boolean = false, onUseProvider: (String?) -> Unit = {},
    onSaveProvider: (LocalProviderDraft) -> Boolean = { false }, onRemoveProvider: (String) -> Unit = {}, onSignOut: () -> Unit = {},
    projects: LocalProjects = LocalProjects(), onImport: (Uri) -> Unit = {}, onExport: (String, Uri) -> Unit = { _, _ -> },
    onFetchModels: LocalProviderModelLoader = { LocalProviderModelResult.Failed(LocalProviderModelProblem.Network) },
    environment: PhoneLinuxProgress? = null, providerActions: ThisPhoneProviderActions = ThisPhoneProviderActions()) {
    val context = LocalContext.current
    var exporting by remember { mutableStateOf<String?>(null) }
    val pickArchive = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> if (uri != null) onImport(uri) }
    val pickDestination = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/zip")) { uri ->
        val name = exporting; exporting = null
        if (uri != null && name != null) onExport(name, uri)
    }
    PSheet("此手机", onDismiss, subtitle = "Codex 直接在手机上运行，不需要电脑", maxHeightFraction = .9f) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(20.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            PText("在应用私有目录中使用 Bash、Git、Python 和 Node。工具遵循会话中选择的权限；支持的隔离模式会在启动时验证，可在对话的权限菜单中查看。",
                style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
            environment?.let { PhoneEnvironmentStatus(it) }
            if (!added) {
                if (environment == null) progress?.let { PocketProgressStatus(it) }
                val label = when {
                    environment?.paused == true -> "继续下载"
                    environment?.failed == true -> "重试"
                    else -> "在此手机上运行"
                }
                PButton(label, onStart, Modifier.fillMaxWidth().testTag("this-phone-start"), enabled = progress == null && environment?.active != true)
                return@Column
            }
            if (environment?.failed == true || environment?.paused == true || environment?.pending == true) {
                PButton(if (environment.pending) "下载并安装" else if (environment.paused) "继续下载" else "重试", onStart,
                    Modifier.fillMaxWidth().testTag("this-phone-environment-retry"), enabled = progress == null)
            }
            // With nothing to run yet there is no account to read and no service to choose: the download is the page.
            if (environment?.active == true || environment?.required == true) return@Column
            ThisPhoneProviders(access, applying, onUseProvider, onSaveProvider, onRemoveProvider, onFetchModels, providerActions) {
                when (account) {
                    LocalAccount.Unknown, LocalAccount.Checking -> PocketProgressStatus("正在读取登录状态", Modifier.testTag("this-phone-checking"))
                    is LocalAccount.SignedIn -> {
                        PText("已登录 · ${account.label}", Modifier.testTag("this-phone-signed-in"), style = Pocket.type.titleSmall)
                        PButton("退出登录", onSignOut, Modifier.fillMaxWidth().testTag("this-phone-sign-out"), kind = PButtonKind.Secondary)
                    }
                    is LocalAccount.Code -> {
                        PText("在浏览器中打开登录页面，输入下面的一次性验证码。", style = Pocket.type.body)
                        PText(account.code, Modifier.testTag("this-phone-code"), style = Pocket.type.headline)
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            PButton("打开登录页面", { runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(account.url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) } },
                                Modifier.weight(1f).testTag("this-phone-open-login"))
                            PButton("复制验证码", { context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("Codex", account.code)) },
                                Modifier.weight(1f), kind = PButtonKind.Secondary)
                        }
                        PocketProgressStatus("等待你在浏览器中完成登录")
                        PButton("取消登录", onRefresh, Modifier.fillMaxWidth().testTag("this-phone-cancel-login"), kind = PButtonKind.Secondary)
                    }
                    LocalAccount.SignedOut, is LocalAccount.Failed -> {
                        if (account is LocalAccount.Failed) PText(account.reason, Modifier.testTag("this-phone-failed"), style = Pocket.type.body, color = Pocket.colors.danger)
                        else PText("尚未登录。登录 OpenAI 账号，或在上面添加第三方服务后才能开始对话。", style = Pocket.type.body)
                        PButton("用 ChatGPT 账号登录", onChatGpt, Modifier.fillMaxWidth().testTag("this-phone-chatgpt"))
                        if (account is LocalAccount.Failed) PButton("重新读取登录状态", onRefresh, Modifier.fillMaxWidth(), kind = PButtonKind.Secondary)
                    }
                }
            }
            (context.applicationContext as? PocketApplication)?.let { app ->
                val engine = remember(app) { app.locations.thisPhone.engine }
                val info by engine.state.collectAsStateWithLifecycle()
                LaunchedEffect(engine, applying) { if (!applying) engine.inspect() }
                PhoneEnginePanel(info, engine::checkUpdates, engine::install, engine::restore)
            }
            PText("项目文件", style = Pocket.type.titleSmall)
            PText("手机上的项目放在本应用的私有目录里。用压缩包把代码带进来，或把改好的项目带出去。", style = Pocket.type.caption, color = Pocket.colors.inkMuted)
            projects.names.forEach { name ->
                Row(Modifier.fillMaxWidth().testTag("this-phone-project:$name"), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    PText(name, Modifier.weight(1f), style = Pocket.type.body)
                    PButton("导出", { exporting = name; pickDestination.launch("$name.zip") }, Modifier.testTag("this-phone-export:$name"),
                        kind = PButtonKind.Secondary, enabled = !projects.busy)
                }
            }
            if (projects.busy) PocketProgressStatus("正在处理项目文件", Modifier.testTag("this-phone-transfer"))
            projects.notice?.let { PText(it, Modifier.testTag("this-phone-transfer-notice"), style = Pocket.type.bodySmall) }
            PButton("导入项目压缩包", { pickArchive.launch(arrayOf("application/zip", "application/x-zip-compressed", "application/octet-stream")) },
                Modifier.fillMaxWidth().testTag("this-phone-import"), kind = PButtonKind.Secondary, enabled = !projects.busy)
            PButton("停止在此手机上运行", onStop, Modifier.fillMaxWidth().testTag("this-phone-stop"), kind = PButtonKind.Danger)
            PText("停止会结束手机上正在进行的任务；会话记录和登录信息会保留，再次选择“此手机”即可继续。", style = Pocket.type.caption, color = Pocket.colors.inkMuted)
        }
    }
}

/**
 * What this phone still has to fetch before Codex can run on it, and the fetching as it goes: the arrow keeps dropping
 * onto its tray inside a ring that fills with what has come down, the step being taken is named under it, and the
 * numbers roll. Waiting to be asked, paused or failed, the same picture stands still.
 */
@Composable
private fun PhoneEnvironmentStatus(environment: PhoneLinuxProgress) {
    val c = Pocket.colors
    val total = environment.totalBytes
    val bytes = environment.downloadedBytes
    // What has come down so far stays on the ring while the download is paused or has stopped.
    val kept = if (total != null && total > 0 && bytes != null) (bytes.toFloat() / total).coerceIn(0f, 1f) else 0f
    val fraction = if (environment.active) environment.fraction?.takeIf { it.isFinite() }?.coerceIn(0f, 1f) else kept
    val tint = if (environment.failed) c.danger else c.accent
    Column(Modifier.fillMaxWidth().clip(PocketRadii.card).background(c.sunken).padding(horizontal = 16.dp, vertical = 18.dp).testTag("this-phone-environment"),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.size(84.dp).then(if (environment.active) Modifier.testTag("this-phone-download-progress").semantics {
            progressBarRangeInfo = fraction?.let { ProgressBarRangeInfo(it, 0f..1f) } ?: ProgressBarRangeInfo.Indeterminate
        } else Modifier), contentAlignment = Alignment.Center) {
            // A step that cannot say how far it is (checking what came down) turns; the others fill.
            if (fraction == null) PSpinner(Modifier.fillMaxSize().padding(2.dp), 4.dp, tint)
            else PRing(fraction, Modifier.fillMaxSize().padding(2.dp), stroke = 4.dp, color = tint)
            PLoopGlyph(IconGlyphs.Download, environment.active, Modifier.size(30.dp), tint = if (environment.failed) c.danger else c.ink, millis = 1300)
        }
        if (environment.active && fraction != null) PRollingNumber((fraction * 100).toDouble(), "${(fraction * 100).toInt()}%",
            Modifier.testTag("this-phone-download-percent"), style = Pocket.type.titleLarge) { "${it.toInt()}%" }
        PSwapText(environment.message, Modifier.testTag("this-phone-environment-message"), style = Pocket.type.bodySmall,
            color = if (environment.failed) c.danger else c.inkMuted, maxLines = 2, contentAlignment = Alignment.Center)
        if (total != null) PText(if (bytes == null) "下载大小 ${phoneEnvironmentBytes(total)}" else "${phoneEnvironmentBytes(bytes)} / ${phoneEnvironmentBytes(total)}",
            Modifier.testTag("this-phone-download-size"), style = Pocket.type.caption, color = c.inkMuted)
        if (environment.pending) PText("只需要下载一次；以后更新应用，装好的环境和项目都会留着。", style = Pocket.type.caption, color = c.inkFaint,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        if (environment.active) environment.cancel?.let { cancel -> PTextAction("暂停下载", cancel, Modifier.testTag("this-phone-download-pause"), tint = c.inkMuted) }
    }
}

@Composable
internal fun PhoneEnginePanel(state: PhoneEngineState, check: () -> Unit, install: () -> Unit, restore: () -> Unit) {
    val versions = state.versions ?: return
    var logs by remember { mutableStateOf(false) }
    var notes by remember(state.offer?.id) { mutableStateOf(false) }
    PSection("运行环境", Modifier.testTag("engine-panel").pocketResize()) {
        for ((name, value) in listOf("Codex 引擎" to versions.codex, "Linux" to versions.linux, "Pocket 助手" to versions.agent)) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PText(name, Modifier.weight(1f), style = Pocket.type.bodySmall)
                PText(value ?: "未能读取", Modifier.widthIn(max = 164.dp), style = Pocket.type.bodySmall,
                    color = Pocket.colors.inkMuted, translate = value == null)
            }
        }
        if (!state.enabled) return@PSection
        PDivider()
        state.message?.let { PText(it, Modifier.padding(12.dp), style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted) }
        if (state.pending && state.message == null) PText("等待下次空闲启动", Modifier.padding(12.dp), style = Pocket.type.bodySmall)
        if (!state.pending) {
            PRow("检查引擎更新", check, Modifier.testTag("engine-check"), icon = PocketIcons.Refresh, enabled = !state.busy)
            state.offer?.let { release ->
                PRow("更新说明", { notes = !notes }, Modifier.testTag("engine-notes"), icon = PocketIcons.Info,
                    subtitle = "Codex ${release.codex} · ${phoneEnvironmentBytes(release.manifest.archiveBytes)}")
                PExpand(notes) {
                    PText(release.notes, Modifier.padding(12.dp), style = Pocket.type.bodySmall, translate = false)
                }
                PButton("下载并安装引擎", install, Modifier.fillMaxWidth().testTag("engine-install"), enabled = !state.busy, leading = PocketIcons.Download)
            }
            if (state.previous) PRow("恢复上一个版本", restore, Modifier.testTag("engine-restore"), icon = PocketIcons.ArrowBack, enabled = !state.busy)
        }
        if (state.events.isNotEmpty()) {
            PRow("更新日志", { logs = !logs }, Modifier.testTag("engine-log"))
            PExpand(logs) {
                Column(Modifier.padding(12.dp)) {
                    state.events.forEach { line ->
                        val time = line.substringBefore(' ').toLongOrNull()?.let { java.text.DateFormat.getDateTimeInstance(
                            java.text.DateFormat.SHORT, java.text.DateFormat.SHORT).format(java.util.Date(it)) }
                        val event = line.substringAfter(' ')
                        val description = when (event.substringBefore(' ')) {
                            "checked" -> "已检查引擎版本"
                            "queued" -> "等待下次空闲启动"
                            "active" -> "已切换运行版本"
                            "incompatible" -> "此版本与手机环境不兼容"
                            "reverted", "interrupted" -> "启动未通过，已恢复原版"
                            else -> "操作未完成，原版本已保留"
                        }
                        PText(description, style = Pocket.type.bodySmall)
                        PText(listOfNotNull(time, event.substringAfter(' ', "").ifBlank { null }).joinToString(" · "),
                            style = Pocket.type.caption, color = Pocket.colors.inkMuted, translate = false)
                    }
                }
            }
        }
    }
}

private fun phoneEnvironmentBytes(bytes: Long): String = when {
    bytes >= 1024L * 1024 * 1024 -> String.format(java.util.Locale.ROOT, "%.2f GB", bytes / (1024.0 * 1024 * 1024))
    bytes < 1024L * 1024 -> String.format(java.util.Locale.ROOT, "%.1f KB", bytes / 1024.0)
    else -> String.format(java.util.Locale.ROOT, "%.1f MB", bytes / (1024.0 * 1024))
}
