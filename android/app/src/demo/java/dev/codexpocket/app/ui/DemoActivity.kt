package dev.codexpocket.app.ui

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.*

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.graphics.toArgb
import dev.codexpocket.app.PocketLanguage

class DemoActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        PocketLanguage.start(this)
        setContent { Demo() }
    }
}

private val thread = ThreadKey("sample","sample","sample")
private val examples = listOf(
    """{"type":"animation","title":"文字渐显效果","sample":"一行文字渐渐浮现，像纸上未干的墨迹。"}""",
    """{"type":"chart","title":"每秒新增字数","series":[{"label":"上午","values":[23,46,38,51,42,62,45]},{"label":"下午","values":[41,38,24,37,58,81,59]}]}""",
    """{"type":"panel","title":"标题预览","sample":"{标题} · {字号} pt","fields":[{"type":"text","label":"标题","value":"晚风与灯火"},{"type":"slider","label":"字号","value":28,"min":12,"max":56}]}""",
    """{"type":"form","title":"验收清单","fields":[{"type":"choice","label":"平台","options":["Android","Windows"]},{"type":"switch","label":"包含深色模式","value":true},{"type":"text","label":"备注"}]}""",
    """{"type":"compare","title":"切换标题方案","fields":[{"type":"choice","label":"标题","options":["开始新对话","今天想做什么？"]}]}""",
    """{"type":"web","title":"专注计数器","html":"<meta name=viewport content='width=device-width,initial-scale=1'><body style='text-align:center;font:24px sans-serif'><h1 id=n>0</h1><button style='font-size:24px;padding:24px' onclick='n.textContent=Number(n.textContent)+1'>完成一次</button></body>"}"""
)

@Composable
private fun Demo() {
    var dark by rememberSaveable { mutableStateOf(false) }
    var page by rememberSaveable { mutableIntStateOf(0) }
    var draft by rememberSaveable { mutableStateOf("") }
    var sharing by remember { mutableStateOf(false) }
    PocketTheme(if (dark) "dark" else "light") { PocketBackdrop { ProvideMarkdownRendering {
        PSurface(Modifier.fillMaxSize(),color = Pocket.colors.bg) {
            Column(Modifier.fillMaxSize().safeDrawingPadding().imePadding().padding(horizontal = 16.dp)) {
                Row(Modifier.fillMaxWidth().height(62.dp),verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    PBrandMark(Modifier.size(34.dp))
                    PText("Pocket Demo",Modifier.weight(1f),style = Pocket.type.title)
                    PIconButton(if (dark) PocketIcons.Sun else PocketIcons.Moon,"切换主题",{ dark = !dark })
                }
                PSegmented(listOf("渐显","任务","交互","对比","分享","引擎"),page,{ page = it },Modifier.fillMaxWidth())
                key(page) {
                    Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(vertical = 20.dp),
                        verticalArrangement = Arrangement.spacedBy(16.dp)) {
                        when (page) {
                            0 -> InkScene()
                            1 -> TasksScene { draft = it; page = 2 }
                            2 -> {
                                var selected by remember { mutableIntStateOf(0) }
                                Row(Modifier.horizontalScroll(rememberScrollState()),horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    listOf("动效","图表","参数","表单","方案","网页").forEachIndexed { i,label ->
                                        PocketPill(label,i == selected,{ selected = i })
                                    }
                                }
                                key(selected) {
                                    val owner = remember { WidgetOwner("demo",thread,TimelineItem("demo","example$selected","agentMessage").key) { draft = it } }
                                    PocketWidget(owner,0,checkNotNull(parseWidget(examples[selected])))
                                }
                            }
                            3 -> {
                                val colors = Pocket.colors
                                val pair = remember(colors) { listOf(false,true).map { artwork(colors,it) } }
                                PictureCompare(pair[0],pair[1],true) { note,bytes -> draft = "前后对比 · ${bytes.size/1024} KB\n$note" }
                            }
                            4 -> {
                                PText("对话长图",style = Pocket.type.title)
                                PText("帮我对比下今天上午和下午的输出速度。")
                                val owner = remember { WidgetOwner("demo",thread,TimelineItem("demo","example1","agentMessage").key) { draft = it } }
                                PocketWidget(owner,0,checkNotNull(parseWidget(examples[1])))
                                PButton("预览分享图",{ sharing = true },Modifier.fillMaxWidth())
                                LaunchedEffect(Unit) { sharing = true }
                            }
                            5 -> EngineScene()
                        }
                        if (page in 2..4 && draft.isNotBlank()) {
                            PDivider()
                            PTextField(draft,{ draft = it },Modifier.fillMaxWidth(),label = "本地草稿")
                        }
                    }
                }
            }
        }
        if (sharing) {
            val user = TimelineItem("demo","ask","userMessage","帮我对比下今天上午和下午的输出速度。",complete = true)
            val reply = TimelineItem("demo","example1","agentMessage","下午最高达到 81 字/秒。\n\n```pocket_ui\n" + examples[1] + "\n```",complete = true)
            val rows = listOf(user,reply)
            ShareMessages("demo",NativeTimeline(items = rows.associateBy { it.key }),reply,{ sharing = false },
                ChatEntity(thread,"demo","local","Pocket","","Pocket",0,"idle",false),allSelected = true)
        }
    } } }
}

