import SwiftUI

struct TutorialView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var page = 0
    private let chapters: [(String, String, String)] = [
        ("iphone.and.arrow.forward", "把电脑带在身边", "扫描 Pocket 配对码，或连接 Linux SSH 主机。工作在电脑上继续，手机随时接上。"),
        ("bubble.left.and.bubble.right", "接着原来的对话", "查看历史与实时进展。展开工具步骤，看代码、图片和改动；返回手势让你轻松回到列表。"),
        ("slider.horizontal.3", "按你的节奏推进", "选择模型和思考强度，用 Plan 先做计划。忙的时候可以引导这一轮，或把下一条加入队列。"),
        ("checkmark.shield", "需要决定时，再找你", "允许操作、回答问题，或随时停止。未确认结果的消息会保留，不会悄悄重复发送。"),
        ("bubble.left.and.text.bubble.right", "把一件事交给助理", "任务、定时事项、成果和记忆都在助理名字里。电脑暂时离线，也可以先把消息写好。"),
        ("lightbulb", "让念头有个落脚处", "灵感可以装下文字、待办、图片、文件与录音。输入 # 引用灵感，把它交给助理时会连同内容一起送达。"),
        ("square.grid.2x2", "伸手就能记下来", "添加主屏幕小组件和控制中心按钮。从其他应用分享内容到灵感，再给待办安排提醒。")]
    var body: some View {
        VStack(spacing: 18) {
            HStack { PocketMark(size: 38); Spacer(); Button("关闭") { dismiss() }.font(.subheadline) }.padding(.horizontal, 24).padding(.top, 20)
            TabView(selection: $page) {
                ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                    VStack(alignment: .leading, spacing: 24) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 32).fill(PColor.accentSoft)
                            Image(systemName: chapter.0).font(.system(size: 76, weight: .ultraLight)).foregroundStyle(PColor.accent).symbolEffect(.bounce, options: .nonRepeating, value: reduce || contrast == .increased || ProcessInfo.processInfo.isLowPowerModeEnabled ? false : page == index)
                        }.frame(height: 220).accessibilityHidden(true)
                        Text(chapter.1).font(.largeTitle.weight(.semibold))
                        Text(chapter.2).font(.title3).foregroundStyle(PColor.muted).lineSpacing(6)
                        Spacer(minLength: 10)
                    }.padding(28).tag(index)
                }
            }.tabViewStyle(.page(indexDisplayMode: .always))
            Button(page == chapters.count - 1 ? "开始使用" : "继续") { if page == chapters.count - 1 { dismiss() } else { withAnimation(reduce ? nil : .snappy) { page += 1 } } }.buttonStyle(PocketButtonStyle(primary: true)).padding(.bottom, 24)
        }.pocketScreen()
    }
}
