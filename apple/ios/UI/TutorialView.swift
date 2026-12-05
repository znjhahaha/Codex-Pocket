import SwiftUI

struct TutorialView: View {
    @Environment(\.dismiss) private var dismiss
    private var motion = PocketMotionPolicy()
    @State private var page = 0
    @State private var visited = Set<Int>()
    private let chapters = PocketTourChapter.allCases
    private var last: Bool { page == chapters.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                PocketMark(size: 30)
                Text("使用教程").font(PFont.titleSmall).frame(maxWidth: .infinity, alignment: .leading)
                Button("跳过") { dismiss() }.font(PFont.label).frame(minWidth: 48, minHeight: 48)
                    .opacity(last ? 0 : 1).disabled(last).accessibilityIdentifier("tutorial-skip")
            }.padding(.leading, 22).padding(.trailing, 10).padding(.top, 6)
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                        GeometryReader { geometry in
                            let offset = geometry.frame(in: .named("tutorial-pages")).minX / max(1, geometry.size.width)
                            TutorialChapterPage(chapter: chapter, index: index, count: chapters.count, active: page == index,
                                                offset: offset, entered: Binding(get: { visited.contains(index) }, set: { if $0 { visited.insert(index) } }))
                        }.containerRelativeFrame(.horizontal).id(index)
                    }
                }.scrollTargetLayout()
            }.scrollTargetBehavior(.paging).scrollIndicators(.hidden)
                .scrollPosition(id: Binding<Int?>(get: { page }, set: { if let value = $0 { page = value } }))
                .coordinateSpace(name: "tutorial-pages").accessibilityIdentifier("tutorial-pager")
            VStack(spacing: 16) {
                HStack(spacing: 6) {
                    ForEach(chapters.indices, id: \.self) { index in
                        Capsule().fill(index == page ? PColor.ink : PColor.fillStrongest)
                            .frame(width: index == page ? 18 : 6, height: 6)
                    }
                }.animation(motion.animation(PocketMotion.follow), value: page)
                    .accessibilityElement(children: .ignore).accessibilityLabel("第 \(page + 1) 页，共 \(chapters.count) 页")
                HStack(spacing: 10) {
                    PocketIconButton(icon: "arrow.left", label: "上一步") { move(-1) }
                        .frame(width: 52, height: 52).background(PColor.fill, in: Circle())
                        .opacity(page == 0 ? 0 : 1).disabled(page == 0).accessibilityIdentifier("tutorial-back")
                    Button { if last { dismiss() } else { move(1) } } label: {
                        Text(last ? "开始使用" : "下一步").frame(maxWidth: .infinity)
                    }.buttonStyle(PocketButtonStyle(primary: true)).accessibilityIdentifier("tutorial-next")
                }.frame(maxWidth: 520)
            }.padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 14)
        }.pocketScreen().toolbar(.hidden, for: .navigationBar)
    }
    private func move(_ step: Int) { withAnimation(motion.animation(PocketMotion.page)) { page += step } }
}

private struct TutorialChapterPage: View {
    let chapter: PocketTourChapter
    let index: Int
    let count: Int
    let active: Bool
    private var motion = PocketMotionPolicy()
    let offset: CGFloat
    @Binding var entered: Bool
    @State private var arrivals = 0
    init(chapter: PocketTourChapter, index: Int, count: Int, active: Bool, offset: CGFloat, entered: Binding<Bool>) {
        self.chapter = chapter
        self.index = index
        self.count = count
        self.active = active; self.offset = offset; _entered = entered
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PocketTourScene(chapter: chapter, active: active)
                    .padding(6).frame(maxWidth: 440).background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.sheet))
                    .frame(maxWidth: .infinity).accessibilityHidden(true)
                    .visualEffect { content, geometry in
                        content.offset(x: offset * geometry.size.width * 0.16).scaleEffect(1 - 0.07 * abs(offset)).opacity(max(0, 1 - 0.6 * abs(offset)))
                    }
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(index + 1) / \(count)  ·  \(chapter.content.kicker)").font(PFont.labelSmall).foregroundStyle(PColor.accent)
                    Text(chapter.content.title).pocketText(PType.headline).accessibilityAddTraits(.isHeader).accessibilityIdentifier("tutorial-title")
                    Text(chapter.content.body).pocketText(PType.body).foregroundStyle(PColor.muted)
                    VStack(spacing: 12) {
                        ForEach(Array(chapter.content.points.enumerated()), id: \.offset) { _, point in
                            HStack(spacing: 12) {
                                PocketGlyph(icon: point.0, size: 18, trigger: arrivals)
                                    .frame(width: 36, height: 36).background(PColor.fill, in: Circle())
                                Text(point.1).pocketText(PType.titleSmall).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }.padding(.top, 8)
                }.padding(.top, 26).opacity(entered || !motion.allowed ? 1 : 0)
                    .offset(y: entered || !motion.allowed ? 0 : 12)
                    .visualEffect { content, geometry in content.offset(x: -offset * geometry.size.width * 0.1).opacity(max(0, 1 - 1.5 * abs(offset))) }
            }.padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 8)
        }.onChange(of: active, initial: true) { _, visible in
            if visible { arrivals += 1 }; if visible && !entered { withAnimation(motion.animation(PocketMotion.entrance)) { entered = true } }
        }
    }
}