@Composable
private fun InkScene() {
    val sentence = "傍晚的光落在桌面上，咖啡还冒着热气。窗外的城市慢慢亮起来，而我们正好写完了今天的最后一行代码。\n\nThe city lights are coming on. It's time to head home."
    var cycle by remember { mutableIntStateOf(0) }
    var play by remember { mutableStateOf(true) }
    val motion = rememberPocketMotion()
    Row(verticalAlignment = Alignment.CenterVertically) {
        PText("同一段回复",Modifier.weight(1f),style = Pocket.type.title)
        PTextAction(if (play) "暂停" else "播放",{ play = !play })
        PIconButton(PocketIcons.Refresh,"重新播放",{ cycle++; play = true })
    }
    key(cycle) {
        var sent by remember { mutableIntStateOf(1) }
        LaunchedEffect(play,motion) {
            if (!motion) sent = sentence.length
            else if (play) {
                while (sent < sentence.length) { pocketPause(116); sent = (sent+3).coerceAtMost(sentence.length) }
                pocketPause(2200)
                cycle++
            }
        }
        val shown = rememberStreamedText(cycle,sentence.take(sent),sent != sentence.length)
        for (style in InkStyle.entries) {
            Column(Modifier.fillMaxWidth().heightIn(min = 182.dp),verticalArrangement = Arrangement.spacedBy(10.dp)) {
                val soft = style == InkStyle.Soft
                PText((if (soft) "轻盈" else "上一版") + " · ${style.millis} ms", style = Pocket.type.labelSmall,
                    color = if (soft) Pocket.colors.accent else Pocket.colors.inkMuted)
                CompositionLocalProvider(LocalInkStyle provides style) {
                    MarkdownText(shown,"ink:$cycle:$style",writing = sent != sentence.length)
                }
            }
            PDivider()
        }
        PLinearProgress(sent.toFloat()/sentence.length,Modifier.fillMaxWidth())
    }
}

@Composable
private fun TasksScene(next: (String)->Unit) {
    val steps = listOf("读取现有动画","调整文字渐显","运行回归测试","等待确认","等待验收")
    var phase by remember { mutableIntStateOf(0) }
    var done by remember { mutableStateOf(false) }
    var summary by remember { mutableStateOf(false) }
    LaunchedEffect(phase) {
        if (phase < 3) { pocketPause(1900); phase++ }
    }
    PText("Pocket Live · 模拟通知",style = Pocket.type.labelSmall,color = Pocket.colors.inkMuted)
    PCard {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            AssistantFace(Modifier.size(42.dp),lively = phase < 3)
            Column {
                PText("Pocket  ·  Codex Pocket",style = Pocket.type.labelSmall)
                PText(if (done) "已完成" else steps[phase])
            }
        }
        PLinearProgress(phase.coerceAtMost(3)/3f,Modifier.fillMaxWidth())
        PText(if (phase < 3) "1 个任务运行中" else if (phase == 3) "1 个等待确认" else "运行结束",style = Pocket.type.caption)
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        PText("任务中心",Modifier.weight(1f),style = Pocket.type.title)
        PIconButton(PocketIcons.Refresh,"重新播放",{ phase = 0; done = false; summary = false })
    }
    PText(when { done -> "已完成"; phase == 4 -> "等待验收"; phase == 3 -> "需要你处理"; else -> "正在进行" },
        style = Pocket.type.labelSmall,color = Pocket.colors.inkMuted)
    PCard(Modifier.pocketResize()) {
        PText("Codex Pocket  ·  ${phase.coerceAtMost(3)} / 3",style = Pocket.type.labelSmall)
        PText("优化对话文字渐显效果")
        if (phase == 3) PText("采用 ${PocketMotion.InkMillis} ms 的渐显时长？")
        Row(Modifier.horizontalScroll(rememberScrollState())) {
            if (phase == 3) PTextAction("确认",{ phase++ })
            if (phase == 4) PTextAction(if (done) "重新打开" else "确认完成",{ done = !done })
            PTextAction("继续",{ next("继续调整渐显参数") })
            PTextAction("AI 摘要",{ summary = !summary })
        }
        PExpand(summary) { PText("示例摘要 · 已完成 ${phase.coerceAtMost(3)} 个步骤。下一步：${steps[phase]}。",style = Pocket.type.bodySmall) }
    }
}

