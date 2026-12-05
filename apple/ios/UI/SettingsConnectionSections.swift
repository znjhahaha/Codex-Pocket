import SwiftUI
import PocketCore

/// Insert after 当前电脑, before 运行环境. The route controls belong to this panel.
struct SettingsConnectionSections: View {
    @EnvironmentObject private var model: PocketModel
    @ObservedObject var state: SettingsConnectionState
    var routeFallback: String? = nil
    var relayVersion: JSON? = nil

    var body: some View {
        Group {
            SettingsUpstreamVersionPanel(state: state, routeFallback: routeFallback, relayVersion: relayVersion)
                .onReceive(NotificationCenter.default.publisher(for: .pocketSessionPreferencesChanged)) { notification in
                    guard let sender = notification.object as? PocketModel, sender === model else { return }
                    Task { await state.refreshPreferences(model) }
                }
            if !model.capabilities.contains("runtime.desktop.unavailable") {
                PSection("新会话默认模式") {
                    HStack(spacing: 8) {
                        ForEach(SessionMode.allCases, id: \.self) { mode in
                            Button { Task { await state.choose(mode, client: model) } } label: {
                                Text(mode.label).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(PocketButtonStyle(primary: (state.preferences?.mode ?? .desktop) == mode))
                            .disabled(!state.canChoose(model.settingsConnectionKey))
                            .accessibilityIdentifier("session-mode:" + mode.rawValue)
                            .accessibilityAddTraits((state.preferences?.mode ?? .desktop) == mode ? [.isSelected] : [])
                        }
                    }
                    Text("默认跟随桌面。独立 CLI 需要显式选择；已有任务保留当前归属。")
                        .pocketText(PType.bodySmall).padding(12)
                    Button("刷新默认模式") { Task { await state.refreshPreferences(model) } }
                        .buttonStyle(SettingsTextActionStyle())
                        .disabled(!model.online || !model.capabilities.contains("session/preferences/read"))
                        .accessibilityIdentifier("session-preferences-refresh")
                    if let error = state.preferencesError { Text(error).pocketText(PType.body).foregroundStyle(PColor.danger) }
                }
            }
        }
    }
}

struct SettingsUpstreamVersionPanel: View {
    @EnvironmentObject private var model: PocketModel
    @ObservedObject var state: SettingsConnectionState
    var routeFallback: String? = nil
    var relayVersion: JSON? = nil
    @AppStorage("p2p-enabled") private var direct = true
    @AppStorage("p2p-stun") private var stun = true
    @State private var directTaps = 0
    @State private var stunTaps = 0
    private var versions: JSON { state.observation?.versions ?? .null }
    private var routeTitle: String {
        guard model.online else { return "当前离线" }
        switch model.activeRoute {
        case "lan": return "局域网直连"
        case "p2p": return "公网直连"
        case "relay", "cloudflare": return "服务器中转"
        default: return "路线尚未确认"
        }
    }
    private var relayLabel: String {
        guard model.online else { return "离线，未核验" }
        if model.activeRoute == "lan" || model.activeRoute == "p2p" { return "未使用" }
        guard let relayVersion else { return "上游未报告版本" }
        let version = relayVersion["version"].string
        let protocolVersion = relayVersion["protocol"].optionalString ?? String(relayVersion["protocol"].int)
        return version + " · 协议 " + protocolVersion + (relayVersion["build"].optionalString.map { " · " + $0.prefix(10) } ?? "")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("线路与上游版本").pocketText(PType.title).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) {
                Text(routeTitle).pocketText(PType.titleSmall)
                if model.online {
                    Text(model.migratingRoute ? "中转可用 · 正在尝试直连" : "身份验证通过 · 手机会话已建立").pocketText(PType.bodySmall)
                }
                if let routeFallback {
                    Text(routeFallback == "direct_timeout" ? "直连尝试超时，继续使用可用线路" : routeFallback == "direct_not_stable" ? "直连尚未稳定，保留原线路" : "暂未建立直连，继续使用可用线路")
                        .pocketText(PType.bodySmall)
                }
                ForEach(["installed", "helper", "supervisor"], id: \.self) { key in
                    HStack {
                        Text(key == "installed" ? "电脑已安装" : key == "helper" ? "电脑助手运行" : "后台监督报告").pocketText(PType.body)
                        Spacer(minLength: 0)
                        Text(state.observation?.version(key) ?? "未知").pocketText(PType.bodySmall)
                    }
                }
                if versions["bridges"].array.isEmpty {
                    Text("桌面桥接：尚未取得版本").pocketText(PType.bodySmall)
                } else {
                    ForEach(Array(versions["bridges"].array.enumerated()), id: \.offset) { _, bridge in
                        let runtime = model.runtimes.first { $0.id == bridge["runtime_id"].string }
                        Text((runtime?.source == "cli" ? "CLI 连接：" : "桌面桥接：") + (bridge["version"].optionalString ?? "未知") +
                             (bridge["runtime_id"].optionalString.map { " · " + $0.prefix(12) } ?? ""))
                            .pocketText(PType.bodySmall)
                        if runtime?.raw["bridgeUpdatePending"].bool == true {
                            Text("桥接版本与助手不同，等待电脑端更新生效").pocketText(PType.caption).foregroundStyle(PColor.muted)
                        }
                    }
                }
                Text("独立宿主：" + (versions["host"]["version"].optionalString ?? "尚未取得版本")).pocketText(PType.bodySmall)
                Text("当前中继：" + relayLabel).pocketText(PType.bodySmall)
                Text(!model.online && !versions.isNull ? "显示上次认证连接记录；不代表当前进程在线。" : "安装代次与运行代次分别显示；监督进程的报告需结合电脑端进程核验。")
                    .pocketText(PType.caption).foregroundStyle(PColor.muted)
                if let observation = state.observation {
                    Text("最近获取：" + DateFormatter.localizedString(from: observation.observedAt, dateStyle: .short, timeStyle: .short))
                        .pocketText(PType.caption).foregroundStyle(PColor.muted)
                }
                Button("刷新版本与诊断") { model.run("diagnostics") { _ = try await state.inspect(model) } }
                    .buttonStyle(SettingsTextActionStyle()).disabled(!model.online)
                    .accessibilityIdentifier("settings-upstream-refresh")
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(PColor.fill, in: RoundedRectangle(cornerRadius: 24, style: .circular))
            Toggle(isOn: Binding(get: { direct }, set: {
                directTaps += 1; direct = $0; model.configureSettingsDirect(enabled: $0, stun: stun)
            })) {
                routeToggleLabel("自动尝试公网直连", subtitle: "优先保留可用连接，直连验证通过后切换", icon: "Wifi", trigger: directTaps)
            }.toggleStyle(PocketToggleStyle()).accessibilityIdentifier("settings-direct")
            if direct {
                Toggle(isOn: Binding(get: { stun }, set: {
                    stunTaps += 1; stun = $0; model.configureSettingsDirect(enabled: true, stun: $0)
                })) {
                    routeToggleLabel("允许公共 STUN 辅助发现", subtitle: "Cloudflare 可见发现请求的 IP 与端口；关闭后仍可使用中转", icon: "Info", trigger: stunTaps)
                }.toggleStyle(PocketToggleStyle()).accessibilityIdentifier("settings-stun")
            }
        }.padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func routeToggleLabel(_ title: String, subtitle: String, icon: String, trigger: Int) -> some View {
        HStack(spacing: 12) {
            PocketGlyph(icon: icon, size: 19, trigger: trigger)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).pocketText(PType.body).lineLimit(1)
                Text(subtitle).pocketText(PType.caption).foregroundStyle(PColor.muted).lineLimit(2)
            }
        }
    }
}

