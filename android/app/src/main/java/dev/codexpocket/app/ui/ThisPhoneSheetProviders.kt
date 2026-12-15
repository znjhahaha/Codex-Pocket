package dev.codexpocket.app.ui

import android.content.ClipboardManager
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.LocalAccess
import dev.codexpocket.app.data.LocalProviderCheck
import dev.codexpocket.app.data.LocalProviderDraft
import dev.codexpocket.app.data.LocalProviderHeader
import dev.codexpocket.app.data.LocalProviderImport
import dev.codexpocket.app.data.LocalProviderImported
import dev.codexpocket.app.data.LocalProviderRules
import dev.codexpocket.app.data.LocalProviderSummary
import dev.codexpocket.app.data.LocalProviderModelChecker
import dev.codexpocket.app.data.LocalProviderModelLoader
import dev.codexpocket.app.data.LocalProviderModelRequest
import dev.codexpocket.app.data.LocalProviderModelResult
import dev.codexpocket.app.data.LocalProviderModelSearch
import dev.codexpocket.app.data.LocalProviderModel
import dev.codexpocket.app.data.PersistentEffort
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.launch

/** What the list of services can do beside choosing one: the things CC Switch offers on a provider's card. */
internal class ThisPhoneProviderActions(
    val duplicate: (String) -> String? = { null },
    val move: (String, Int) -> Unit = { _, _ -> },
    val check: LocalProviderModelChecker = { _, _ -> LocalProviderCheck.Failed("这个版本不能测试模型。") },
)

/** Which model service Codex on this phone uses: OpenAI's own sign-in, or a service the person has a key for. */
@Composable
internal fun ColumnScope.ThisPhoneProviders(access: LocalAccess, applying: Boolean, onUse: (String?) -> Unit,
    onSave: (LocalProviderDraft) -> Boolean, onRemove: (String) -> Unit, onFetchModels: LocalProviderModelLoader,
    actions: ThisPhoneProviderActions = ThisPhoneProviderActions(), official: @Composable ColumnScope.() -> Unit) {
    // Empty is a new service, an id is one being changed.
    var editing by remember { mutableStateOf<String?>(null) }
    // What a pasted configuration said, waiting in a new service's form to be read over.
    var imported by remember { mutableStateOf<LocalProviderImported?>(null) }
    var importProblem by remember { mutableStateOf(false) }
    val context = LocalContext.current
    PText("模型服务", style = Pocket.type.titleSmall)
    val target = editing
    if (target != null) {
        val existing = access.providers.firstOrNull { it.id == target }
        val at = access.providers.indexOfFirst { it.id == target }
        key(target, imported) {
            ProviderForm(existing, imported.takeIf { existing == null }, onSave, if (existing != null) ({ onRemove(existing.id) }) else null, onFetchModels, actions.check,
                onDuplicate = if (existing != null && access.providers.size < LocalProviderRules.LIMIT) ({ actions.duplicate(existing.id)?.let { editing = it } }) else null,
                onMove = if (existing != null) ({ by: Int -> actions.move(existing.id, by) }) else null,
                canMoveUp = at > 0, canMoveDown = at in 0 until access.providers.lastIndex) { editing = null; imported = null }
        }
        return
    }
    PText("可以登录 OpenAI 官方账号，也可以像 CC Switch 那样填写第三方服务的地址和 Key，随时切换。Key 加密保存在这台手机上，仅用于访问你填写的模型服务。",
        style = Pocket.type.caption, color = Pocket.colors.inkMuted)
    PCard(padding = PaddingValues(6.dp), spacing = 2.dp) {
        PRow("OpenAI 官方", { onUse(null) }, Modifier.testTag("this-phone-official"), subtitle = "用 ChatGPT 账号登录",
            enabled = !applying, selected = access.activeId == null, accentSelection = true)
        access.providers.forEach { provider ->
            val selected = provider.id == access.activeId
            val models = provider.enabledModels.size
            PRow(provider.name, { onUse(provider.id) }, Modifier.testTag("this-phone-provider:${provider.id}"),
                subtitle = listOfNotNull("${provider.baseUrl} · ${provider.model.ifEmpty { "默认模型" }} · ${provider.keyHint}",
                    "$models 个模型".takeIf { models > 1 }, provider.notes.lineSequence().firstOrNull()?.takeIf(String::isNotBlank)).joinToString(" · "),
                enabled = !applying, selected = selected, accentSelection = true, trailing = {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        if (selected) PIcon(PocketIcons.Check, null, Modifier.size(17.dp))
                        PTextAction("编辑", { editing = provider.id }, Modifier.testTag("this-phone-provider-edit:${provider.id}"), enabled = !applying)
                    }
                })
        }
    }
    val active = access.active
    when {
        applying -> PocketProgressStatus("正在让手机上的 Codex 改用所选服务", Modifier.testTag("this-phone-applying"))
        active == null -> official()
        else -> PText("正在使用「${active.name}」，对话会发往 ${active.baseUrl}。", Modifier.testTag("this-phone-provider-active"), style = Pocket.type.bodySmall)
    }
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        PButton("添加服务", { imported = null; importProblem = false; editing = "" }, Modifier.weight(1f).testTag("this-phone-add-provider"),
            kind = PButtonKind.Secondary, enabled = !applying, leading = PocketIcons.Add)
        PButton("粘贴导入", {
            val text = context.getSystemService(ClipboardManager::class.java)?.primaryClip?.takeIf { it.itemCount > 0 }
                ?.getItemAt(0)?.coerceToText(context)?.toString().orEmpty()
            val found = LocalProviderImport.parse(text)
            importProblem = found == null
            if (found != null) { imported = found; editing = "" }
        }, Modifier.weight(1f).testTag("this-phone-import-provider"), kind = PButtonKind.Secondary, enabled = !applying, leading = PocketIcons.ContentCopy)
    }
    PExpand(importProblem) {
        PText("剪贴板里没有认得出的服务配置。可以粘贴 CC Switch 的分享链接、它导出的 JSON，或 config.toml 里带 base_url 的那几行。",
            Modifier.testTag("this-phone-import-problem"), style = Pocket.type.bodySmall, color = Pocket.colors.danger)
    }
    PText("切换或修改服务会重新启动手机上的 Codex，正在进行的任务会结束。", style = Pocket.type.caption, color = Pocket.colors.inkMuted)
}

