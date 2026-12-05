import SwiftUI
import PocketCore

struct SettingsView: View {
    @EnvironmentObject private var model: PocketModel
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("p2p-stun") private var stun = true
    @AppStorage("p2p-enabled") private var direct = true
    @State private var pairing = false
    @State private var locations = false
    @State private var creation = false
    @State private var page = 0
    @State private var clearing = false
    @State private var diagnostic: String?
    @AppStorage("glass-effects") private var glass = true
    @State private var tutorial = false
    @State private var forget: PairedComputer?
    @State private var revoke: PairedDevice?
    @State private var pushConfigured: Bool?
    var body: some View {
        VStack(spacing: 0) {
            PocketSegments(labels: ["电脑连接", "用量", "应用设置"], selection: $page)
                .padding(.horizontal, 16).padding(.vertical, 12).accessibilityIdentifier("settings-segments")
            ZStack {
                PocketSiblingPage(index: 0, selected: page, sliding: false) { connectionPage }
                PocketSiblingPage(index: 1, selected: page, sliding: false) { PocketUsageView { locations = true } }
                PocketSiblingPage(index: 2, selected: page, sliding: false) { appPage }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.pocketScreen()
            .pocketHeader(back: false) {
                Button { locations = true } label: {
                    HStack(spacing: 8) {
                        Text("管理").font(PFont.titleLarge)
                        Circle().fill(model.online ? PColor.connection : PColor.inkFaint).frame(width: 6, height: 6).frame(width: 26, height: 18)
                        Text(model.computer?.name ?? "选择电脑").font(PFont.bodySmall).foregroundStyle(PColor.muted).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        PocketGlyph(icon: "ExpandMore", size: 14).foregroundStyle(PColor.muted)
                    }.padding(.leading, 16).padding(.trailing, 12).frame(minHeight: 48).pocketGlass(in: Capsule(), clear: true)
                }.buttonStyle(PocketRowButtonStyle()).accessibilityIdentifier("home-host")
            } trailing: {
                PocketIconButton(icon: "Edit", label: "新对话", solid: true) { creation = true }
                    .disabled(!model.online).pocketMorphSource("new-chat", radius: 24)
            }
            .navigationDestination(isPresented: $creation) { CreateConversationView() }
            .pocketSheet(isPresented: $locations, fraction: 0.8) { NavigationStack { locationPage } }
            .navigationDestination(isPresented: $pairing) { PairingView() }
            .fullScreenCover(isPresented: $tutorial) { TutorialView() }
            .pocketDialog("移除配对", isPresented: Binding(get: { forget != nil }, set: { if !$0 { forget = nil } }), confirm: "移除配对",
                message: "移除配对后，需要电脑上的新配对码才能重新连接。", destructive: true) {
                    if let computer = forget { model.run("forget") { try await model.forget(computer) } }; forget = nil
                }
            .pocketDialog("撤销配对", isPresented: Binding(get: { revoke != nil }, set: { if !$0 { revoke = nil } }), confirm: "撤销配对",
                message: "这台设备将失去访问这台电脑的权限。", destructive: true) {
                    if let target = revoke { model.run("revoke-device") { try await model.revokeDevice(target) } }; revoke = nil
                }
            .pocketDialog("清除历史缓存", isPresented: $clearing, confirm: "清除缓存", message: "清除这台电脑在手机上的历史缓存，下次连接时重新读取。草稿和灵感仍然保留。", destructive: true) {
                if let computer = model.computer {
                    model.run("clear-history") {
                        await model.saveDrafts()
                        try await model.store?.clearHistory(computer: computer.id)
                        await model.stopConnection(); model.cursors = [:]; model.timeline = Timeline(); model.startConnection()
                    }
                }
            }
            .task(id: "\(model.computer?.id ?? ""):\(model.online)") {
                pushConfigured = nil
                if model.online {
                    if model.capabilities.contains("devices/list") { do { try await model.loadDevices() } catch { model.error = PocketModel.friendly(error) } }
                    if model.capabilities.contains("push.apns.v1") { do { pushConfigured = try await model.read("push/status")["configured"].bool } catch { pushConfigured = false } } else { pushConfigured = false }
                }
            }
    }
    private func pageTitle(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).pocketText(PType.titleLarge).accessibilityAddTraits(.isHeader)
            Text(detail).pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
    }
    private var connectionPage: some View {
        PocketForm {
            pageTitle("电脑连接", "查看连接状态与已配对设备")
            Button { locations = true } label: { Text("执行位置").frame(maxWidth: .infinity) }
                .buttonStyle(PocketButtonStyle()).accessibilityIdentifier("settings-execution-locations")
            if let computer = model.computer {
                PSection("当前电脑") {
                    HStack(spacing: 12) {
                        PocketGlyph(icon: "Computer", size: 19).frame(width: 38, height: 38).background(PColor.sunken, in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(computer.name).pocketText(PType.title)
                            Text(model.online ? "已连接" : "正在连接电脑").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(12)
                    Text("已固定电脑证书，连接内容端到端加密。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted).padding(.horizontal, 12).padding(.vertical, 4)
                    if let route = model.activeRoute {
                        PRow(title: route == "p2p" ? "点对点连接" : route == "lan" ? "局域网连接" : route == "ssh" ? "SSH 连接" : "公网连接", icon: "Link", chevron: false)
                    }
                    if let diagnostic { Text(diagnostic).pocketText(PType.bodySmall).padding(.horizontal,12).padding(.vertical,4) }
                    Button { model.run("diagnostics") {
                        let owner = model.computer?.id
                        let result = try await model.read("diagnostics", timeout: 5_000)
                        if model.computer?.id == owner { diagnostic = "手机业务会话已建立 · \(result["runtimes"].array.count) 个运行时" }
                    } } label: { PRow(title: "连接诊断", icon: "Search") }.disabled(!model.online)
                    Button { model.run("reconnect") { await model.stopConnection(); model.startConnection() } } label: { PRow(title: "重新连接", icon: "Refresh") }
                    Button { pairing = true } label: { PRow(title: "重新扫码配对", subtitle: "更新此电脑的授权，保留会话缓存与草稿", icon: "QrCodeScanner") }
                }
                if !model.runtimes.isEmpty {
                    PSection("运行环境") {
                        ForEach(Array(model.runtimes.enumerated()), id: \.element.id) { index, runtime in
                            HStack(spacing: 10) {
                                PocketGlyph(icon: "Computer", size: 19).frame(width: 38, height: 38).background(PColor.sunken, in: Circle())
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(runtime.label + " · \(index + 1)").pocketText(PType.body)
                                    Text(runtime.raw["version"].optionalString ?? "版本未提供").pocketText(PType.caption).foregroundStyle(PColor.muted).lineLimit(1)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                Text(runtime.online ? "已连接" : "离线").pocketText(PType.caption)
                            }.padding(12)
                        }
                    }
                }
                PSection("已配对设备") {
                    Button { model.run("refresh-devices") { try await model.loadDevices() } } label: { PRow(title: "刷新设备列表", icon: "Refresh") }.disabled(!model.online)
                    ForEach(model.devices) { device in
                        Button { revoke = device } label: {
                            HStack(spacing: 0) {
                                PRow(title: device.name, subtitle: device.id == computer.deviceID ? "这部 iPhone" : nil, icon: "PhoneAndroid", chevron: false)
                                Text("撤销").font(PFont.labelSmall).foregroundStyle(PColor.danger).padding(.trailing, 12)
                            }
                        }.disabled(!model.online || !model.capabilities.contains("devices/revoke"))
                    }
                    if model.devices.isEmpty { Text("刷新以查看已配对的设备。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted).padding(12) }
                }
                PSection("连接") {
                    Toggle("自动尝试点对点连接", isOn: $direct)
                    Button { model.run("p2p") { try await model.migrateP2P(useStun: stun) } } label: { PRow(title: "尝试点对点连接", subtitle: "验证成功后切换，失败时保留当前连接", icon: "Devices") }
                        .disabled(!model.online || model.migratingRoute || model.activeRoute == "p2p" || !model.capabilities.contains("p2p.v1") || !computer.config["ssh"].isNull)
                    Toggle("允许 STUN 辅助连接", isOn: $stun)
                }
            } else {
                PSection("尚未连接电脑") {
                    Text("在电脑上的 Pocket 管理页打开配对码。").pocketText(PType.body).foregroundStyle(PColor.muted).padding(12)
                    Button { pairing = true } label: { PRow(title: "扫码配对电脑", icon: "QrCodeScanner") }
                }
            }
        }.accessibilityIdentifier("settings-page:Connection")
    }
    private var appPage: some View {
        PocketForm {
            pageTitle("应用设置", "外观、后台通知与本机数据")
            PSection("外观") {
                HStack(spacing: 6) {
                    ForEach([("light", "浅色"), ("dark", "深色"), ("system", "跟随系统")], id: \.0) { item in
                        Button { appearance = item.0 } label: {
                            Text(item.1).pocketText(PType.labelSmall).foregroundStyle(appearance == item.0 ? PColor.onSolid : PColor.inkMuted)
                                .frame(maxWidth: .infinity, minHeight: 44).background(appearance == item.0 ? PColor.solid : PColor.fill, in: Capsule())
                        }.buttonStyle(.plain).accessibilityAddTraits(appearance == item.0 ? [.isSelected] : [])
                    }
                }.padding(8)
                Toggle(isOn: $glass) {
                    HStack(spacing: 12) {
                        PocketGlyph(icon: "AutoAwesome", size: 19)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("液态玻璃").pocketText(PType.body)
                            Text("操作区使用通透材质，关闭后更省电").pocketText(PType.caption).foregroundStyle(PColor.muted)
                        }
                    }
                }
            }
            if model.computer != nil {
                PSection("后台与通知") {
                    Button { model.run("notifications") { try await model.enableNotifications() } } label: { PRow(title: "完成与待办通知", subtitle: pushConfigured == false ? "电脑尚未配置 iPhone 推送；打开 Pocket 时仍会同步进展。" : nil, icon: "NotificationsNone") }
                }
            }
            PSection("帮助") {
                Button { tutorial = true } label: { PRow(title: "使用教程", subtitle: "重新看一遍配对、对话、确认和助理的用法", icon: "Lightbulb") }
                PRow(title: "把灵感放到桌面", subtitle: "在主屏幕编辑模式中添加 Pocket 灵感小组件", icon: "Edit", chevron: false)
            }
            PSection("关于") {
                PRow(title: "Codex Pocket", subtitle: "版本 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.1")", icon: "Info", chevron: false)
            }
            if let computer = model.computer {
                PSection("本机数据") {
                    Button { clearing = true } label: { PRow(title: "清除历史缓存", icon: "DeleteOutline") }
                    Button(role: .destructive) { forget = computer } label: { PRow(title: "忘记此电脑", icon: "Unplug") }
                }
            }
            Text("阅读字体使用 MiSans，版权归小米所有。字体原文件及许可协议随应用提供。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted).padding(.horizontal, 8)
        }.accessibilityIdentifier("settings-page:App")
    }
    private var locationPage: some View {
        PocketForm {
            PSection {
                ForEach(model.computers) { computer in
                    HStack {
                        Button { locations = false; model.run("switch") { try await model.chooseComputer(computer) } } label: { PRow(title: computer.name, subtitle: computer.config["ssh"].isNull ? "电脑" : "Linux SSH", icon: model.computer?.id == computer.id ? "CheckCircle" : "Computer", chevron: false) }
                        Button { forget = computer } label: { PocketGlyph(icon: "DeleteOutline").frame(width: 48, height: 48) }.accessibilityLabel("移除配对")
                    }
                }
                Button { locations = false; pairing = true } label: { PRow(title: "连接电脑或 SSH 主机", icon: "Add") }
            }
        }.pocketNavigation(title: "执行位置")
    }

}