/// Insert immediately after 已配对设备; no row is shown for a waiting or terminal command.
struct SettingsPendingOperationsSection: View {
    @EnvironmentObject private var model: PocketModel
    @ObservedObject var state: SettingsConnectionState
    private var commands: [OutboxEntry] { SettingsPendingOperations.entries(model.outbox, computer: model.computer?.id) }
    var body: some View {
        if !commands.isEmpty {
            PSection("待确认的操作") {
                Text("这些操作不会自动重发。“未找到记录”也不能说明操作从未执行，请先在电脑端核对。")
                    .pocketText(PType.bodySmall).foregroundStyle(PColor.muted).padding(12)
                ForEach(commands) { command in
                    Text(SettingsPendingOperations.label(command, status: state.commandStatuses[command.id]))
                        .pocketText(PType.body).padding(.horizontal, 12).padding(.vertical, 4)
                }
                Button { model.run("settings-command-status") { try await state.inspectCommands(model) } } label: {
                    PRow(title: "向电脑查询状态", icon: "Search", chevron: false).frame(minHeight: 50)
                }.disabled(!model.online || !model.busy.isEmpty).accessibilityIdentifier("settings-check-commands")
            }
        }
    }
}

/// PocketTextButton's 12/8 padding and 48-point touch area; motion comes from the shared kit.
private struct SettingsTextActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    private var motion = PocketMotionPolicy()
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.pocketText(PType.label).padding(.horizontal, 12).padding(.vertical, 8)
            .frame(minHeight: 48).foregroundStyle(enabled ? PColor.ink : PColor.muted)
            .background(Capsule().fill(PColor.ink.opacity(configuration.isPressed && enabled ? 0.08 : 0)))
            .contentShape(Capsule()).scaleEffect(configuration.isPressed && enabled && motion.allowed ? 0.96 : 1)
            .animation(motion.animation(configuration.isPressed ? PocketMotion.press : PocketMotion.release), value: configuration.isPressed)
    }
}