@Composable
private fun ColumnScope.ProviderForm(existing: LocalProviderSummary?, imported: LocalProviderImported?, onSave: (LocalProviderDraft) -> Boolean, onRemove: (() -> Unit)?,
    onFetchModels: LocalProviderModelLoader, onCheck: LocalProviderModelChecker, onDuplicate: (() -> Unit)?, onMove: ((Int) -> Unit)?,
    canMoveUp: Boolean, canMoveDown: Boolean, onClose: () -> Unit) {
    var name by remember { mutableStateOf(existing?.name ?: imported?.name.orEmpty()) }
    var url by remember { mutableStateOf(existing?.baseUrl ?: imported?.baseUrl.orEmpty()) }
    var model by remember { mutableStateOf(existing?.model ?: imported?.model.orEmpty()) }
    var website by remember { mutableStateOf(existing?.website ?: imported?.website.orEmpty()) }
    var notes by remember { mutableStateOf(existing?.notes ?: imported?.notes.orEmpty()) }
    var headers by remember { mutableStateOf(existing?.headers.orEmpty()) }
    var enabledModels by remember { mutableStateOf(existing?.enabledModels ?: imported?.let { it.models.ifEmpty { LocalProviderModel.initial(it.model) } }.orEmpty()) }
    var editingModel by remember { mutableStateOf<String?>(null) }
    // A key is not placed in the Activity's unencrypted saved-state bundle, and a saved one is never shown again.
    var key by remember { mutableStateOf(imported?.apiKey.orEmpty()) }
    var keyShown by remember { mutableStateOf(false) }
    var more by remember { mutableStateOf(existing?.let { it.website.isNotEmpty() || it.notes.isNotEmpty() || it.headers.isNotEmpty() } ?: false) }
    var problem by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val loader by rememberUpdatedState(onFetchModels)
    val discovery = remember { LocalProviderModelSearch(scope) { loader(it) } }
    val search by discovery.state.collectAsState()
    var query by remember { mutableStateOf("") }
    DisposableEffect(discovery) { onDispose { discovery.close() } }
    val plain = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false)
    val context = LocalContext.current
    fun request() = LocalProviderModelRequest(existing?.id, url, key, LocalProviderRules.headers(headers).orEmpty())
    val reachable = LocalProviderRules.baseUrl(url) != null && ((existing != null && key.isBlank()) || LocalProviderRules.apiKey(key) != null)
    fun change(id: String, edit: (LocalProviderModel) -> LocalProviderModel) { enabledModels = enabledModels.map { if (it.id == id) edit(it) else it }; problem = null }
    fun addModel(id: String, declared: LocalProviderModel? = null) {
        if (id.isNotBlank() && LocalProviderRules.model(id) == id) {
            if (enabledModels.none { it.id == id }) enabledModels = enabledModels + (declared ?: LocalProviderModel(id))
            model = id
            editingModel = id
        }
    }
    PText(if (existing == null) "添加第三方服务" else "编辑「${existing.name}」", style = Pocket.type.body)
    // What CC Switch offers on a service's card: a copy to change, and its place in the list.
    if (onDuplicate != null || (onMove != null && (canMoveUp || canMoveDown))) Row(Modifier.offset(x = (-12).dp), verticalAlignment = Alignment.CenterVertically) {
        if (onDuplicate != null) PTextAction("复制一份", onDuplicate, Modifier.testTag("this-phone-provider-duplicate"), leading = PocketIcons.ContentCopy)
        if (onMove != null && (canMoveUp || canMoveDown)) {
            PTextAction("上移", { onMove(-1) }, Modifier.testTag("this-phone-provider-up"), enabled = canMoveUp, leading = PocketIcons.ArrowUpward)
            PTextAction("下移", { onMove(1) }, Modifier.testTag("this-phone-provider-down"), enabled = canMoveDown, leading = PocketIcons.ArrowDownward)
        }
    }
    if (imported != null) PText("已从剪贴板读出下面的内容，核对后保存。" + if (imported.apiKey.isEmpty()) "其中没有 API Key，需要自己填写。" else "",
        Modifier.testTag("this-phone-imported"), style = Pocket.type.caption, color = Pocket.colors.inkMuted)

    PText("接口", style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
    PTextField(name, { name = it; problem = null }, Modifier.testTag("this-phone-provider-name"), label = "名称", placeholder = "例如：我的中转站", singleLine = true)
    PTextField(url, { if (it.trim() != url) { discovery.clear(); query = "" }; url = it.trim(); problem = null }, Modifier.testTag("this-phone-provider-url"), label = "接口地址（Base URL）",
        placeholder = "https://api.example.com/v1", singleLine = true, keyboardOptions = plain.copy(keyboardType = KeyboardType.Uri))
    PTextField(key, { if (it.trim() != key) { discovery.clear(); query = "" }; key = it.trim(); problem = null }, Modifier.testTag("this-phone-provider-key"), label = "API Key",
        placeholder = if (existing != null) "留空则继续使用 ${existing.keyHint}" else "sk-…", singleLine = true,
        visualTransformation = if (keyShown) VisualTransformation.None else PasswordVisualTransformation(), keyboardOptions = plain.copy(keyboardType = KeyboardType.Password),
        trailing = { if (key.isNotEmpty()) PTextAction(if (keyShown) "隐藏" else "显示", { keyShown = !keyShown }, Modifier.testTag("this-phone-provider-key-show")) })
    PText("服务需要兼容 OpenAI 的 Responses 接口，地址一般以 /v1 结尾。使用 OpenAI 官方 API Key 时填 https://api.openai.com/v1。",
        style = Pocket.type.caption, color = Pocket.colors.inkMuted)

    PText("模型", style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
    PTextField(model, { model = it.trim(); problem = null }, Modifier.testTag("this-phone-provider-model"), label = "默认模型（可手动填写）",
        placeholder = "留空使用 Codex 默认模型", singleLine = true, keyboardOptions = plain.copy(keyboardType = KeyboardType.Ascii),
        trailing = { if (model.isNotBlank() && LocalProviderRules.model(model) != null && enabledModels.none { it.id == model })
            PTextAction("添加", { addModel(model) }, Modifier.testTag("this-phone-provider-add-model")) })
    if (enabledModels.isNotEmpty()) PSection("已启用模型") {
        enabledModels.forEach { configured ->
            key(configured.id) {
                val open = editingModel == configured.id
                PRow(configured.label, { editingModel = if (open) null else configured.id },
                    Modifier.testTag("this-phone-enabled:${configured.id}"), selected = model == configured.id,
                    subtitle = modelSummary(configured, model == configured.id),
                    trailing = { PIcon(if (open) PocketIcons.ExpandLess else PocketIcons.ExpandMore, if (open) "收起" else "设置这个模型", Modifier.size(18.dp), tint = Pocket.colors.inkMuted) })
                PExpand(open) {
                    ModelEditor(configured, isDefault = model == configured.id, reachable = reachable, plain = plain,
                        onChange = { edit -> change(configured.id, edit) }, onDefault = { model = configured.id; problem = null },
                        onRemove = {
                            enabledModels = enabledModels.filterNot { it.id == configured.id }
                            if (model == configured.id) model = enabledModels.firstOrNull()?.id.orEmpty()
                            editingModel = null
                        }, check = { onCheck(request(), configured.id) })
                }
            }
        }
    }
    PButton("获取模型列表", {
        query = ""
        discovery.fetch(request())
    }, Modifier.fillMaxWidth().testTag("this-phone-provider-fetch-models"), kind = PButtonKind.Secondary,
        enabled = reachable, busy = search.loading, leading = PocketIcons.Refresh)
    if (search.loading) PText("正在获取模型列表…", Modifier.testTag("this-phone-provider-models-loading"),
        style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
    when (val result = search.result) {
        is LocalProviderModelResult.Failed -> PText(result.problem.message, Modifier.testTag("this-phone-provider-models-problem"),
            style = Pocket.type.bodySmall, color = Pocket.colors.danger)
        is LocalProviderModelResult.Models -> if (result.ids.isEmpty()) {
            PText("服务返回了空列表，可以继续手动填写模型。", Modifier.testTag("this-phone-provider-models-empty"),
                style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
        } else {
            val matches = remember(result.ids, query) { result.ids.filter { it.contains(query.trim(), ignoreCase = true) } }
            PCard(padding = PaddingValues(8.dp), spacing = 6.dp) {
                PTextField(query, { query = it }, Modifier.testTag("this-phone-provider-model-search"), label = "搜索模型",
                    placeholder = "按模型名称筛选", singleLine = true, keyboardOptions = plain,
                    leading = { PIcon(PocketIcons.Search, null, Modifier.size(18.dp)) })
                PText("${matches.size} / ${result.ids.size} 个模型" + (search.millis?.let { " · 服务响应 $it 毫秒" } ?: "") + "，点一下启用",
                    Modifier.testTag("this-phone-provider-models-count"), style = Pocket.type.caption, color = Pocket.colors.inkMuted)
                if (matches.isEmpty()) PText("没有匹配的模型", Modifier.padding(8.dp).testTag("this-phone-provider-models-no-match"), style = Pocket.type.bodySmall)
                else LazyColumn(Modifier.fillMaxWidth().heightIn(max = 240.dp).testTag("this-phone-provider-model-list")) {
                    items(matches, key = { it }) { id ->
                        val declared = result.capabilities[id]
                        PRow(id, { addModel(id, declared); problem = null }, Modifier.testTag("this-phone-provider-model-option:$id"),
                            subtitle = declared?.let { modelSummary(it, false).takeIf { text -> text != "能力未声明" } },
                            selected = enabledModels.any { it.id == id }, accentSelection = true, trailing = {
                                if (enabledModels.any { it.id == id }) PIcon(PocketIcons.Check, null, Modifier.size(18.dp))
                            })
                    }
                }
            }
        }
        null -> Unit
    }

    PTextAction(if (more) "收起更多设置" else "更多设置：备注、官网、请求头", { more = !more }, Modifier.testTag("this-phone-provider-more"), leading = PocketIcons.Tune)
    PExpand(more) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            PTextField(notes, { notes = it.take(200); problem = null }, Modifier.testTag("this-phone-provider-notes"), label = "备注", placeholder = "只保存在这台手机上", maxLines = 3)
            PTextField(website, { website = it.trim(); problem = null }, Modifier.testTag("this-phone-provider-website"), label = "官网", placeholder = "https://…",
                singleLine = true, keyboardOptions = plain.copy(keyboardType = KeyboardType.Uri),
                trailing = { LocalProviderRules.website(website)?.takeIf(String::isNotEmpty)?.let { link ->
                    PTextAction("打开", { runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) } })
                } })
            HeaderEditor(headers, plain) { headers = it; problem = null }
        }
    }
    problem?.let { PText(it, Modifier.testTag("this-phone-provider-problem"), style = Pocket.type.bodySmall, color = Pocket.colors.danger) }
    PButton("保存并使用", {
        problem = when {
            LocalProviderRules.name(name) == null -> "请填写名称，不超过 40 个字。"
            LocalProviderRules.baseUrl(url) == null -> "接口地址需要以 https:// 开头；http:// 只能用于数字 IP 地址。"
            (existing == null || key.isNotEmpty()) && LocalProviderRules.apiKey(key) == null -> "请填写完整的 API Key。"
            LocalProviderRules.model(model) == null -> "模型名称只能包含英文字母、数字和符号。"
            LocalProviderRules.website(website) == null -> "官网需要是 http:// 或 https:// 开头的地址，也可以留空。"
            LocalProviderRules.headers(headers) == null -> "请求头里有不能使用的名称或内容。"
            enabledModels.any { !it.valid } -> "有模型的设置不完整，请检查显示名称和上下文大小。"
            !onSave(LocalProviderDraft(existing?.id, name, url, key, model,
                (enabledModels + LocalProviderModel.initial(model)).distinctBy { it.id }, website, notes, headers)) -> "未能保存，请重试。"
            else -> null
        }
        if (problem == null) { key = ""; onClose() }
    }, Modifier.fillMaxWidth().testTag("this-phone-provider-save"))
    if (onRemove != null) PButton("删除这个服务", { onRemove(); onClose() }, Modifier.fillMaxWidth().testTag("this-phone-provider-delete"), kind = PButtonKind.Danger)
    PButton("取消", onClose, Modifier.fillMaxWidth().testTag("this-phone-provider-cancel"), kind = PButtonKind.Secondary)
}

