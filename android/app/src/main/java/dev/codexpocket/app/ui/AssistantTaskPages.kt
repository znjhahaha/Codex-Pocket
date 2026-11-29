package dev.codexpocket.app.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlinx.serialization.json.*

/** Task follow-ups share the durable per-message outbox, bound to the task's originating conversation. */
@Composable internal fun AssistantTaskFollowup(task:AssistantTask,state:AssistantUiState,canAct:Boolean,act:(()->AssistantAction)->Unit,
    initialContext:String = "", artifact:AssistantArtifact? = null) {
    val snapshot=state.snapshot ?: return
    val preferences=LocalContext.current.getSharedPreferences("assistant-drafts-v2",0)
    val conversation = task.conversationId ?: snapshot.conversationId
    val binding=snapshot.copy(conversationId=conversation).composerBinding(state.computerId)
    val legacyKey=JsonArray(listOf(state.computerId,snapshot.assistantId.orEmpty(),snapshot.runtimeId.orEmpty(),task.id,artifact?.version.orEmpty()).map(::JsonPrimitive)).toString()
    val draftKey=if(conversation==null || conversation.startsWith("main:")) legacyKey else "task:${binding.scopeKey}:${task.id}:${artifact?.version.orEmpty()}"
    val draft=rememberSaveable(draftKey) {mutableStateOf(preferences.getString(draftKey,"").orEmpty())}
    val attachments=rememberAssistantAttachments(draftKey)
    val sentId=remember(draftKey) {mutableStateOf(attachments.pendingId)}
    val sentText=remember(draftKey) {mutableStateOf<String?>(null)}
    val project=remember(draftKey) {mutableStateOf<String?>(null)}
    val target=remember(draftKey) {mutableStateOf<String?>(null)}
    val composer=remember(draftKey,binding) {AssistantComposer(draftKey,binding,attachments,preferences,draft,sentId,sentText,project,target)}
    LaunchedEffect(composer) {composer.adoptLegacy(snapshot.copy(conversationId=null).composerBinding(state.computerId))}
    val outgoing=rememberAssistantOutbox(composer,state.sendReceipts).filter {it.params.string("taskId")==task.id}
    AssistantCard(Modifier.testTag("assistant-task-followup:${task.id}")) {
        PText(if(task.status in setOf(AssistantTaskStatus.Done,AssistantTaskStatus.Failed)) "基于成果继续" else "补充要求",style=Pocket.type.titleSmall)
        outgoing.forEach {entry -> AssistantMessageRow(AssistantChatMessage("user:${entry.commandId}","User",entry.text,entry.atMs),
            draftKey,false,entry,canAct) {act {requireNotNull(composer.outbox.retry(it.key))}} }
        PTextField(composer.draft,composer::edit,Modifier.testTag("assistant-task-draft:${task.id}"),placeholder="写下补充要求",minLines=2,maxLines=6)
        AssistantAttachmentPicker(attachments,task.id)
        PButton("发送到此任务",{
            act {
                val base=AssistantActions.send(snapshot.runtimeId.orEmpty(),listOf(initialContext,composer.draft).filter(String::isNotBlank).joinToString("\n\n").ifBlank {"请结合附件继续这项任务。"},null,taskId=task.id)
                val action=base.copy(commandId=java.util.UUID.randomUUID().toString(),composerBinding=binding,attachments=attachments.files.toList(),
                    params=JsonObject(base.params+buildJsonObject {
                        conversation?.let {put("conversationId",it)}
                        snapshot.scopeId?.let {put("scopeId",it)}
                        artifact?.let {put("artifactId",it.id);put("artifactVersion",it.version)}
                    }))
                composer.sent(action);action
            }
        },Modifier.fillMaxWidth().testTag("assistant-task-send:${task.id}"),enabled=canAct && snapshot.prepared && snapshot.messageWaiting==null && snapshot.paused!=true && !task.reconciliationRequired &&
            composer.sentId==null && (composer.draft.isNotBlank() || attachments.files.isNotEmpty()) && '\u0000' !in composer.draft && (initialContext+composer.draft).toByteArray().size<65000,
            haptic=PocketHaptic.Confirm)
    }
}