private fun artwork(c: PocketColors,after: Boolean): android.graphics.Bitmap {
    val b = android.graphics.Bitmap.createBitmap(800,880,android.graphics.Bitmap.Config.ARGB_8888)
    val canvas = android.graphics.Canvas(b)
    val p = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
    canvas.drawColor(c.sunken.toArgb())
    fun textAt(text: String,x: Float,y: Float,size: Float) { p.textSize = size; canvas.drawText(text,x,y,p) }
    p.color = c.inkMuted.toArgb()
    textAt("SUNDAY  /  07:30",60f,90f,27f)
    p.color = c.ink.toArgb()
    p.isFakeBoldText = true
    textAt("晨间跑步",60f,178f,56f)
    p.isFakeBoldText = false
    p.color = c.surface.toArgb()
    canvas.drawRoundRect(54f,248f,746f,646f,44f,44f,p)
    val heights = if (after) listOf(88,142,104,180,140,206,174) else listOf(126,140,81,112,97,172,134)
    heights.forEachIndexed { i,h ->
        p.color = (if (after) c.accent else c.inkMuted).toArgb()
        val x = 112f+i*88
        canvas.drawRoundRect(x,554f-h,x+48,554f,18f,18f,p)
    }
    p.color = c.ink.toArgb()
    textAt(if (after) "本周   24.6 km" else "本周   17.5 km",106f,326f,35f)
    p.color = (if (after) c.accent else c.ink).toArgb()
    val r = if (after) 58f else 12f
    canvas.drawRoundRect(54f,710f,746f,824f,r,r,p)
    p.color = c.surface.toArgb()
    textAt("开始跑步",316f,781f,42f)
    return b
}

@Composable
private fun EngineScene() {
    var phase by remember { mutableIntStateOf(0) }
    var fail by remember { mutableStateOf(false) }
    val states = listOf("待更新","校验签名","等待空闲","启动与协议握手","更新完成","已恢复上一版本")
    LaunchedEffect(phase) {
        if (phase in 1..3) { pocketPause(1150); phase = if (phase == 3 && fail) 5 else phase+1 }
    }
    PText("此手机 · 运行环境",style = Pocket.type.title)
    PText("离线模拟",color = Pocket.colors.inkMuted)
    PSection("Codex CLI") {
        Column(Modifier.padding(16.dp),verticalArrangement = Arrangement.spacedBy(12.dp)) {
            PText(if (phase == 4) "0.171.0-demo.2" else "0.171.0",style = Pocket.type.title)
            PText(states[phase])
            PLinearProgress(phase.coerceAtMost(4)/4f,Modifier.fillMaxWidth())
            Row(verticalAlignment = Alignment.CenterVertically) {
                PText("模拟启动失败",Modifier.weight(1f))
                PSwitch(fail,{ fail = it },enabled = phase !in 1..4)
            }
            PButton(if (phase == 4) "恢复上一个版本" else "模拟更新",{
                phase = if (phase == 4) 5 else 1
            },enabled = phase !in 1..3)
        }
    }
    PText("Linux 环境    Ubuntu 24.04")
    PText("Pocket 助手    已安装")
}