/** One line for a model's row: what is known of it, most telling first. */
internal fun modelSummary(model: LocalProviderModel, isDefault: Boolean): String = listOfNotNull(
    "默认".takeIf { isDefault },
    model.id.takeIf { model.displayName != null },
    when (model.images) { true -> "可发图片"; false -> "仅文字"; null -> null },
    model.efforts?.let { if (it.isEmpty()) "不支持思考强度" else "思考 " + it.joinToString("/") },
    model.contextWindow?.let { "上下文 " + LocalProviderModel.contextLabel(it) },
).joinToString(" · ").ifEmpty { "能力未声明" }

/** Everything CC Switch keeps of a model: its name, how much it reads, pictures, reasoning efforts; and a real request to try it. */
@Composable
private fun ModelEditor(model: LocalProviderModel, isDefault: Boolean, reachable: Boolean, plain: KeyboardOptions,
    onChange: ((LocalProviderModel) -> LocalProviderModel) -> Unit, onDefault: () -> Unit, onRemove: () -> Unit,
    check: suspend () -> LocalProviderCheck) {
    val scope = rememberCoroutineScope()
    var checking by remember { mutableStateOf(false) }
    var checked by remember { mutableStateOf<LocalProviderCheck?>(null) }
    var context by remember { mutableStateOf(model.contextWindow?.let(LocalProviderModel::contextLabel).orEmpty()) }
    Column(Modifier.fillMaxWidth().padding(start = 12.dp, end = 12.dp, top = 4.dp, bottom = 12.dp).testTag("this-phone-model-editor:${model.id}"),
        verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(Modifier.fillMaxWidth().testTag("this-phone-model-images-row:${model.id}"), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                PText("支持图片", style = Pocket.type.body)
                PText(when {
                    model.imagesChosen -> "按你的设置；服务以后声明什么都不会改它。"
                    model.images != null -> "按服务声明的能力。"
                    else -> "服务没有声明。模型能看图就打开，对话里才能拍照和选图。"
                }, style = Pocket.type.caption, color = Pocket.colors.inkMuted)
            }
            PSwitch(model.images == true, { value -> onChange { it.withImages(value) } }, Modifier.testTag("this-phone-model-images:${model.id}"))
        }
        PText("支持的思考强度", style = Pocket.type.labelSmall)
        PText("按服务公布的能力选择；自定义别名也可在这里设置。", style = Pocket.type.caption, color = Pocket.colors.inkMuted)
        @OptIn(ExperimentalLayoutApi::class)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            val options = LocalProviderModel.effortOptions(model.id)
            options.forEach { effort ->
                PPill(if (effort == PersistentEffort) LocalContext.current.effortLabel(effort) else effort, effort in model.efforts.orEmpty(), {
                    onChange {
                        val values = it.efforts.orEmpty().toMutableSet().apply { if (!add(effort)) remove(effort) }
                        it.copy(efforts = options.filter { value -> value in values }, defaultEffort = it.defaultEffort?.takeIf { value -> value in values })
                    }
                }, Modifier.testTag("this-phone-model-effort:${model.id}:$effort"))
            }
        }
        val efforts = model.efforts.orEmpty()
        PExpand(efforts.size > 1) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                PText("默认思考强度", style = Pocket.type.labelSmall)
                @OptIn(ExperimentalLayoutApi::class)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    efforts.forEach { effort ->
                        PPill(if (effort == PersistentEffort) LocalContext.current.effortLabel(effort) else effort, model.defaultEffort == effort, {
                            onChange { it.copy(defaultEffort = effort.takeIf { value -> it.defaultEffort != value }) }
                        }, Modifier.testTag("this-phone-model-default-effort:${model.id}:$effort"))
                    }
                }
            }
        }
        PTextField(model.displayName.orEmpty(), { value -> onChange { it.copy(displayName = value.take(60).ifBlank { null }) } },
            Modifier.testTag("this-phone-model-name:${model.id}"), label = "显示名称", placeholder = model.id, singleLine = true)
        PTextField(context, { value ->
            context = value.trim()
            onChange { it.copy(contextWindow = LocalProviderModel.contextWindow(context)) }
        }, Modifier.testTag("this-phone-model-context:${model.id}"), label = "上下文大小（token）", placeholder = "例如 400K；留空用 Codex 的默认值",
            singleLine = true, keyboardOptions = plain.copy(keyboardType = KeyboardType.Ascii))
        if (context.isNotEmpty() && LocalProviderModel.contextWindow(context) == null)
            PText("写成 200000、200K 或 1M 这样的大小。", style = Pocket.type.caption, color = Pocket.colors.danger)
        @OptIn(ExperimentalLayoutApi::class)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            listOf(128_000L, 200_000L, 272_000L, 400_000L, 1_000_000L).forEach { size ->
                PPill(LocalProviderModel.contextLabel(size), model.contextWindow == size, {
                    context = LocalProviderModel.contextLabel(size); onChange { it.copy(contextWindow = size) }
                })
            }
        }
        @OptIn(ExperimentalLayoutApi::class)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            if (!isDefault) PTextAction("设为默认", onDefault, Modifier.testTag("this-phone-model-default:${model.id}"), leading = PocketIcons.Check)
            PTextAction(if (checking) "正在测试…" else "测试这个模型", {
                checking = true; checked = null
                scope.launch { checked = runCatching { check() }.getOrElse { LocalProviderCheck.Failed("没有测成，请重试。") }; checking = false }
            }, Modifier.testTag("this-phone-model-check:${model.id}"), enabled = reachable && !checking, leading = PocketIcons.Lightning)
            PTextAction("移除", onRemove, Modifier.testTag("this-phone-remove-model:${model.id}"), tint = Pocket.colors.danger, leading = PocketIcons.DeleteOutline)
        }
        PExpand(checked != null || checking) {
            when (val result = checked) {
                is LocalProviderCheck.Answered -> PText("可以用：${result.millis} 毫秒后开始回答。", Modifier.testTag("this-phone-model-check-result:${model.id}"),
                    style = Pocket.type.bodySmall, color = Pocket.colors.positive)
                is LocalProviderCheck.Failed -> PText(result.reason, Modifier.testTag("this-phone-model-check-result:${model.id}"),
                    style = Pocket.type.bodySmall, color = Pocket.colors.danger)
                null -> PText("向这个模型发一句话，看它能不能按 Codex 的方式回答；会用掉几个 token。", style = Pocket.type.caption, color = Pocket.colors.inkMuted)
            }
        }
    }
}

