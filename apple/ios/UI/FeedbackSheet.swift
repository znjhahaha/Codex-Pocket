import SwiftUI
import PocketCore
import UIKit

/// What a problem report says about where it came from, shown before it is copied or sent. Port of Android `FeedbackSheet.kt`.
struct FeedbackSheet: View {
    let report: String
    let onOpen: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("提交时会带上下面这些信息。里面只有版本和连接状态，没有电脑名、路径或对话内容。")
                    .pocketText(PType.bodySmall).foregroundStyle(PColor.inkMuted)
                Text(report).pocketText(PType.labelSmall).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(PColor.sunken, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("feedback-report")
                HStack(spacing: 10) {
                    Button { UIPasteboard.general.string = report; copied = true } label: {
                        Text(copied ? "已复制" : "复制信息").frame(maxWidth: .infinity)
                    }.buttonStyle(PocketButtonStyle(kind: .secondary)).accessibilityIdentifier("feedback-copy")
                    Button { onOpen(report); dismiss() } label: {
                        Text("去 GitHub 提交").frame(maxWidth: .infinity)
                    }.buttonStyle(PocketButtonStyle(kind: .primary)).accessibilityIdentifier("feedback-open")
                }
            }.padding(16)
        }
    }
}

/// The report's device facts, read from this phone.
@MainActor enum FeedbackSource {
    static func device() -> String {
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return machine.isEmpty ? UIDevice.current.model : "\(UIDevice.current.model) (\(machine))"
    }

    static func report(version: String, build: String, system: String, device: String, locale: String, paired: Bool, online: Bool, runtimes: [Runtime]) -> String {
        FeedbackReport.text(app: version, code: build, build: "development", system: system, device: device, locale: locale, paired: paired, online: online, runtimes: runtimes)
    }

    static func report(model: PocketModel) -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return report(version: version, build: build, system: UIDevice.current.systemVersion, device: device(),
                      locale: Locale.current.identifier(.bcp47), paired: model.computer != nil, online: model.online, runtimes: model.runtimes)
    }
}
