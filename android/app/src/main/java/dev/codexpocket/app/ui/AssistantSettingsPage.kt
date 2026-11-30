package dev.codexpocket.app.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import java.time.ZoneId

private data class AssistantReplyPreset(val id: String, val name: String, val personality: String, val tone: String)
private val AssistantReplyPresets = listOf(
    AssistantReplyPreset("natural", "自然助理", "先理解我的需求，阅读并审阅成果，再给我结论和建议。", "自然口语、清楚直接。"),
    AssistantReplyPreset("brief", "简洁汇报", "帮我抓住重点，审阅成果后先讲结论和影响，再给必要的依据与建议。", "简洁直接，重点清楚。"),
    AssistantReplyPreset("friendly", "轻松亲切", "像身边的助理一样帮我整理和推进事情，看过成果后用易懂的话解释。", "亲切自然、轻松好懂。"),
)

@OptIn(ExperimentalLayoutApi::class)
@Composable internal fun AssistantSettingsPage(state:AssistantUiState,models:List<NativeModel>,runtimes:List<AssistantRuntimeChoice>,canAct:Boolean,act:(()->AssistantAction)->Unit,connected:Boolean=canAct) {
    val c=Pocket.colors
    val s=state.snapshot?.settings
    val current=(state.snapshot?.selectedRuntimeId ?: state.snapshot?.runtimeId).orEmpty()
    val scope=state.snapshot?.scopeId ?: current
    val choices=runtimes.filter {it.available && it.id.isNotBlank()}.distinctBy {it.id}
    var selected by rememberSaveable {mutableStateOf(current.ifBlank {choices.singleOrNull()?.id.orEmpty()})}
    var choosingFolder by rememberSaveable(state.computerId) {mutableStateOf(false)}
    var initialFolder by rememberSaveable(state.computerId,current) {mutableStateOf<String?>(null)}
    var savingFolder by rememberSaveable(state.computerId,current) {mutableStateOf<String?>(null)}
    val configuring = state.snapshot?.enabled!=true || selected!=current
    val folderBusy = state.busy("assistant/prepare") || state.busy("assistant/enable")
    LaunchedEffect(state.snapshot?.defaultFolder,state.snapshot?.fresh,state.readError,folderBusy,savingFolder,configuring) {
        val desired=savingFolder ?: initialFolder?.takeUnless {configuring}
        if(desired!=null && !folderBusy && state.snapshot?.fresh==true && state.readError==null &&
            state.snapshot.defaultFolder?.let {nativeProjectPathKey(it)==nativeProjectPathKey(desired)}==true) {
            choosingFolder=false;savingFolder=null;initialFolder=null
        }
    }
    var personality by rememberSaveable {mutableStateOf(s?.personality.orEmpty())}
    var tone by rememberSaveable {mutableStateOf(s?.tone.orEmpty())}
    var catchphrase by rememberSaveable {mutableStateOf(s?.catchphrase.orEmpty())}
    var permissionMode by rememberSaveable {mutableStateOf(s?.permissionMode ?: "ask")}
    var zone by rememberSaveable {mutableStateOf(s?.timezone ?: ZoneId.systemDefault().id)}
    var completed by rememberSaveable {mutableStateOf(s?.notifications?.completed ?: true)}
    var failed by rememberSaveable {mutableStateOf(s?.notifications?.failed ?: true)}
    var waiting by rememberSaveable {mutableStateOf(s?.notifications?.waitingUser ?: true)}
    var edited by rememberSaveable {mutableStateOf(listOf<String>())}
    fun edit(field: String) { if (field !in edited) edited=edited+field }
    val draft=(s ?: AssistantSettings()).copy(personality=personality,tone=tone,catchphrase=catchphrase,permissionMode=permissionMode,timezone=zone,
        notifications=AssistantNotifications(completed,failed,waiting))
    LaunchedEffect(s) {
        if (s!=null) {
            val confirmed=buildList {
                if (s.personality==personality) add("personality")
                if (s.tone==tone) add("tone")
                if (s.catchphrase==catchphrase) add("catchphrase")
                if (s.permissionMode==permissionMode) add("permission_mode")
                if (s.timezone==zone) add("timezone")
                if (s.notifications==draft.notifications) add("notifications")
            }
            edited=edited-confirmed.toSet()
            if ("personality" !in edited) personality=s.personality
            if ("tone" !in edited) tone=s.tone
            if ("catchphrase" !in edited) catchphrase=s.catchphrase
            if ("permission_mode" !in edited) permissionMode=s.permissionMode
            if ("timezone" !in edited) zone=s.timezone
            if ("notifications" !in edited) { completed=s.notifications.completed;failed=s.notifications.failed;waiting=s.notifications.waitingUser }
        }
    }
    val saveInputs=edited.map { field -> field to when(field) {
        "personality" -> personality
        "tone" -> tone
        "catchphrase" -> catchphrase
        "permission_mode" -> permissionMode
        "notifications" -> draft.notifications
        else -> zone
    } }
    val savedAction=remember(scope,saveInputs) {runCatching {
        AssistantActions.preferences(scope,draft,edited.toSet()).copy(commandId=java.util.UUID.randomUUID().toString())
    }}
    LazyColumn(Modifier.fillMaxSize().testTag("assistant-settings-list"),contentPadding=AssistantPagePadding,verticalArrangement=Arrangement.spacedBy(16.dp)) {
        item {AssistantCard {
            PText("助理的运行入口",style=Pocket.type.titleSmall)
            AssistantChoice("电脑上的配置",choices.firstOrNull {it.id==selected}?.label ?: "请选择运行入口","assistant-runtime",choices.map {it.id to it.label},enabled=!state.loading) {selected=it}
            PRow("新会话资料目录",{choosingFolder=true},Modifier.testTag("assistant-default-folder"),icon=PocketIcons.Folder,
                subtitle=initialFolder?.takeIf {configuring}?.let {"启用时保存 · $it"} ?: state.snapshot?.defaultFolder ?: "沿用电脑默认 · 首次使用为 Pocket 专用目录",
                enabled=connected && !folderBusy)
            if(state.snapshot?.enabled!=true || selected!=current) {
                PText(if(state.snapshot?.enabled==null) "请先读取启用状态。" else "保存运行入口，发送消息时启动。",style=Pocket.type.bodySmall,color=c.inkMuted)
                PButton("使用这个运行入口",{act {AssistantActions.enable(selected,initialFolder)}},Modifier.fillMaxWidth().testTag("assistant-enable"),
                    enabled=connected && state.snapshot?.enabled!=null && choices.any {it.id==selected} && !state.loading && state.error==null && !state.busy("assistant/enable"),haptic=PocketHaptic.Confirm)
            }
        }}
        item {PSection("执行权限",Modifier.testTag("assistant-permissions")) {
            Column(Modifier.padding(6.dp),verticalArrangement=Arrangement.spacedBy(12.dp)) {
                PSegmented(listOf("按需确认","完全访问"),if(permissionMode=="full_access") 1 else 0,{ index ->
                    val mode=if(index==1) "full_access" else "ask"
                    if(permissionMode!=mode) {permissionMode=mode;edit("permission_mode")}
                },Modifier.testTag("assistant-permission-mode"))
                PText(if(permissionMode=="full_access") "允许助理执行命令、读写文件和访问网络，不再逐次请求 Codex 执行确认。"
                    else "由 Codex 在需要时请求执行确认。",style=Pocket.type.bodySmall)
                PText("保存后用于后续回复和任务。",style=Pocket.type.bodySmall,color=c.inkMuted)
                PText("应用访问授权会在手机上询问，不必回电脑。",style=Pocket.type.bodySmall,color=c.inkMuted)
            }
        }}
        item {AssistantPageHeading("角色与说话方式")}
        item {FlowRow(horizontalArrangement=Arrangement.spacedBy(8.dp)) {
            AssistantReplyPresets.forEach { preset ->
                PTextAction(preset.name, {personality=preset.personality;tone=preset.tone;edit("personality");edit("tone")},
                    Modifier.testTag("assistant-style:${preset.id}"))
            }
        }}
        item {PTextField(personality,{personality=it;edit("personality")},Modifier.testTag("assistant-personality"),label="角色定位",placeholder="希望助理如何协助你",minLines=3,maxLines=8)}
        item {PTextField(tone,{tone=it;edit("tone")},Modifier.testTag("assistant-tone"),label="说话风格",placeholder="例如：自然口语、简洁直接",minLines=2,maxLines=5)}
        item {PTextField(catchphrase,{catchphrase=it;edit("catchphrase")},Modifier.testTag("assistant-catchphrase"),label="口癖（可选）",placeholder="例如：好嘞，我来看看。留空不使用",maxLines=3)}
        item {Column {
            PTextField(zone,{zone=it;edit("timezone")},Modifier.testTag("assistant-timezone"),label="时区",placeholder="Asia/Shanghai",singleLine=true)
            PTextAction("使用手机时区 · ${ZoneId.systemDefault().id}",{zone=ZoneId.systemDefault().id;edit("timezone")},tint=c.inkMuted)
        }}
        item {AssistantPageHeading("通知意向")}
        item {AssistantCard {
            AssistantSettingToggle("任务完成",completed,"assistant-notify-completed") {completed=it;edit("notifications")}
            AssistantSettingToggle("执行失败",failed,"assistant-notify-failed") {failed=it;edit("notifications")}
            AssistantSettingToggle("等待我确认",waiting,"assistant-notify-waiting") {waiting=it;edit("notifications")}
        }}
        item {Column(verticalArrangement=Arrangement.spacedBy(8.dp)) {
            PText("这些设置决定哪些事件需要通知；系统通知权限由主界面管理。",Modifier.padding(horizontal=4.dp),style=Pocket.type.bodySmall,color=c.inkMuted)
            PText("保存后从下一次回复生效。",Modifier.padding(horizontal=4.dp),style=Pocket.type.bodySmall,color=c.inkMuted)
            savedAction.exceptionOrNull()?.message?.let {PText(it,Modifier.padding(horizontal=4.dp).testTag("assistant-settings-issue"),style=Pocket.type.bodySmall,color=c.warning)}
            PButton("保存设置",{act {savedAction.getOrThrow()}},Modifier.fillMaxWidth().testTag("assistant-save-settings"),
                enabled=connected && edited.isNotEmpty() && (canAct || state.snapshot?.preparationStatus=="idle") && current==selected && savedAction.isSuccess && !state.busy("assistant/settings/update"),haptic=PocketHaptic.Confirm)
        }}
        if(state.snapshot?.enabled==true) item {AssistantCard {
            PText("暂时放下任务",style=Pocket.type.titleSmall)
            PText("暂停会交给电脑处理；已暂停任务需要单独继续。",style=Pocket.type.bodySmall,color=c.inkMuted)
            val paused=state.snapshot.paused==true
            AssistantQuietButton(if(paused) "恢复助理" else "暂停助理",{act {if(paused) AssistantActions.resume(current) else AssistantActions.pause(current)}},Modifier.fillMaxWidth().testTag("assistant-global-pause"),enabled=canAct && !state.busy(if(paused) "assistant/resume" else "assistant/pause"))
        }}
    }
    if(choosingFolder) AssistantFolderSheet(state,"默认会话资料目录",
        if(!configuring) "保存默认目录" else "使用此目录",
        connected=connected,busy=folderBusy,initialFolder=savingFolder ?: initialFolder,
        feedback=if(savingFolder==null) null else when {
            "assistant/prepare" in state.unconfirmedActions -> "目录保存结果尚未确认，正在核对；不会重复提交"
            folderBusy -> "正在保存目录…"
            state.error!=null -> state.error
            state.readError!=null -> state.readError
            else -> "等待电脑读回所选目录"
        },onRefresh=if(savingFolder!=null && !folderBusy) ({act {AssistantActions.read(0)}}) else null,
        onDismiss={choosingFolder=false},onConfirm={folder ->
            if(!configuring && folder!=null) {
                savingFolder=folder
                act {AssistantActions.prepare(folder)}
            } else {
                choosingFolder=false;savingFolder=null
                if(configuring) initialFolder=folder
            }
        })
}
