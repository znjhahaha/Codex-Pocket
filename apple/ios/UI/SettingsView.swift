import SwiftUI
import PocketCore

struct SettingsView: View {
    @EnvironmentObject private var model: PocketModel
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("p2p-stun") private var stun = true
    @State private var pairing = false
    @State private var tutorial = false
    @State private var forget: PairedComputer?
    @State private var devices: [JSON] = []
    @State private var pushConfigured: Bool?
    var body: some View {
        PocketPage {
            HStack(spacing: 16) { PocketMark(); VStack(alignment: .leading, spacing: 4) { Text("Codex Pocket").font(.title2.weight(.semibold)); Text("把想法带着，把事情做完").font(.subheadline).foregroundStyle(PColor.muted) } }.padding(.vertical, 16)
            PSection("执行位置") {
                ForEach(model.computers) { computer in
                    HStack { Button { model.run("switch") { try await model.chooseComputer(computer) } } label: { PRow(title: computer.name, subtitle: computer.config["ssh"].isNull ? "电脑" : "Linux SSH", icon: model.computer?.id == computer.id ? "checkmark.circle" : "desktopcomputer", chevron: false) }; Menu { Button("移除此配对", role: .destructive) { forget = computer } } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44).padding(.trailing, 6) } }
                }
                Button { pairing = true } label: { PRow(title: "连接电脑或 SSH 主机", icon: "plus") }
            }
            PSection("连接") {
                Button { model.run("p2p") { try await model.migrateP2P(useStun: stun) } } label: { PRow(title: "尝试点对点连接", subtitle: "验证成功后切换，失败时保留当前连接", icon: "point.3.connected.trianglepath.dotted") }.disabled(!model.online || model.computer?.config["ssh"].isNull == false)
                Toggle("允许 STUN 辅助连接", isOn: $stun).padding()
            }
            PSection("通知") {
                Button { model.run("notifications") { try await model.enableNotifications() } } label: { PRow(title: "启用完成与待办通知", icon: "bell") }
                if let pushConfigured, !pushConfigured { Text("电脑尚未配置 iPhone 推送；打开 Pocket 时仍会同步进展。") .font(.footnote).foregroundStyle(PColor.muted).padding(.horizontal, 16).padding(.bottom, 16) }
            }
            PSection("外观") { Picker("主题", selection: $appearance) { Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark") }.padding() }
            PSection("帮助") {
                Button { tutorial = true } label: { PRow(title: "使用教程", icon: "book") }
                Text("在主屏幕编辑模式中添加 Pocket 灵感小组件；控制中心也可添加“记一条灵感”。").font(.footnote).foregroundStyle(PColor.muted).padding(16)
            }
            if !devices.isEmpty { PSection("已配对设备") { ForEach(devices, id: \.["id"]) { device in PRow(title: device["name"].optionalString ?? device["deviceName"].optionalString ?? "设备", subtitle: device["lastSeen"].optionalString, icon: "iphone", chevron: false) } } }
            Text("版本 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0")").font(.footnote).foregroundStyle(PColor.muted)
        }.navigationTitle("设置")
            .sheet(isPresented: $pairing) { NavigationStack { PairingView() } }
            .sheet(isPresented: $tutorial) { TutorialView() }
            .confirmationDialog("移除配对后，需要电脑上的新配对码才能重新连接。", isPresented: Binding(get: { forget != nil }, set: { if !$0 { forget = nil } })) { Button("移除配对", role: .destructive) { if let computer = forget { model.run("forget") { try await model.forget(computer) } }; forget = nil } }
            .task {
                if model.online {
                    if model.capabilities.contains("devices/list") { do { devices = try await model.read("devices/list")["data"].array } catch {} }
                    if model.capabilities.contains("push.apns.v1") { do { pushConfigured = try await model.read("push/status")["configured"].bool } catch { pushConfigured = false } } else { pushConfigured = false }
                }
            }
    }
}

extension PocketModel {
    func migrateP2P(useStun: Bool) async throws {
        guard online, let old = connection, let paired = computer, paired.config["ssh"].isNull else { throw PocketError.unavailable("请先通过电脑配对连接。") }
        guard await old.availableP2P() else { throw PocketError.unavailable("此构建暂未包含点对点连接组件。") }
        let ticket = generation, candidate = WireConnection()
        do {
            let hello = try await candidate.connectP2P(config: paired.config, signaling: old, credentials: paired.hello, generation: ticket, useStun: useStun)
            try paired.verifyHello(hello)
            guard generation == ticket, connection === old else { throw PocketError.staleConnection }
            // Admission includes authenticated identity and a successful sync before dropping the signaling route.
            let baseline = try await candidate.request(method: "sync", params: ["cursors": .object(cursors.mapValues(\.json))], commandID: nil)
            guard baseline["snapshotRequired"].array.isEmpty else { throw PocketError.unavailable("对话正在更新，请稍后再切换连接。") }
            guard generation == ticket, connection === old else { throw PocketError.staleConnection }
            connection = candidate
            for event in baseline["events"].array { try await consumeEvent(event) }
            approvals = baseline["pendingRequests"].array.compactMap(PendingApproval.init)
            await old.disconnect()
        } catch { if connection === candidate { connection = old }; await candidate.disconnect(); throw error }
    }
}
