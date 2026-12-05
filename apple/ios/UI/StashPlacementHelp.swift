import SwiftUI

/// The system steps follow Apple's iPhone User Guide; the names are supplied by
/// StashInboxWidget and PocketCaptureControl in PocketWidgets.swift.
/// https://support.apple.com/en-us/118610
/// https://support.apple.com/en-mide/guide/iphone/-iph59095ec58/ios
enum StashPlacementHelp {
    case homeScreen, controlCenter

    var title: String {
        switch self {
        case .homeScreen: return "把灵感放到桌面"
        case .controlCenter: return "添加到控制中心"
        }
    }
    var steps: [String] {
        switch self {
        case .homeScreen:
            return [
                "回到主屏幕，长按空白处，直到 App 图标开始抖动。",
                "点左上角“编辑”，再点“添加小组件”。",
                "搜索“Pocket”，选择“灵感收件箱”，选好尺寸后点“添加小组件”。",
                "把小组件放到合适位置，点“完成”。"
            ]
        case .controlCenter:
            return [
                "打开控制中心：从屏幕右上角向下滑；有主屏幕按钮的 iPhone 从底部向上滑。",
                "点左上角“+”，再点底部“添加控制”。",
                "在控制资源库找到 Pocket 的“记一条灵感”，轻点添加。",
                "从屏幕底部中间向上滑退出；有主屏幕按钮的 iPhone 按一下该按钮。"
            ]
        }
    }
    var identifier: String { self == .homeScreen ? "stash-home-screen-help" : "stash-control-center-help" }
}

extension View {
    /// Shared by Stash's welcome card and Settings > 把灵感放到桌面.
    func stashPlacementHelp(_ help: StashPlacementHelp, isPresented: Binding<Bool>) -> some View {
        pocketDialog(help.title, isPresented: isPresented, confirm: "知道了", dismissLabel: nil, onConfirm: {}) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(help.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1).").fixedSize()
                        Text(step).frame(maxWidth: .infinity, alignment: .leading)
                    }.pocketText(PType.body).foregroundStyle(PColor.muted)
                        .accessibilityElement(children: .combine)
                }
            }.accessibilityElement(children: .contain).accessibilityIdentifier(help.identifier)
        }
    }
}
