package dev.codexpocket.app.data

/** The remote computer validates existence, ownership and permissions. No phone path is used. */
fun assistantStorageFolder(value: String?): String? {
    val folder = value?.takeIf(String::isNotBlank) ?: return null
    require(folder.toByteArray(Charsets.UTF_8).size <= 4096 && folder.none(Char::isISOControl)) { "目录路径过长或包含控制字符" }
    require(!folder.startsWith("\\\\") && !folder.startsWith("//")) { "请选择电脑本地目录，不支持网络共享路径" }
    require(folder.startsWith('/') || Regex("""^[A-Za-z]:[/\\]""").containsMatchIn(folder)) { "请输入电脑上的绝对路径，例如 D:\\Pocket\\Conversations" }
    require(folder.split('/', '\\').none { it == ".." }) { "请使用完整目录路径，不要包含 .." }
    return folder
}

/** These are server-returned material parents, never the user's task/project cwd. */
fun AssistantUiState.storageFolders(): List<String> = (listOfNotNull(snapshot?.defaultFolder) + conversations.mapNotNull { it.folder })
    .filter { runCatching { assistantStorageFolder(it) }.isSuccess }.distinctBy(::nativeProjectPathKey)
