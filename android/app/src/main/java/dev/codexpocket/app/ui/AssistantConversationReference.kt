package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import org.commonmark.node.*

internal data class AssistantConversationLink(val nativeId: String, val title: String) {
    val url get() = "codex://threads/$nativeId"
}

/** Extract parsed references, never code examples, image destinations or an unfinished link. */
internal fun extractAssistantReferences(document: Node): List<AssistantConversationLink> {
    val links = mutableListOf<Link>()
    document.accept(object : AbstractVisitor() {
        override fun visit(node: Link) { if (ThreadDeepLink.parse(node.destination) != null) links += node }
        override fun visit(node: Image) = Unit
    })
    val references = links.map { link ->
        val label = StringBuilder()
        link.accept(object : AbstractVisitor() {
            override fun visit(node: Text) { label.append(node.literal) }
            override fun visit(node: Code) { label.append(node.literal) }
        })
        AssistantConversationLink(requireNotNull(ThreadDeepLink.parse(link.destination)).nativeId, label.toString().trim())
    }.distinctBy { it.nativeId }
    val paragraphs = links.mapNotNull { link -> generateSequence(link.parent) { it.parent }.filterIsInstance<Paragraph>().firstOrNull() }.distinct()
    val standalone = paragraphs.filter { paragraph ->
        var otherContent = false
        val prose = StringBuilder()
        paragraph.accept(object : AbstractVisitor() {
            override fun visit(node: Link) { if (node !in links) otherContent = true }
            override fun visit(node: Text) { prose.append(node.literal) }
            override fun visit(node: Code) { otherContent = true }
            override fun visit(node: Image) { otherContent = true }
        })
        val label = prose.toString().trim().trimEnd(':', '：').trim()
        !otherContent && (label.all { it.isWhitespace() || it in "·,，。:：;；" } ||
            label in setOf("原对话入口", "原对话", "原会话", "会话引用", "对话入口", "查看对话", "查看会话", "参考对话"))
    }
    links.forEach { link ->
        // Keep inline prose grammatical. Standalone citations become only a card.
        while (link.firstChild != null) link.insertBefore(link.firstChild)
        link.unlink()
    }
    standalone.forEach { paragraph ->
        var empty: Node? = paragraph
        while (empty != null && empty !is Document) {
            val parent = empty.parent
            empty.unlink()
            empty = parent?.takeIf { it.firstChild == null }
        }
    }
    return references
}

internal fun assistantReferenceChat(link: AssistantConversationLink, origin: ThreadKey?, computer: String, chats: List<ChatEntity>): ChatEntity? {
    if (origin != null && origin.computerId != computer) return null
    return chats.filter { it.key.computerId == computer && it.key.nativeId == link.nativeId &&
        (origin == null || it.key.configStoreId == origin.configStoreId) }.distinctBy { it.key }.singleOrNull()
}

internal fun assistantReferenceTitle(link: AssistantConversationLink, cachedTitle: String?): String {
    // Scoped native metadata owns the title, including a deliberately unnamed thread.
    // The model's link label can describe an action or retain an old title.
    val title = cachedTitle ?: link.title
    return title.takeIf { it.isNotBlank() && it != "打开会话" && it != link.nativeId && '\n' !in it && it.length <= 512 }
        ?: "未命名对话"
}

@Composable
internal fun AssistantConversationReference(link: AssistantConversationLink) {
    val binding = LocalThreadLinkBinding.current
    val state = binding?.repository?.state?.collectAsState()?.value
    val chat = remember(link, binding?.origin, state?.chats, state?.agentChats, state?.computerId) {
        assistantReferenceChat(link, binding?.origin, state?.computerId.orEmpty(), state?.let { it.chats + it.agentChats }.orEmpty())
    }
    val title = assistantReferenceTitle(link, chat?.title)
    val project = chat?.cwd?.takeIf(String::isNotBlank)?.let(::projectName)
    val handler = rememberMarkdownLinkHandler(null)
    val taps = rememberPTaps()
    PSurface(Modifier.fillMaxWidth().testTag("assistant-reference:${link.nativeId}")
        .pocketPressable(role = Role.Button, onClickLabel = tr("打开会话")) { taps.then { handler?.invoke(link.url) }() },
        PocketRadii.control, Pocket.colors.surface, border = BorderStroke(1.dp, Pocket.colors.line)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            PTapIcon(PocketIcons.ChatBubbleOutline, taps.count, Modifier.size(18.dp), tint = Pocket.colors.inkMuted)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                PText(title, style = Pocket.type.label, maxLines = 2, overflow = TextOverflow.Ellipsis)
                project?.let { PText(it, style = Pocket.type.caption, color = Pocket.colors.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }
            PIcon(PocketIcons.ChevronRight, null, Modifier.size(16.dp), Pocket.colors.inkFaint)
        }
    }
}
