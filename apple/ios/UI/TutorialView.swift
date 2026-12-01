import SwiftUI

struct TutorialView: View {
    @Environment(\.dismiss) private var dismiss
    private var motion = PocketMotionPolicy()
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
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            PocketTourScene(chapter: index, active: page == index)
                                .aspectRatio(1.4, contentMode: .fit).accessibilityHidden(true)
                            Text(chapter.1).font(.largeTitle.weight(.semibold)).accessibilityAddTraits(.isHeader)
                            Text(chapter.2).font(.title3).foregroundStyle(PColor.muted).lineSpacing(6)
                        }.padding(28)
                    }.tag(index)
                }
            }.tabViewStyle(.page(indexDisplayMode: .never))
            HStack(spacing: 0) {
                ForEach(chapters.indices, id: \.self) { index in
                    Button { withAnimation(motion.animation(PocketMotion.follow)) { page = index } } label: {
                        Capsule().fill(page == index ? PColor.accent : PColor.line).frame(width: page == index ? 18 : 6, height: 6).frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("第 \(index + 1) 页，\(chapters[index].1)").accessibilityValue(page == index ? "当前页" : "")
                }
            }
            Button(page == chapters.count - 1 ? "开始使用" : "继续") { if page == chapters.count - 1 { dismiss() } else { withAnimation(motion.animation(PocketMotion.page)) { page += 1 } } }.buttonStyle(PocketButtonStyle(primary: true)).padding(.bottom, 24)
        }.pocketScreen()
    }
}

