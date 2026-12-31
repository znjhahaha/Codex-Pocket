<div align="center">
  <img src="docs/images/v071-app-icon.png" width="88" alt="Codex Pocket" />
  <h1>Codex Pocket</h1>
  <p><strong>把电脑上的 Codex 任务装进口袋。</strong><br />用 Android 手机随手记下灵感、一键交给 Codex 实施，实时看进度、审代码 Diff、审批命令、调整模型与方向；下一版起还能带上 Claude Code 等其他编程 Agent，在一条对话里组成小组分工干活。项目代码与模型凭据始终留在你的设备上。</p>
  <p>
    <a href="README.en.md">English</a> ·
    <a href="https://codex-pocket.pages.dev">官网</a> ·
    <a href="https://github.com/znjhahaha/Codex-Pocket/releases/latest">下载安装</a> ·
    <a href="#功能一览">功能一览</a> ·
    <a href="#下一版即将发布">下一版</a> ·
    <a href="#近期版本新增">近期新增</a> ·
    <a href="#2-灵感想到就记交给-codex-实施">灵感</a> ·
    <a href="#三步快速连接">三步连接</a> ·
    <a href="#多端执行位置">执行位置</a> ·
    <a href="#全栈开源架构">开源架构</a> ·
    <a href="#常见问题">常见问题</a> ·
    <a href="#社区认可">社区认可</a>
  </p>
  <p>
    <a href="https://github.com/znjhahaha/Codex-Pocket/releases/latest"><img src="https://img.shields.io/github/v/release/znjhahaha/Codex-Pocket?label=%E6%9C%80%E6%96%B0%E6%AD%A3%E5%BC%8F%E7%89%88" alt="最新正式版" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/github/license/znjhahaha/Codex-Pocket" alt="MIT License" /></a>
    <img src="https://img.shields.io/badge/Android-9%2B-3DDC84" alt="Android 9 及以上" />
    <img src="https://img.shields.io/badge/Windows-0078D4" alt="Windows" />
  </p>
  <p><sub>社区个人开源项目（MIT License），与 OpenAI 官方产品没有任何隶属关系。连接电脑使用时，电脑需保持开机并联网。</sub></p>
</div>

<p align="center">
  <img src="docs/images/v071-hero.png" width="100%" alt="Codex Pocket：电脑上的 Codex 任务，装进口袋" />
</p>

---

## 为什么做 Codex Pocket？

在电脑上让 Codex 跑重构、排查问题或多子代理长任务时，离开工位就只能干等。**Codex Pocket** 通过本地 Rust 桥接与端到端加密链路，让你用 Android 手机无缝衔接电脑上的开发任务：

- **真正接管同一个原生会话**：默认采用「跟随桌面」模式，直接读写 Codex 桌面端的原生会话，手机和电脑看到同一份上下文，不另起割裂的聊天壳；也可以显式选用「独立 CLI」，任务空闲后安全交还桌面端。
- **灵感随手记，一键交给 Codex**：「灵感」页写一句就存好，不用起标题、离线也能记；待办、标签、桌面小组件和其他 App 的「分享」都能直接记。选中一条点「实施」，Pocket 就新开一个带着它的会话，做完的结果回填到这条灵感上。
- **源码与 API 凭据不离开你的设备**：手机不接收也不保存模型密钥，所有命令执行与代码改动都在你的电脑或自有主机上完成；走公网中转时仅传输端到端 TLS 加密后的字节流。
- **不止连接 Windows 电脑**：除 Windows（桌面端 / 独立 CLI）外，还支持直连 **Linux SSH 服务器**（自动部署经签名校验的静态运行时）以及 **Android 本机运行**。
- **不止 Codex（下一版）**：Claude Code、Gemini CLI、OpenCode 等支持 ACP 协议的编程 Agent 也能在手机上新建对话、审批、切模式；几个 Agent 还能在同一条对话里组成小组，用 `@` 分工、并行干活，做完由主持人汇总。
- **全自研无 Material 移动端体验**：Android 客户端基于 Jetpack Compose 自研 `ui.kit` 与物理弹簧动效体系（会话从列表行展开、消息从输入框飞入对话、手势跟手滑块、原位气泡编辑、66 个交互微动效图标与 10 章动效引导教程）。

