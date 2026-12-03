import SwiftUI
import PocketCore

struct SettingsView: View {
    @EnvironmentObject private var model: PocketModel
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("p2p-stun") private var stun = true
    @AppStorage("p2p-enabled") private var direct = true
    @State private var pairing = false
    @State private var tutorial = false
    @State private var forget: PairedComputer?
    @State private var revoke: PairedDevice?
    @State private var pushConfigured: Bool?
    var body: some View {
        PocketForm {
            HStack(spacing: 16) { PocketMark(); VStack(alignment: .leading, spacing: 4) { Text("Codex Pocket").font(PFont.titleLarge); Text("把想法带着，把事情做完").font(PFont.bodySmall).foregroundStyle(PColor.muted) } }.padding(.vertical, 16)
            PSection("执行位置") {
                ForEach(model.computers) { computer in
                    HStack { Button { model.run("switch") { try await model.chooseComputer(computer) } } label: { PRow(title: computer.name, subtitle: computer.config["ssh"].isNull ? "电脑" : "Linux SSH", icon: model.computer?.id == computer.id ? "checkmark.circle" : "desktopcomputer", chevron: false) }; Menu { Button("移除此配对", role: .destructive) { forget = computer } } label: { Image(pocket: "ellipsis").frame(width: 44, height: 44) } }.buttonStyle(.borderless)
                }
                Button { pairing = true } label: { PRow(title: "连接电脑或 SSH 主机", icon: "plus") }
            }
            PSection("连接") {
                Toggle("自动尝试点对点连接", isOn: $direct)
                if let route = model.activeRoute {
                    PRow(title: route == "p2p" ? "点对点连接" : route == "lan" ? "局域网连接" : route == "ssh" ? "SSH 连接" : "公网连接", icon: "link", chevron: false)
                }
                Button { model.run("p2p") { try await model.migrateP2P(useStun: stun) } } label: { PRow(title: "尝试点对点连接", subtitle: "验证成功后切换，失败时保留当前连接", icon: "point.3.connected.trianglepath.dotted") }.disabled(!model.online || model.migratingRoute || model.activeRoute == "p2p" || !model.capabilities.contains("p2p.v1") || model.computer?.config["ssh"].isNull == false)
                Toggle("允许 STUN 辅助连接", isOn: $stun)
            }
            PSection("通知") {
                Button { model.run("notifications") { try await model.enableNotifications() } } label: { PRow(title: "启用完成与待办通知", icon: "bell") }
                if let pushConfigured, !pushConfigured { Text("电脑尚未配置 iPhone 推送；打开 Pocket 时仍会同步进展。") .font(PFont.bodySmall).foregroundStyle(PColor.muted).padding(.horizontal, 16).padding(.bottom, 16) }
            }
            PSection("外观") {
                HStack(spacing: 4) {
                    ForEach([("system", "跟随系统"), ("light", "浅色"), ("dark", "深色")], id: \.0) { item in
                        Button { appearance = item.0 } label: {
                            Text(item.1).font(PFont.labelSmall).foregroundStyle(appearance == item.0 ? PColor.onAccentSoft : PColor.muted)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(appearance == item.0 ? PColor.accentSoft : Color.clear, in: Capsule())
                        }.buttonStyle(.plain).accessibilityAddTraits(appearance == item.0 ? [.isSelected] : [])
                    }
                }.padding(4)
            }
            PSection("帮助") {
                Button { tutorial = true } label: { PRow(title: "使用教程", icon: "book") }
                Text("在主屏幕编辑模式中添加 Pocket 灵感小组件；控制中心也可添加“记一条灵感”。").font(PFont.bodySmall).foregroundStyle(PColor.muted).padding(16)
            }
            if !model.devices.isEmpty { PSection("已配对设备") {
                ForEach(model.devices) { device in HStack {
                    PRow(title: device.name, subtitle: device.id == model.computer?.deviceID ? "这部 iPhone" : nil, icon: "iphone", chevron: false)
                    if model.capabilities.contains("devices/revoke") { Button("撤销配对", role: .destructive) { revoke = device }.font(PFont.bodySmall).padding(.trailing, 16).disabled(!model.online) }
                }.buttonStyle(.borderless) }
            } }
            Text("版本 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0")").font(PFont.bodySmall).foregroundStyle(PColor.muted)
        }.pocketNavigation(title: "管理", back: false)
            .sheet(isPresented: $pairing) { NavigationStack { PairingView() } }
            .sheet(isPresented: $tutorial) { TutorialView() }
            .confirmationDialog("移除配对后，需要电脑上的新配对码才能重新连接。", isPresented: Binding(get: { forget != nil }, set: { if !$0 { forget = nil } })) { Button("移除配对", role: .destructive) { if let computer = forget { model.run("forget") { try await model.forget(computer) } }; forget = nil } }
            .confirmationDialog("撤销“\(revoke?.name ?? "设备")”的配对？这台设备将失去访问这台电脑的权限。", isPresented: Binding(get: { revoke != nil }, set: { if !$0 { revoke = nil } })) {
                Button("撤销配对", role: .destructive) { if let target = revoke { model.run("revoke-device") { try await model.revokeDevice(target) } }; revoke = nil }
            }
            .task(id: "\(model.computer?.id ?? ""):\(model.online)") {
                pushConfigured = nil
                if model.online {
                    if model.capabilities.contains("devices/list") { do { try await model.loadDevices() } catch { model.error = PocketModel.friendly(error) } }
                    if model.capabilities.contains("push.apns.v1") { do { pushConfigured = try await model.read("push/status")["configured"].bool } catch { pushConfigured = false } } else { pushConfigured = false }
                }
            }
    }
}
