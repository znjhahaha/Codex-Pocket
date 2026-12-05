import SwiftUI
import AVFoundation
import PhotosUI
import Vision
import UniformTypeIdentifiers
import PocketCore
import PocketWire

struct PairingView: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var text = ""
    @State private var manual = false
    @State private var name = UIDevice.current.name
    @State private var permitted = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    @State private var torch = false
    @State private var scan = 0
    @State private var issue: String?
    @State private var reviewed: String?
    @State private var computerName = ""
    @State private var photo: PhotosPickerItem?
    private var working: Bool { model.busy.contains("pair") }
    private var active: Bool { permitted && !manual && !working && reviewed == nil && scene == .active }
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack {
                    PocketIconButton(icon: "ArrowBack", label: "返回") { dismiss() }
                    Text("连接电脑").pocketText(PType.titleLarge).frame(maxWidth: .infinity)
                    Color.clear.frame(width: 48, height: 48)
                }
                Text("扫描电脑上的配对二维码").pocketText(PType.body).foregroundStyle(PColor.muted)
                ZStack {
                    Color(uiColor: UIColor(rgb: 0x17171A))
                    if permitted { QRScanner(active: active, torch: torch, generation: scan, failure: { issue = $0 }, found: receive) }
                    if !active || !permitted {
                        VStack(spacing: 10) {
                            PocketGlyph(icon: reviewed == nil ? "QrCodeScanner" : "CheckCircle", size: 42).foregroundStyle(.white)
                            Text(reviewed != nil ? "已读取配对内容" : manual ? "正在手动配对" : !permitted ? "允许相机权限后开始扫描" : working ? "正在处理" : "扫描已暂停").font(PFont.body).foregroundStyle(.white)
                            if !permitted { Button("允许使用相机") { requestCamera() }.buttonStyle(PocketButtonStyle()).disabled(working) }
                        }.padding(28)
                    }
                    ScannerCorners().stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 3, lineCap: .round)).padding(18).allowsHitTesting(false)
                }.aspectRatio(1, contentMode: .fit).frame(maxWidth: 440).clipShape(RoundedRectangle(cornerRadius: 30)).accessibilityIdentifier("pair-preview")
                if permitted { Button { reset(); manual = false } label: { PocketLabel("重新扫描", icon: "Refresh") }.font(PFont.label).frame(minHeight: 48).disabled(working) }
                HStack(spacing: 8) {
                    Button { torch.toggle() } label: { PocketLabel(torch ? "关闭补光" : "补光灯", icon: "Sun") }.disabled(!active || AVCaptureDevice.default(for: .video)?.hasTorch != true)
                    PhotosPicker(selection: $photo, matching: .images) { PocketLabel("相册", icon: "Image") }.disabled(working)
                    Button(manual ? "收起手动配对" : "手动配对") { manual.toggle(); torch = false }.disabled(working)
                }.font(PFont.labelSmall).frame(minHeight: 48)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(["在电脑上打开 Codex Pocket", "选择连接手机，生成配对二维码", "扫描二维码，确认后安全连接"].enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .top, spacing: 12) { Text("\(index + 1)").font(PFont.label).foregroundStyle(PColor.accent); Text(step).pocketText(PType.body) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if let issue { Text(issue).font(PFont.bodySmall).foregroundStyle(PColor.danger) }
                if working { HStack(spacing: 8) { QuietWorking(); Text("正在连接电脑").font(PFont.bodySmall) } }
                if manual {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("粘贴配对码").font(PFont.labelSmall)
                        PairingSecretEditor(text: $text).frame(height: text.isEmpty ? 84 : 136).padding(12).background(PColor.sunken, in: RoundedRectangle(cornerRadius: 18)).privacySensitive().accessibilityIdentifier("pairing-code")
                        TextField("设备名称", text: $name).pocketTextField()
                        Button { pair(text) } label: { Text("安全连接").frame(maxWidth: .infinity) }.buttonStyle(PocketButtonStyle(primary: true)).disabled(text.isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working)
                    }
                }
                Text("账号和模型密钥留在电脑上，配对后通过加密连接访问。").pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                NavigationLink { SSHPairingView() } label: { PocketLabel("Linux SSH 主机", icon: "Terminal") }.font(PFont.labelSmall).frame(minHeight: 48)
            }.padding(.horizontal, 24).padding(.vertical, 12)
        }.pocketScreen().toolbar(.hidden, for: .navigationBar).pocketTransitions().scrollDismissesKeyboard(.interactively)
            .overlay { if reviewed != nil { confirmation } }
            .onChange(of: photo) { _, item in Task { await decode(item) } }
            .onDisappear { text = ""; reviewed = nil; torch = false }
    }
    private var confirmation: some View {
        ZStack {
            Color.black.opacity(0.32).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 16) {
                Text("连接电脑").font(PFont.titleLarge)
                Text(computerName).font(PFont.title).lineLimit(2)
                TextField("设备名称", text: $name).pocketTextField()
                HStack {
                    Button("取消") { reset() }.font(PFont.label).frame(minWidth: 48, minHeight: 48)
                    Spacer()
                    Button("连接") { if let reviewed { pair(reviewed) } }.buttonStyle(PocketButtonStyle(primary: true)).disabled(working || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(24).background(PColor.surface, in: RoundedRectangle(cornerRadius: 28)).padding(24).frame(maxWidth: 432)
        }
    }
    private func requestCamera() {
        AVCaptureDevice.requestAccess(for: .video) { granted in DispatchQueue.main.async { permitted = granted; if !granted { issue = "未获得相机权限，可以从相册选择或手动粘贴" } } }
    }
    private func receive(_ value: String) {
        do { let code = try PairingCode(text: value); computerName = code.computerName; reviewed = value; issue = nil; torch = false }
        catch { issue = PocketModel.friendly(error) }
    }
    private func reset() { text = ""; reviewed = nil; issue = nil; torch = false; scan += 1 }
    private func pair(_ value: String) {
        model.run("pair") {
            _ = try PairingCode(text: value)
            try await model.pair(text: value, deviceName: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)))
            text = ""; reviewed = nil; dismiss()
        }
    }
    private func decode(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        do {
            guard let bytes = try await item.loadTransferable(type: Data.self) else { return }
            let code = try await Task.detached { () -> String? in
                let request = VNDetectBarcodesRequest(); request.symbologies = [.qr]
                try VNImageRequestHandler(data: bytes).perform([request])
                return request.results?.first?.payloadStringValue
            }.value
            if let code { receive(code) } else { issue = "图片中没有可读取的二维码，请选择清晰的配对码" }
        } catch { issue = "图片暂时无法读取，请选择相册中的配对码" }
        photo = nil
    }
}
private struct ScannerCorners: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        for (x,y,sx,sy) in [(rect.minX,rect.minY,1.0,1.0),(rect.maxX,rect.minY,-1.0,1.0),(rect.minX,rect.maxY,1.0,-1.0),(rect.maxX,rect.maxY,-1.0,-1.0)] {
            p.move(to: CGPoint(x:x+24*sx,y:y)); p.addLine(to: CGPoint(x:x,y:y)); p.addLine(to: CGPoint(x:x,y:y+24*sy))
        }
        return p
    }
}
private struct PairingSecretEditor: UIViewRepresentable {
    @Binding var text: String
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(); view.delegate = context.coordinator; view.isSecureTextEntry = true; view.backgroundColor = .clear
        view.font = PFont.uiBody; view.autocorrectionType = .no; view.autocapitalizationType = .none; view.accessibilityLabel = "粘贴配对码"
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) { context.coordinator.owner = self; if view.text != text { view.text = text } }
    final class Coordinator: NSObject, UITextViewDelegate {
        var owner: PairingSecretEditor
        init(_ owner: PairingSecretEditor) { self.owner = owner }
        func textViewDidChange(_ view: UITextView) { owner.text = String(view.text.prefix(65_536)) }
    }
}

