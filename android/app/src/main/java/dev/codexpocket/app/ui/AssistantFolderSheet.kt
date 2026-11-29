package dev.codexpocket.app.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*

/** A material parent on the paired computer. Never borrows a task's project directory. */
@Composable internal fun AssistantFolderSheet(state: AssistantUiState, title: String, confirmLabel: String,
    connected: Boolean, busy: Boolean, initialFolder: String? = null, feedback: String? = null,
    onRefresh: (() -> Unit)? = null, onDismiss: () -> Unit, onConfirm: (String?) -> Unit) {
    var custom by rememberSaveable { mutableStateOf(initialFolder != null) }
    var path by rememberSaveable { mutableStateOf(initialFolder.orEmpty()) }
    val validation = runCatching { if (custom) {
        require(path.isNotBlank()) { "请输入电脑上的完整目录路径" }
        assistantStorageFolder(path)
    } else null }
    PSheet(title, onDismiss, maxHeightFraction = .82f) {
        Column(Modifier.fillMaxWidth().weight(1f, fill = false).verticalScroll(rememberScrollState())
            .testTag("assistant-folder-sheet").padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            PSection("会话资料父目录") {
                PRow("沿用电脑默认目录", { custom = false }, Modifier.testTag("assistant-folder-default"), icon = PocketIcons.Folder,
                    subtitle = state.snapshot?.defaultFolder ?: "未配置时使用 Pocket 专用资料目录", selected = !custom, enabled = !busy)
                PRow("选择其他目录", { custom = true }, Modifier.testTag("assistant-folder-custom"), icon = PocketIcons.Edit,
                    selected = custom, enabled = !busy)
            }
            if (custom) {
                PTextField(path, { path = it }, Modifier.testTag("assistant-folder-path"), label = "电脑上的绝对路径",
                    placeholder = "D:\\Pocket\\Conversations", singleLine = true, enabled = !busy,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false))
                validation.exceptionOrNull()?.message?.let { PText(it, Modifier.testTag("assistant-folder-validation"), style = Pocket.type.bodySmall, color = Pocket.colors.warning) }
            }
            val folders = state.storageFolders()
            if (folders.isNotEmpty()) PSection("已有资料目录") {
                folders.forEach { folder -> PRow(folder, { path = folder; custom = true },
                    Modifier.testTag("assistant-folder-choice:$folder"), icon = PocketIcons.Folder,
                    selected = custom && nativeProjectPathKey(path) == nativeProjectPathKey(folder), enabled = !busy) }
            }
            PText("电脑会核验目录，并为每个新会话创建独立子目录。这里保存会话资料，任务仍使用所选项目的工作目录。",
                style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
            feedback?.let { PText(it, Modifier.testTag("assistant-folder-feedback"), style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted) }
            if (onRefresh != null) PTextAction("重新读取目录", onRefresh, Modifier.testTag("assistant-folder-read"), enabled = connected && !busy)
            if (!connected && LocalConnectionLoading.current) PocketProgressStatus("正在连接电脑")
            else if (!connected) PText("连接电脑后可保存目录。", style = Pocket.type.bodySmall, color = Pocket.colors.warning)
            PButton(confirmLabel, { onConfirm(validation.getOrThrow()) }, Modifier.fillMaxWidth().testTag("assistant-folder-confirm"),
                enabled = connected && !busy && validation.isSuccess, haptic = PocketHaptic.Confirm)
            Spacer(Modifier.height(8.dp))
        }
    }
}