---

## 功能一览

### 1. 项目会话管理与原生子代理

- 按项目归类与筛选会话，支持搜索、置顶、重命名、归档与草稿保留，支持 `codex://threads/…` 深度链接跳转；会话从列表里的那一行展开，返回时收回原位。
- 流式阅读 Markdown、结构化表格、行内代码、图片恢复与折叠命令过程；命令、编辑与测试结果随任务实时更新，正在运行的工具图标会动起来。
- 展开原生子代理面板即可实时查看所有子任务状态与只读执行记录（[截图](docs/images/v07-subagents.png)）。

<table>
  <tr>
    <td width="50%"><img src="docs/images/v071-sessions.png" alt="按项目筛选会话" /></td>
    <td width="50%"><img src="docs/images/v071-live.png" alt="命令、编辑与测试实时同步" /></td>
  </tr>
</table>

### 2. 灵感：想到就记，交给 Codex 实施

- 在「灵感」页底部写一句就存好：不用起标题，也不用想放哪里，离线也能记。笔记按置顶 / 今天 / 昨天 / 近 7 天 / 更早排列，写 `#` 时按已有标签补全，从列表删除后 6 秒内可以撤销。
- 正文里的 `- [ ]` 行就是待办：在卡片上原地勾选，勾完最后一项整条收进「已完成」；标题栏的清单按钮只看还有事要做的笔记。
- 不打开 Pocket 也能记：桌面小组件（含待办入口）、快捷设置磁贴、其他 App 的「分享」，以及选中文字后的「存到灵感」。
- 点一条灵感的「实施」，选择直接在项目里开发或新建 git worktree：Pocket 新开会话并把这条灵感以引用的形式放进草稿（不粘贴全文），选好项目后由你点发送；会话的进度与结果回填到灵感卡片上。也可以让电脑上的 Codex 先帮你把一句话说清楚。

<table>
  <tr>
    <td width="50%"><img src="docs/images/v071-stash.png" alt="灵感：写一句就存好" /></td>
    <td width="50%"><img src="docs/images/v071-implement.png" alt="一句灵感交给 Codex 实施" /></td>
  </tr>
</table>

### 3. 逐行审阅代码 Diff 与随时干预方向

- 已完成改动按文件汇总增删行数，支持内联展开与全屏差异阅读；点按行号即可把评论加进下一条消息的草稿，由你确认后发送。
- 不回电脑也能掌控进度：支持续聊、立即引导（Steer）、加入队列、停止本轮、命令审批与逐题作答；可随时切换模型、拖动思考强度滑轨，以及在运行时支持时开关 Plan 模式和 Fast。
- 支持原位编辑可定位的用户消息气泡（撤回会话记录**不会**自动撤销已发生的文件修改）。

<table>
  <tr>
    <td width="50%"><img src="docs/images/v071-diff.png" alt="手机端逐行审阅代码更改" /></td>
    <td width="50%"><img src="docs/images/v071-control.png" alt="随时调整模型、思考强度与执行方向" /></td>
  </tr>
</table>

### 4. 用量统计、口袋助理与文件浏览

- **工作区文件与用量看板**：随手浏览电脑项目目录与 Markdown 预览；内置用量与花费面板，可在原生 Codex 用量记录与本机 CC Switch 记录（只读）之间切换，按日期、上游、模型和会话统计 Token、费用、首字耗时与输出速度。
- **口袋助理**：入口是一个会眨眼的对话气泡。打开后按时间问候并给出起手建议；交代一件事，它会查项目、派出工作会话并带回结论，回复里的引用卡片可直接打开对应会话。计划与提醒、工作对话、文件、记忆和历史对话集中在概览里；执行权限可选「按需确认」或「完全访问」，称呼、语气与模型在助理设置里调整。