/// The same small, drawn scenes as the phone kit: actions form a finished
/// picture and hold it. Motion-off uses that finished picture, never frame zero.
private struct PocketTourScene: View {
    let chapter: Int
    let active: Bool
    private var motion = PocketMotionPolicy()
    init(chapter: Int, active: Bool) { self.chapter = chapter; self.active = active }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active || !motion.allowed)) { timeline in
            let t = active && motion.allowed ? timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 7) / 7 : 1
            Canvas { context, size in
                var drawing = context
                drawing.scaleBy(x: size.width / 280, y: size.height / 200)
                scene(&drawing, t: t)
            }
        }.background(PColor.sunken, in: RoundedRectangle(cornerRadius: 24))
    }
    private func kept(_ t: Double, _ start: Double) -> Double { let p = min(1, max(0, (t - start) / 0.14)); return p * p * (3 - 2 * p) }
    private func card(_ c: inout GraphicsContext, _ rect: CGRect, accent: Bool = false) {
        let path = Path(roundedRect: rect, cornerRadius: 12)
        c.fill(path, with: .color(accent ? PColor.accentSoft : PColor.surface))
        c.stroke(path, with: .color(PColor.line), lineWidth: 0.7)
    }
    private func text(_ c: inout GraphicsContext, _ text: String, _ x: Double, _ y: Double, size: Double = 12, muted: Bool = false) {
        c.draw(Text(text).font(.system(size: size, weight: .medium)).foregroundColor(muted ? PColor.muted : PColor.ink), at: CGPoint(x: x, y: y), anchor: .topLeading)
    }
    private func icon(_ c: inout GraphicsContext, _ name: String, _ x: Double, _ y: Double, size: Double = 20) {
        let image = c.resolve(Image(pocket: name))
        let rect = CGRect(x: x, y: y, width: size, height: size)
        c.drawLayer { layer in
            layer.draw(image, in: rect)
            layer.blendMode = .sourceIn
            layer.fill(Path(rect), with: .color(PColor.accent))
        }
    }
    private func line(_ c: inout GraphicsContext, _ x: Double, _ y: Double, _ width: Double, accent: Bool = false) {
        c.fill(Path(roundedRect: CGRect(x: x, y: y, width: max(0.1, width), height: 4), cornerRadius: 2), with: .color(accent ? PColor.accent : PColor.line))
    }
    private func scene(_ c: inout GraphicsContext, t: Double) {
        switch chapter {
        case 0:
            card(&c, CGRect(x: 18, y: 45, width: 150, height: 104))
            icon(&c, "terminal", 34, 62); text(&c, "Pocket", 61, 64)
            for row in 0..<3 { line(&c, 35, Double(97 + row * 12), Double(90 - row * 17)) }
            line(&c, 74, 163, 36)
            var phone = c; phone.opacity = kept(t, 0.15)
            card(&phone, CGRect(x: 194, y: 30, width: 66, height: 140), accent: true)
            icon(&phone, "qrcode.viewfinder", 212, 65, size: 30)
            var linked = c; linked.opacity = kept(t, 0.45)
            icon(&linked, "link", 171, 95, size: 20); icon(&linked, "checkmark.circle", 217, 126)
        case 1:
            card(&c, CGRect(x: 20, y: 22, width: 240, height: 156))
            text(&c, "继续昨天的工作", 36, 38, size: 14)
            card(&c, CGRect(x: 94, y: 67, width: 150, height: 30), accent: true)
            text(&c, "接着整理这份报告", 106, 75)
            var reply = c; reply.opacity = kept(t, 0.2)
            icon(&reply, "wrench", 36, 113, size: 16); text(&reply, "读取项目文件", 59, 114, muted: true)
            line(&reply, 36, 147, 190 * kept(t, 0.35), accent: true)
            line(&reply, 36, 159, 145 * kept(t, 0.5))
        case 2:
            card(&c, CGRect(x: 18, y: 35, width: 244, height: 130))
            text(&c, "这次先把计划想清楚", 34, 53, size: 14)
            card(&c, CGRect(x: 32, y: 88, width: 104, height: 30), accent: true)
            icon(&c, "slider.horizontal.3", 41, 95, size: 16); text(&c, "Plan", 65, 97)
            text(&c, "深入思考", 157, 97, muted: true)
            var queue = c; queue.opacity = kept(t, 0.35)
            icon(&queue, "list.bullet", 34, 134, size: 16); text(&queue, "下一条已加入队列", 58, 136, muted: true)
        case 3:
            card(&c, CGRect(x: 28, y: 30, width: 224, height: 140))
            icon(&c, "checkmark.shield", 44, 46); text(&c, "需要你的允许", 74, 48, size: 14)
            text(&c, "运行项目的测试", 44, 88, muted: true)
            var choice = c; choice.opacity = kept(t, 0.3)
            card(&choice, CGRect(x: 148, y: 122, width: 86, height: 32), accent: true)
            text(&choice, "允许一次", 165, 131); text(&choice, "暂不允许", 48, 131, muted: true)
        case 4:
            card(&c, CGRect(x: 22, y: 24, width: 236, height: 152))
            icon(&c, "bubble.left", 38, 40); text(&c, "你的助理", 67, 42, size: 14)
            let titles = ["整理项目进展", "周五提醒我检查", "已经整理好的成果"]
            for row in 0..<3 {
                var item = c; item.opacity = kept(t, Double(row) * 0.15 + 0.1)
                icon(&item, ["checklist", "bell", "doc"][row], 40, Double(79 + row * 28), size: 16)
                text(&item, titles[row], 65, Double(80 + row * 28), muted: row > 0)
            }
        case 5:
            card(&c, CGRect(x: 26, y: 22, width: 228, height: 156))
            icon(&c, "lightbulb", 42, 39); text(&c, "一个新想法", 69, 41, size: 14)
            text(&c, "把它分成能动手的两步", 42, 77, muted: true)
            var tasks = c; tasks.opacity = kept(t, 0.2)
            icon(&tasks, t > 0.5 ? "checkmark.circle" : "circle", 42, 110, size: 17)
            text(&tasks, "记下最重要的事", 68, 112)
            icon(&tasks, "circle", 42, 140, size: 17); text(&tasks, "交给助理接着做", 68, 142)
        default:
            card(&c, CGRect(x: 20, y: 30, width: 150, height: 124), accent: true)
            icon(&c, "lightbulb", 35, 45); text(&c, "记一条灵感", 62, 48)
            for row in 0..<3 { line(&c, 37, Double(87 + row * 16), Double(96 - row * 10)) }
            var actions = c; actions.opacity = kept(t, 0.25)
            card(&actions, CGRect(x: 190, y: 39, width: 68, height: 49)); icon(&actions, "plus", 214, 53)
            card(&actions, CGRect(x: 190, y: 102, width: 68, height: 49)); icon(&actions, "square.and.arrow.up", 214, 116)
            text(&c, "主屏幕 · 控制中心 · 分享", 42, 172, muted: true)
        }
    }
}
