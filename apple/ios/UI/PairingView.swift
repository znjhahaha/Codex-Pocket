import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import PocketCore
import PocketWire

struct PairingView: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var scanner = false
    var body: some View {
        PocketPage {
            PocketMark(size: 72).padding(.top, 12)
            Text("连接你的电脑").font(.largeTitle.weight(.semibold))
            Text("在电脑上的 Pocket 管理页打开配对码。账号和模型密钥留在电脑上。").foregroundStyle(PColor.muted)
            Button { scanner = true } label: { Label("扫描配对二维码", systemImage: "qrcode.viewfinder") }.buttonStyle(PocketButtonStyle(primary: true))
            PSection("也可以粘贴配对码") { TextEditor(text: $text).frame(minHeight: 130).font(.system(.footnote, design: .monospaced)).scrollContentBackground(.hidden).padding(10).textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive().accessibilityIdentifier("pairing-code") }
            Button(model.busy.contains("pair") ? "正在连接…" : "配对") { pair() }.buttonStyle(PocketButtonStyle(primary: true)).disabled(text.isEmpty || model.busy.contains("pair"))
            NavigationLink { SSHPairingView() } label: { PSection { PRow(title: "Linux SSH 主机", subtitle: "验证主机身份，远程准备 Pocket", icon: "terminal") } }
        }.navigationTitle("连接电脑").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .sheet(isPresented: $scanner) { QRScanner { code in scanner = false; text = code; pair() } }
    }
    private func pair() { model.run("pair") { try await model.pair(text: text); text = ""; dismiss() } }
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
        PocketPage {
            PSection("主机") {
                TextField("主机地址", text: $host).textInputAutocapitalization(.never).autocorrectionDisabled().padding()
                TextField("端口", text: $port).keyboardType(.numberPad).padding()
                TextField("用户名", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled().padding()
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
                Toggle("使用私钥", isOn: $key).padding()
                if key {
                    TextEditor(text: $pem).font(.system(.footnote, design: .monospaced)).frame(height: 140).padding().privacySensitive().accessibilityLabel("PEM 私钥")
                    SecureField("私钥口令（可选）", text: $passphrase).padding()
                } else { SecureField("密码", text: $password).padding() }
            }
            if let architecture { Text("主机架构 · \(architecture)").font(.footnote).foregroundStyle(PColor.muted) }
            if !stage.isEmpty { HStack { QuietWorking(); Text(stage).font(.subheadline) } }
            Button("准备并连接") { prepare() }.buttonStyle(PocketButtonStyle(primary: true)).disabled(!fingerprintConfirmed || username.isEmpty || (key ? pem.isEmpty : password.isEmpty) || model.busy.contains("ssh-prepare"))
            Button(folder == nil ? "选择其他已签名运行包" : "已选择：\(folder!.lastPathComponent)") { importing = true }.font(.footnote)
        }.navigationTitle("Linux SSH").navigationBarTitleDisplayMode(.inline)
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
    let found: (String) -> Void
    func makeUIViewController(context: Context) -> QRController { QRController(found: found) }
    func updateUIViewController(_ controller: QRController, context: Context) {}
}
final class QRController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let session = AVCaptureSession()
    private let captureQueue = DispatchQueue(label: "pocket.camera")
    private let found: (String) -> Void
    private var layer: AVCaptureVideoPreviewLayer?
    private var delivered = false
    init(found: @escaping (String) -> Void) { self.found = found; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("Programmatic controller") }
    override func viewDidLoad() {
        super.viewDidLoad(); view.backgroundColor = .black
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async { guard let self else { return }; if granted { self.configure() } else { let label = UILabel(); label.text = "请在系统设置中允许相机，或粘贴配对码。"; label.textColor = .white; label.numberOfLines = 0; label.frame = self.view.bounds.insetBy(dx: 30, dy: 80); self.view.addSubview(label) } }
        }
    }
    private func configure() {
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
        session.addInput(input); let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }; session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main); output.metadataObjectTypes = [.qr]
        let preview = AVCaptureVideoPreviewLayer(session: session); preview.videoGravity = .resizeAspectFill; preview.frame = view.bounds; view.layer.addSublayer(preview); layer = preview
        captureQueue.async { [session] in session.startRunning() }
    }
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); layer?.frame = view.bounds }
    override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); captureQueue.async { [session] in session.stopRunning() } }
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !delivered, let value = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        delivered = true; UIImpactFeedbackGenerator(style: .light).impactOccurred(); found(value)
    }
}