<table>
  <tr>
    <td width="50%"><img src="docs/images/v071-usage.png" alt="用量、花费与速度延迟趋势" /></td>
    <td width="50%"><img src="docs/images/v071-assistant.png" alt="口袋助理带回结论与引用卡片" /></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/images/v071-files.png" alt="项目文件与 Markdown 预览" /></td>
    <td width="50%"><img src="docs/images/v071-tour.png" alt="第一次打开的十章动效引导" /></td>
  </tr>
</table>

### 5. 端到端加密与连接诊断

- 配对时校验电脑身份证书，线路状态、已安装版本、运行桥接版本与后台监督状态在手机端与桌面端透明可查。

<p align="center">
  <img src="docs/images/v071-security.png" width="85%" alt="端到端加密与电脑身份校验" />
</p>

> 以上移动端预览取自宣传片 v4：在 MuMu 模拟器上对演示项目 `pocket-demo` 录制的真实浅色界面，电脑名与本机路径已作模糊处理。灵感待办、助理概览与执行权限等部分画面来自主分支开发版本，将随下一个版本发布。

---

## 下一版即将发布

以下功能已在开发分支完成并在 MuMu 模拟器上实测，**尚未进入正式版**（当前最新正式版为 1.0.10），将随下一个版本发布。手机端与电脑端需要同时升级到新版本才能使用。

### 其他编程 Agent