@Composable internal fun AssistantTasksPage(state:AssistantUiState,navigate:(String)->Unit,canAct:Boolean,act:(()->AssistantAction)->Unit) {
    val snapshot=state.snapshot ?: return
    var query by rememberSaveable {mutableStateOf("")}
    var onlyPending by rememberSaveable {mutableStateOf(false)}
    LazyColumn(Modifier.fillMaxSize().testTag("assistant-tasks-list"),contentPadding=AssistantPagePadding,verticalArrangement=Arrangement.spacedBy(AssistantPageSpacing)) {
        item {PTextField(query,{query=it},placeholder="查找工作对话",singleLine=true,leading={PIcon(PocketIcons.Search,null,Modifier.size(18.dp))})}
        item {PPill("待处理",onlyPending,{onlyPending=!onlyPending},Modifier.testTag("assistant-tasks-pending"))}
        val tasks=assistantWorkTasks(snapshot).filter {t->(query.isBlank() || t.prompt.contains(query,true)) &&
            (!onlyPending || snapshot.taskNeedsAttention(t) || snapshot.taskRecord(t.id)?.state=="needs_verification")}
        if(tasks.isEmpty()) item {AssistantPageNote(if(onlyPending) "没有待处理工作" else "交办的工作会保留在这里。")}
        items(tasks,key={it.id}) {task->AssistantTaskListCard(task,state,navigate,canAct,act)}
    }
}

/** The list uses the same single conversation entry as the transcript. */
@Composable internal fun AssistantTaskListCard(task:AssistantTask,state:AssistantUiState,navigate:(String)->Unit,canAct:Boolean,act:(()->AssistantAction)->Unit) {
    var confirm by remember { mutableStateOf<AssistantJobConfirm?>(null) }
    AssistantWorkReference(task,state,canAct,act,navigate,{_,_->navigate("Task:${task.id}")},{confirm=it},Modifier.testTag("assistant-task:${task.id}"),nested=true)
    confirm?.let { AssistantJobConfirmDialog(it,state,canAct,act) { confirm=null } }
}
/** Only a job without a native conversation uses this small waiting page. */
@Composable internal fun AssistantWorkDetail(id:String,state:AssistantUiState,canAct:Boolean,act:(()->AssistantAction)->Unit,
    navigate:(String)->Unit,open:(String,String)->Unit) {
    val snapshot=state.snapshot ?: return
    val task=snapshot.tasks.firstOrNull {it.id==id} ?: run {AssistantPageNote("这项工作暂不可用。");return}
    val view=state.jobView(task)
    var confirm by remember {mutableStateOf<AssistantJobConfirm?>(null)}
    LazyColumn(Modifier.fillMaxSize().testTag("assistant-task-detail-page:$id"),contentPadding=AssistantPagePadding,
        verticalArrangement=Arrangement.spacedBy(12.dp)) {
        item {AssistantWorkReference(task,state,canAct,act,navigate,open,{confirm=it},nested=true,openable=view.threadId!=null)}
        items(view.pending,key={it.id}) {AssistantHumanQuestion(it,snapshot.runtimeId.orEmpty(),state,canAct,act)}
        item {PText(view.stage,style=Pocket.type.bodySmall,color=Pocket.colors.inkMuted)}
        if(view.threadId==null) snapshot.taskOperations(task).lastOrNull { !it.result.isNullOrBlank() }?.let { result ->
            item {MarkdownText(result.result.orEmpty(),"assistant:result:${result.id}")}
        }
        if(view.threadId==null && !view.unknown) item {AssistantTaskFollowup(task,state,canAct,act)}
    }
    confirm?.let {AssistantJobConfirmDialog(it,state,canAct,act) {confirm=null}}
}
