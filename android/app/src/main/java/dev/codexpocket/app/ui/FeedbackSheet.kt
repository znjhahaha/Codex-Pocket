package dev.codexpocket.app.ui

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.BuildConfig
import dev.codexpocket.app.data.PocketState
import dev.codexpocket.app.data.RuntimeInfo
import dev.codexpocket.app.data.agentDisplayName
import dev.codexpocket.app.ui.kit.*

internal const val FeedbackIssues = "https://github.com/znjhahaha/Codex-Pocket/issues/new"

/** Where a report came from: versions and whether the computer is reachable. No names, paths, addresses or conversation text. */
internal fun feedbackReport(app: String, code: Int, build: String, android: String, api: Int, device: String, locale: String,
    paired: Boolean, online: Boolean, runtimes: List<RuntimeInfo>): String = buildString {
    appendLine("App: $app ($code), build $build")
    appendLine("Android: $android (API $api), $device")
    appendLine("Locale: $locale")
    appendLine(when { !paired -> "Computer: not paired"; online -> "Computer: online"; else -> "Computer: offline" })
    runtimes.forEach { r ->
        appendLine("Runtime: ${r.source}, ${agentDisplayName(r.agent, r.agentName)} ${r.version.ifBlank { "?" }}, Pocket ${r.helperVersion ?: "?"}, bridge ${r.bridgeVersion ?: "-"}, ${if (r.online) "online" else "offline"}")
    }
}.trimEnd()

internal fun feedbackUrl(report: String): String =
    "$FeedbackIssues?body=" + Uri.encode("**What happened / 问题描述**\n\n\n**Steps to reproduce / 复现步骤**\n\n\n---\n```\n$report\n```\n")

private fun openFeedback(context: Context, report: String) {
    runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(feedbackUrl(report))).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
}

@Composable
internal fun FeedbackRow(s: PocketState) {
    var open by remember { mutableStateOf(false) }
    PocketActionRow("反馈问题", PocketIcons.ChatBubbleOutline, { open = true }, subtitle = "到 GitHub 提交，附带版本信息，不含对话内容")
    if (!open) return
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val locale = LocalConfiguration.current.locales[0].toLanguageTag()
    val report = remember(s.paired, s.online, s.runtimes, locale) {
        feedbackReport(BuildConfig.VERSION_NAME, BuildConfig.VERSION_CODE, BuildConfig.POCKET_BUILD_ID, Build.VERSION.RELEASE.orEmpty(),
            Build.VERSION.SDK_INT, "${Build.MANUFACTURER} ${Build.MODEL}", locale, s.paired, s.online, s.runtimes)
    }
    var copied by remember { mutableStateOf(false) }
    PSheet("反馈问题", { open = false }, maxHeightFraction = .7f) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            PText("提交时会带上下面这些信息。里面只有版本和连接状态，没有电脑名、路径或对话内容。", style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
            PCard(Modifier.fillMaxWidth()) {
                SelectionContainer { PText(report, Modifier.padding(12.dp).testTag("feedback-report"), style = Pocket.type.labelSmall, translate = false) }
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                PButton(if (copied) "已复制" else "复制信息", { clipboard.setText(AnnotatedString(report)); copied = true },
                    Modifier.weight(1f).testTag("feedback-copy"), kind = PButtonKind.Secondary)
                PButton("去 GitHub 提交", { openFeedback(context, report); open = false }, Modifier.weight(1f).testTag("feedback-open"))
            }
        }
    }
}