struct SSHPairingView: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var port = "22"
    @State private var username = ""
    @State private var key = false
    @State private var password = ""
    @State private var pem = ""
    @State private var passphrase = ""
    @State private var fingerprint: String?
    @State private var fingerprintConfirmed = false
    @State private var architecture: String?
    @State private var folder: URL?
    @State private var importing = false
    @State private var stage = ""
    var body: some View {
        PocketForm {
            PSection("主机") {
                TextField("主机地址", text: $host).textInputAutocapitalization(.never).autocorrectionDisabled().pocketTextField()
                TextField("端口", text: $port).keyboardType(.numberPad).pocketTextField()
                TextField("用户名", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled().pocketTextField()
            }
            if let fingerprint {
                PSection("主机指纹") { VStack(alignment: .leading, spacing: 12) { Text(fingerprint).font(.system(.footnote, design: .monospaced)).textSelection(.enabled); Toggle("已与主机上的指纹核对", isOn: $fingerprintConfirmed) }.padding() }
            } else {
                Button("读取主机指纹") { model.run("ssh-probe") {
                    guard let port = UInt16(port), port > 0, !host.isEmpty else { throw PocketError.unavailable("请填写主机和端口。") }
                    let captured = host
                    fingerprint = try await Task.detached { try probeSshHost(host: captured, port: port) }.value
                } }.buttonStyle(PocketButtonStyle()).disabled(model.busy.contains("ssh-probe"))
            }
            PSection("身份验证") {
                Toggle("使用私钥", isOn: $key)
                if key {
                    TextEditor(text: $pem).font(.system(.footnote, design: .monospaced)).frame(height: 140).padding().privacySensitive().accessibilityLabel("PEM 私钥")
                    SecureField("私钥口令（可选）", text: $passphrase).pocketTextField()
                } else { SecureField("密码", text: $password).pocketTextField() }
            }
            if let architecture { Text("主机架构 · \(architecture)").font(PFont.bodySmall).foregroundStyle(PColor.muted) }
            if !stage.isEmpty { HStack { QuietWorking(); Text(stage).font(PFont.bodySmall) } }
            Button("准备并连接") { prepare() }.buttonStyle(PocketButtonStyle(primary: true)).disabled(!fingerprintConfirmed || username.isEmpty || (key ? pem.isEmpty : password.isEmpty) || model.busy.contains("ssh-prepare"))
            Button(folder == nil ? "选择其他已签名运行包" : "已选择：\(folder!.lastPathComponent)") { importing = true }.font(PFont.bodySmall)
        }.pocketNavigation(title: "Linux SSH")
            .onChange(of: host) { _, _ in fingerprint = nil; fingerprintConfirmed = false }
            .onChange(of: port) { _, _ in fingerprint = nil; fingerprintConfirmed = false }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in do { folder = try result.get() } catch { model.error = PocketModel.friendly(error) } }
    }
    private func prepare() {
        model.run("ssh-prepare") {
            guard let port = UInt16(port), let fingerprint, fingerprintConfirmed else { return }
            let authentication: JSON = key ? ["kind": "private_key", "pem": .string(pem), "passphrase": .string(passphrase)] : ["kind": "password", "value": .string(password)]
            let target: JSON = ["version": 1, "host": .string(host), "port": .integer(Int64(port)), "username": .string(username), "hostKey": .string(fingerprint), "authentication": authentication, "backendPort": 18443]
            let encoded = try target.encoded()
            stage = "正在读取主机环境"; defer { stage = "" }
            let inspection = try await Task.detached { try inspectSshHost(targetJson: encoded) }.value
            let info = try JSON(text: inspection); let arch = info["architecture"].string
            guard ["aarch64", "x86_64"].contains(arch) else { throw PocketError.unavailable("这台主机的架构暂不支持。") }
            architecture = arch
            guard let bundle = folder ?? Bundle.main.url(forResource: arch, withExtension: nil, subdirectory: "LinuxRuntimes") else {
                throw PocketError.unavailable("此构建未包含 Linux 运行包，请选择 Pocket 发布的已签名文件夹。")
            }
            let scope = bundle.startAccessingSecurityScopedResource(); defer { if scope { bundle.stopAccessingSecurityScopedResource() } }
            stage = "正在验证运行包并准备主机"
            let directory = bundle.path
            let qr = try await Task.detached { try prepareSshHost(targetJson: encoded, bundleDirectory: directory) }.value
            stage = "正在完成加密配对"
            let connectedTarget = try Admission.sshTarget(target, pairing: JSON(text: qr))
            try await model.pair(text: qr, ssh: connectedTarget)
            password = ""; pem = ""; passphrase = ""; dismiss()
        }
    }
}