- **新建对话时选「由谁来做」**：Codex 之外，电脑上装了哪个 Agent 就列出哪个。内置识别 23 个支持 [Agent Client Protocol](https://agentclientprotocol.com)（ACP）的 Agent：Claude Code、Gemini CLI、OpenCode、Qwen Code、GitHub Copilot、Cursor Agent、Goose、Kiro、Kimi、Cline、Factory Droid 等；没装的折叠在下面并写明原因。也可以在电脑上用 `agents.json` 自己添加。目前只有 Windows 电脑端带 ACP 适配器，Linux SSH 与 macOS 暂不支持其他 Agent。
- **用起来和 Codex 的对话一样**：流式回复、命令与文件改动、审批和逐题作答都走手机；能排队、引导、分支、压缩。Agent 自己的模式（动手前要不要先问你）在输入框旁边切换，「全部放行」类模式用警示色标出；Agent 自己的斜杠命令出现在 `/` 菜单里。
- **每个 Agent 有自己的图标和动效**：首页、对话头部和菜单里都看得出这条对话是谁在做，Claude 工作时是它的火花。首页列表可以按 Agent 筛选。
- **对话之间协作**：对话菜单里的「交给其他 Agent」把当前上下文交给另一个 Agent 接着做；「派一个任务」让另一个 Agent 去做一件事，输入框上方能看到它的进度，做完可以一键把结果带回草稿。Agent 自己也能通过 Pocket 提供的协作工具派任务给别的对话。
- 只出现 Agent 真正支持的功能：编辑已发送的消息、目标（goal）这类 ACP 里没有对应的功能不会显示，Codex 专有的权限、扩展、额度等也不会出现在其他 Agent 的对话里。

### 小组：一条对话里的多个成员

- 在对话里建一个小组，比如前端、后端、评审、测试，每个成员是由某个 Agent 扮演的角色，可以分别选模型（例如前端用 Claude Code · haiku，后端用 Codex）。对话本身的 Agent 是主持人。
- 用 `@前端` 叫成员；一条消息 `@` 几个成员，他们就同时开工。成员之间能在回答里 `@` 对方接力（有层数上限），也能请评审成员审某个成员的改动，评审结论和逐条意见卡片显示在对话里。
- **主持人自动收尾**：你或主持人派出去的活全部结束后，主持人自动接一轮，汇总谁做了什么；你中途停掉某个成员，主持人也会接着处理，并且不会再自己叫回被停掉的成员。
- **主持人提议新成员**：主持人觉得需要一个测试员时，会在回答下方给出提议卡（例如「测试 · Claude Code · haiku：负责…」），你点「加入」才会入座，也可以先改一下再加入。
- **看得出成员正在做什么**：每个成员的块里实时显示当前动作（「正在运行 Terminal」「正在编辑 index.html」）和用时；超过 3 分钟没有新动静会变成警示色，提示可能卡住了，旁边就是「停止」。成员工作时，左侧的线会分成两条轨道，信号沿一条下行、在底部转向、沿另一条回到成员头像。
- 规则可以随时开关：主持人派活、成员互叫、做完汇总、接力层数。被规则拦下的请求放在「等你决定」里，由你决定是否开始。
- 每个成员都有自己完整的会话，点块头上的图标就能打开；Windows 管理窗口的「小组」页（Ctrl+5）可以查看成员在做什么、停止成员、改分工和规则。

<table>
  <tr>
    <td width="50%"><img src="docs/images/v11-team-working.png" alt="小组成员正在工作：实时动作与双轨信号线" /></td>
    <td width="50%"><img src="docs/images/v11-team-proposal.png" alt="主持人提议新成员，点加入才入座" /></td>
  </tr>
</table>

### 导入 Claude Code 的历史会话

- 直接在命令行里开的 Claude Code 会话，现在可以导入 Pocket：按 Agent、标题或目录关键字、时间（今天 / 7 天 / 30 天 / 全部）和项目筛选，可以多选或全选，逐条导入并显示进度。
- 已经在 Pocket 里的默认隐藏；导入的对话在列表里带「导入」标记，打开就是完整的历史，可以接着聊。导入后在 Pocket 和命令行都能继续，但不要同时在两边聊。
- 入口在新建对话页（选了 Claude Code 等其他 Agent 之后）和首页按 Agent 筛选后的列表顶部；Windows 管理窗口新增「历史会话」页（Ctrl+6），同样可以筛选和导入。

<table>
  <tr>
    <td width="50%"><img src="docs/images/v11-history-import.png" alt="导入历史会话：按时间与项目筛选、多选" /></td>
    <td width="50%"><img src="docs/images/v11-imported-conversation.png" alt="导入的会话在手机上接着聊" /></td>
  </tr>
</table>

### 找回说过的话与回来看一眼

- **全文搜索**：首页搜索框除了匹配标题，还会在电脑上搜所有对话里你和 Agent 说过的话，结果点开直接跳到那条消息；对话菜单里的「在对话中查找」在当前对话里逐条定位。
- **回来看一眼**：离开一条对话 3 分钟以上再回来，顶部会告诉你这段时间发生了什么：离开多久、改了哪些文件、跑了多少命令（几条失败）、完成了几轮、有什么在等你；「从这里看起」跳到第一条没看过的消息。统计在手机本地完成，不请求电脑也不调用模型。
- **界面变化**：在手机上预览页面时，每一轮改了文件之后预览会给页面拍一张图；对话菜单里的「界面变化」按时间排列这些图，选两张就能拖动对比。
- **App 内反馈**：设置 › 关于 › 反馈问题，直接带上 App 版本和连接状态打开 GitHub Issue，不会带电脑名、路径或对话内容。

> 以上「下一版」截图为开发中版本在 MuMu 模拟器上的真实画面，导入列表里的项目名与会话标题已作模糊处理。

---

## 近期版本新增

- **终端与页面预览**：对话里显示 Codex 正在运行的终端，可在手机上停止；电脑上 `localhost` 的页面可在手机上预览，点选或框选元素写说明，连同截图交给 Codex；「让 Codex 看看」由一个独立的只读 Codex 对照项目代码检查页面。
- **跟进一件事**：在自己发出的消息上选择「跟进这件事」，从首页的任务中心查看进度，任务结束后继续提修改意见或确认完成。
- **交互式回答与画面对比**：支持的回答可以直接调参数看预览；网页预览可保存修改前的画面，与当前页面拖动对比；多条消息可分享为图片，分享前遮挡敏感内容。
- **阅读**：原生渲染代码评审批注卡片和离线公式排版；回复生成时文字按均匀速度写出。
- **界面语言**：简体中文、English 或跟随系统；长按应用图标可从快捷方式打开最近的对话。
- **对话占用**：手机离开对话页后，空闲的对话会归还给电脑，Codex 桌面端可以正常打开它。
- **Windows 管理窗口**：侧栏分区和 Ctrl+K 命令面板，可开启「任务运行时保持唤醒」，安装失败时显示出错步骤和原因。

每个版本的完整说明见 [Releases](https://github.com/znjhahaha/Codex-Pocket/releases)。

---

## 下载与安装

前往 [GitHub Releases](https://github.com/znjhahaha/Codex-Pocket/releases) 下载**同一版本**的电脑端与手机端安装包：

- **Windows `Setup.exe`**（推荐）：双击安装；覆盖升级时会自动暂存新版本、在安全边界内重启 Pocket 后台（`pocket-supervisor` / `pocket-agent`）并打开新版管理窗口，**不会中断正在运行的 Codex 桌面端与忙碌任务**。
- **Android `APK`**：安装到 Android 9（API 28）及以上手机；升级直接覆盖安装，自动保留已有配对记录与本地草稿。
- **Windows 便携 ZIP / 源码归档 / SHA-256 清单**：随 Release 一并提供。

> 最新正式版见 [Releases](https://github.com/znjhahaha/Codex-Pocket/releases/latest)；手机端可在 设置 › 关于 › 检查更新 里直接下载安装新版本。Windows 安装器暂未购买商用 Authenticode 代码签名证书，首次运行系统可能提示未知发布者；项目全部源码与构建脚本均已公开，也支持自行源码编译。

- **用 Obtainium 跟随更新**：在 [Obtainium](https://github.com/ImranR98/Obtainium) 里添加本仓库地址 `https://github.com/znjhahaha/Codex-Pocket`，它会从 Releases 里取最新的 APK。
- **iPhone 与 Mac**：目前只有预览版（`v1.0.1-preview.2`），需要自行签名安装，尚未随正式版更新；说明见 [apple/IOS-PREVIEW.zh-CN.md](apple/IOS-PREVIEW.zh-CN.md)。

---

## 三步快速连接

1. **安装并启动电脑端**：先确保电脑上已有可正常使用的 Codex，运行 `Setup.exe` 安装后，从开始菜单打开 **Codex Pocket**。
2. **点击「开启连接」跟随引导**：局域网会自动检测，无需手动填写 IP 或选网卡；只需按需决定是否同时配置公网（Cloudflare 隧道、自有服务器中转，或暂不配置公网）。
3. **就绪后扫码配对**：等待线路与 Codex 状态检查通过并展示二维码，手机端打开 Codex Pocket 扫码确认电脑名称，即可直接选项目开始使用。第一次打开 App 会先播放 10 章动效引导，之后可在「管理 › 应用设置 › 使用教程」重看。

<table>
  <tr>
    <td width="50%"><img src="docs/images/v063-connection-choices.png" alt="Windows 连接引导：选择公网方式" /></td>
    <td width="50%"><img src="docs/images/v06-connection.png" alt="Windows 桌面端连接总览" /></td>
  </tr>
</table>

<sub>以上桌面端界面为真实前端演示数据渲染，更多引导截图见：[局域网设置](docs/images/v063-lan-guide.png) · [Cloudflare 等待状态](docs/images/v063-cloudflare-waiting.png) · [扫码窗口示例](docs/images/v06-pairing-fixture.png) · [连接与部署设置](docs/images/v06-settings.png)。</sub>

### 连接方式对比

| 连接方式 | 适用场景 | 准备条件 |
| --- | --- | --- |
| **局域网直连** | 手机和电脑在同一 Wi-Fi / 内网 | 专用网络防火墙放行 Pocket 端口，自动发现、延迟最低 |
| **临时 Cloudflare 隧道** | 临时外出使用，不想准备服务器 | 电脑可访问 Cloudflare；一键开启，重启后临时地址可能变化 |
| **固定域名隧道** | 希望外出长期使用固定公网地址 | Cloudflare 账号、域名与受限 API Token（电脑本地加密保存） |
| **自建加密中转** | 已有 VPS，希望完全自主可控 | Ubuntu / Debian、SSH、域名及 80/443 端口；可在桌面端校验指纹并一键 SSH 部署或回滚 |

自动模式默认**同网优先局域网、离网自动切公网**；切换线路时会先验证同一台电脑的证书与授权再恢复消息游标，不会重复发送未确认的写操作。

---

## 多端执行位置

在手机「管理 › 电脑连接 › 执行位置」里切换：已配对的电脑、这台手机，或添加 Linux SSH 主机。项目、对话与用量都跟随所选位置。

<p align="center">
  <img src="docs/images/v071-locations.png" width="85%" alt="执行位置：电脑、此手机与 SSH 主机" />
</p>

### 1. Windows 电脑（跟随桌面 / 独立 CLI）

- **跟随桌面（默认）**：桌面未运行时由 Pocket 自动拉起；始终共享 Codex 桌面原生会话，手机重连不会把桌面会话切给 CLI。
- **独立 CLI 与交还桌面**：需要独立运行时可显式选择「独立 CLI」；已有 CLI 会话可在空闲后选择「交还桌面」，Pocket 会释放订阅并核对占用解除后再交回桌面端，不会强杀外部 CLI 进程。

### 2. Linux SSH 服务器

- 在手机端直接添加 Linux SSH 执行位置，通过签名校验的静态 musl 运行时在远端自动部署与升级后台，离开 Windows 电脑也能直连开发服务器跑 Codex 任务。构建说明见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md#linux-ssh-运行环境)。

### 3. Android 本机运行（This Phone）

- 支持在支持本机运行时的构建变体中，把手机本身作为一个执行位置：支持按类似 CC Switch 的方式配置模型服务商、自动发现可用模型，以及通过压缩包导入/导出本地项目工作区。

---

## 全栈开源架构

本项目所有核心端与部署模板均采用 MIT 协议完整开源：

| 模块目录 | 技术栈 | 核心职责 |
| --- | --- | --- |
| `android/app` | Kotlin · Jetpack Compose（零 Material 自研 `ui.kit`）· Room · OkHttp · Markwon | 移动端界面与物理动效、会话与子代理阅读、Diff 审阅、灵感与桌面小组件、用量图表、口袋助理、本机与 SSH 执行位置、其他 Agent 与小组、历史会话导入、全文搜索 |
| `android/wire` | Kotlin | WSS、端到端 TLS、设备配对、SSH Linux 运行时对接与消息同步协议 |
| `crates/agent` · `bridge` · `cli-adapter` | Rust (Edition 2024) · Tokio | Windows/Linux 后台助手、Codex 桌面 stdio 桥接、双端审批仲裁、原生 CLI daemon 适配与用量采集；托管其他 Agent、协调小组成员、对话之间的协作与全文搜索 |
| `crates/acp-adapter` | Rust · Tokio | 把 Claude Code 等 ACP Agent 包装成 Codex app-server 的协议：一条 Pocket 对话对应一个 ACP 会话，处理审批、模式、排队、压缩与历史会话导入 |
| `crates/core` · `tunnel` · `network` · `relay` | Rust | 会话状态机、端到端 TLS 隧道、多线路竞速切换与密文中转服务 |
| `crates/runtime-host` · `runtime-ipc` · `p2p` & `native/p2p` | Rust · C++ · CMake | 独立运行时宿主、IPC 协议与 P2P DataChannel 底层适配 |
| `desktop` | Tauri 2 · React 19 · TypeScript · Vite | Windows 管理端界面、三步连接引导、系统托盘、监督进程与可恢复升级器、小组与历史会话页 |
| `deploy` · `scripts` | Docker · Caddy · PowerShell · Python | 自建中转容器模板、签名打包发布、跨平台构建与端到端测试脚本 |

---

## 常见问题

<details>
<summary><strong>关掉 Windows 管理窗口会断开连接吗？</strong></summary>

不会。关闭窗口后 Pocket 会继续在系统托盘和后台运行。只有在界面中主动点击「暂停连接」才会停止远控；开启开机自启动后会自动拉起后台与托盘，默认不弹窗打扰。
</details>

<details>
<summary><strong>升级安装新版后，为什么手机仍提示部分新功能不可用？</strong></summary>

请查看管理页的「电脑已安装」与「运行桥接版本」。升级安装器会安全重启 Pocket 后台，但不会强行杀掉正在跑任务的旧 Codex 桌面进程；等当前任务完成后正常退出并重新打开 Codex，即可载入新版桥接。不要直接双击 `pocket-bridge.exe`，它由桌面端自动调用。
</details>

<details>
<summary><strong>Fast 模式点不了或灰掉是什么原因？</strong></summary>

Fast 需要同时满足三个条件：原生运行时开放了对应设置接口、当前所选模型声明支持速度档位、以及会话处于允许修改的状态。未满足时界面会直接提示具体原因。
</details>

<details>
<summary><strong>手机编辑/撤回一条用户消息，会把代码修改一起撤销吗？</strong></summary>

不会。编辑或回退仅作用于原生会话历史记录，**不会自动撤销已经写入磁盘的文件修改**。
</details>

<details>
<summary><strong>旧会话里的图片打不开怎么办？</strong></summary>

客户端会优先从原生历史中的内嵌图片恢复，兼容读取本地临时文件，并支持失败重试与离线缓存查看；如果原生历史与本地均已丢失原图，界面会明确提示。
</details>

<details>
<summary><strong>需要交出 API Key 或放开额外权限吗？</strong></summary>

不需要。Pocket 复用你电脑上现有的 Codex 配置与权限体系，手机端不接收 API Key，中转只转发端到端加密字节。配对二维码包含设备授权信息，请勿公开或发给他人。
</details>

<details>
<summary><strong>（下一版）怎么让 Claude Code 出现在「由谁来做」里？</strong></summary>

先在电脑上装好 Claude Code 并登录，再安装它的 ACP 适配器：`npm install -g @agentclientprotocol/claude-agent-acp`。电脑端升级到新版本后，在手机上新建对话时就能选 Claude Code。其他 Agent 装好各自的命令行即可：Pocket 会在 `PATH` 以及 npm、pnpm、Bun、Scoop 等常见安装目录里找，不会为了查找而运行任何程序。没有内置的 Agent 可以写进电脑上的 `%LOCALAPPDATA%\CodexPocket\agent\agents.json`（数组，每项含 `id`、`name`、`command`、`args`），手机端不能添加或修改。
</details>

<details>
<summary><strong>（下一版）用其他 Agent 或小组会花谁的额度？</strong></summary>

用的都是你自己在电脑上登录的账号和额度，Pocket 不提供模型。小组里每个成员都是一条独立的会话，几个成员同时干活就同时消耗各自 Agent 的额度；主持人自动汇总也会多跑一轮，不需要时可以在小组规则里关掉「做完汇总」。
</details>

<details>
<summary><strong>（下一版）导入的 Claude Code 会话，还能在命令行里继续吗？</strong></summary>

能。导入只是让 Pocket 读到这条会话，原会话仍在 Claude Code 里，两边都可以接着聊；但不要同时在两边聊，否则两边会各自写入同一条会话。同一条会话再次导入时，打开的是 Pocket 里已有的那条对话。
</details>

---

## 开发、部署与更多文档

- [Windows 安装、升级与故障恢复](docs/windows-user-guide.md)
- [从源码构建与开发测试](docs/DEVELOPMENT.md)
- [手动部署自有中转服务](deploy/README.md)
- [通信协议与错误处理](docs/WIRE.md)
- [CI 与发布流程](docs/V06-RELEASE.md) · [项目历史状态与验收记录](docs/STATUS.md)
- [MIT 开源许可](LICENSE) · [第三方开源授权说明](THIRD_PARTY_NOTICES.md)

---

## 反馈与参与

遇到问题或有想要的功能，请到 [Issues](https://github.com/znjhahaha/Codex-Pocket/issues) 提交。报告问题时请附上手机端版本（设置 › 关于）、电脑端版本（Windows 管理窗口）和复现步骤。

---

## 社区认可

本项目认可 [LINUX DO](https://linux.do/) 社区倡导的「真诚、友善、团结、专业」，支持开源分享与技术交流。