/** Headers a service asks for beside the key, one to a row. */
@Composable
private fun HeaderEditor(headers: List<LocalProviderHeader>, plain: KeyboardOptions, onChange: (List<LocalProviderHeader>) -> Unit) {
    var name by remember { mutableStateOf("") }
    var value by remember { mutableStateOf("") }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        PText("自定义请求头", style = Pocket.type.labelSmall)
        PText("个别服务除了 Key 还要求带固定的请求头。内容和 Key 一样加密保存。", style = Pocket.type.caption, color = Pocket.colors.inkMuted)
        headers.forEach { header ->
            Row(Modifier.fillMaxWidth().testTag("this-phone-provider-header:${header.name}"), verticalAlignment = Alignment.CenterVertically) {
                PText("${header.name}: ${if (header.value.length > 12) header.value.take(4) + "…" + header.value.takeLast(2) else header.value}", Modifier.weight(1f),
                    style = Pocket.type.bodySmall, maxLines = 1)
                PTextAction("移除", { onChange(headers.filterNot { it.name == header.name }) }, tint = Pocket.colors.danger)
            }
        }
        if (headers.size < LocalProviderRules.HEADER_LIMIT) Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Bottom) {
            PTextField(name, { name = it.trim() }, Modifier.weight(1f).testTag("this-phone-provider-header-name"), label = "名称", placeholder = "X-Example",
                singleLine = true, keyboardOptions = plain.copy(keyboardType = KeyboardType.Ascii))
            PTextField(value, { value = it }, Modifier.weight(1f).testTag("this-phone-provider-header-value"), label = "内容", singleLine = true,
                keyboardOptions = plain.copy(keyboardType = KeyboardType.Ascii))
        }
        val candidate = LocalProviderRules.header(name, value)?.takeIf { new -> headers.none { it.name.equals(new.name, ignoreCase = true) } }
        if (name.isNotEmpty() || value.isNotEmpty()) PTextAction("添加这个请求头", { candidate?.let { onChange(headers + it); name = ""; value = "" } },
            Modifier.testTag("this-phone-provider-header-add"), enabled = candidate != null, leading = PocketIcons.Add)
    }
}