struct QRScanner: UIViewControllerRepresentable {
    var active = true
    var torch = false
    var generation = 0
    var failure: (String) -> Void = { _ in }
    let found: (String) -> Void
    func makeUIViewController(context: Context) -> QRController { QRController(found: found, failure: failure) }
    func updateUIViewController(_ controller: QRController, context: Context) { controller.update(active: active, torch: torch, generation: generation) }
}
final class QRController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let session = AVCaptureSession()
    private let captureQueue = DispatchQueue(label: "pocket.camera")
    private let found: (String) -> Void
    private var layer: AVCaptureVideoPreviewLayer?
    private var delivered = false
    private var generation = 0
    private var wantedActive = false
    private var camera: AVCaptureDevice?
    private let failure: (String) -> Void
    init(found: @escaping (String) -> Void, failure: @escaping (String) -> Void) { self.found = found; self.failure = failure; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("Programmatic controller") }
    override func viewDidLoad() {
        super.viewDidLoad(); view.backgroundColor = .black
        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized { configure() }
    }

    private func configure() {
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { failure("相机暂不可用，请选择相册或手动粘贴"); return }
        camera = device
        session.addInput(input); let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }; session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main); output.metadataObjectTypes = [.qr]
        let preview = AVCaptureVideoPreviewLayer(session: session); preview.videoGravity = .resizeAspectFill; preview.frame = view.bounds; view.layer.addSublayer(preview); layer = preview
        if wantedActive { captureQueue.async { [session] in session.startRunning() } }
    }
    func update(active: Bool, torch: Bool, generation: Int) {
        if generation != self.generation { self.generation = generation; delivered = false }
        wantedActive = active
        let camera = camera
        captureQueue.async { [session] in
            if active && !session.isRunning && !session.inputs.isEmpty { session.startRunning() }
            else if !active && session.isRunning { session.stopRunning() }
            if let camera, camera.hasTorch { do { try camera.lockForConfiguration(); camera.torchMode = active && torch ? .on : .off; camera.unlockForConfiguration() } catch {} }
        }
    }
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); layer?.frame = view.bounds }
    override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); captureQueue.async { [session] in session.stopRunning() } }
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !delivered, let value = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        delivered = true; UIImpactFeedbackGenerator(style: .light).impactOccurred(); found(value)
    }
}
