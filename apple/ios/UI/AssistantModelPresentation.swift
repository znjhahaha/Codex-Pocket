import SwiftUI
import UIKit
import PocketCore

enum AssistantModelPresentation {
    static func selected(_ models: [JSON], requested: String?) -> JSON? {
        let matches = models.filter { requested == nil ? $0["isDefault"].bool : AssistantModels.name($0) == requested }
        return matches.count == 1 ? matches[0] : nil
    }
    static func efforts(_ model: JSON?) -> [String] {
        model.map(AssistantModels.effortChoices) ?? []
    }
    static func effortLabel(_ value: String?) -> String {
        guard let value else { return "继承强度" }
        return ["none": "无", "minimal": "最低", "low": "低", "medium": "中", "high": "高", "xhigh": "很高", "max": "最高",
                persistentEffort: "持续", "ultra": "超高"][value] ?? value
    }
    /// PocketModelMenu.kt modelMenuBounds, measured in the usable viewport.
    static func bounds(viewport: CGRect, anchor: CGRect, width: CGFloat = 320) -> CGRect {
        let width = min(width, max(0, viewport.width))
        let bottom = max(viewport.minY, min(viewport.maxY, anchor.minY - 8))
        let height = max(0, min(viewport.height * 0.55, bottom - viewport.minY))
        let right = min(viewport.maxX, max(viewport.minX + width, anchor.maxX))
        return CGRect(x: right - width, y: bottom - height, width: width, height: height)
    }
    static func effortIndex(x: CGFloat, width: CGFloat, count: Int) -> Int {
        guard count > 1, width > 34 else { return 0 }
        return Int((min(1, max(0, (x - 17) / (width - 34))) * CGFloat(count - 1)).rounded())
    }
}

/// EffortTrack.kt: the 32-point track lives in a 48-point touch region.
struct AssistantEffortTrack: View {
    let choices: [String]
    let selected: String?
    let choose: (String) -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var gestureIndex: Int?
    private var motion = PocketMotionPolicy()
    init(choices: [String], selected: String?, choose: @escaping (String) -> Void) {
        self.choices = choices; self.selected = selected; self.choose = choose
    }
    private var index: Int? { selected.flatMap { choices.firstIndex(of: $0) } }
    private var persistent: Bool { index != nil && selected == persistentEffort }
    private var accent: Color { persistent ? PColor.persistentGlow : PColor.adaptive(0x4F8EF7, 0x6AA2F8) }
    var body: some View {
        GeometryReader { geometry in
            let fraction = index.map { choices.count < 2 ? CGFloat(0) : CGFloat($0) / CGFloat(choices.count - 1) } ?? 0
            let x = 17 + max(0, geometry.size.width - 34) * fraction
            ZStack(alignment: .leading) {
                Capsule().fill(PColor.fillStrongest).frame(height: 32)
                if index != nil { Capsule().fill(accent.opacity(enabled ? 1 : 0.4)).frame(width: min(geometry.size.width, x + 17), height: 32) }
                ForEach(choices.indices, id: \.self) { i in
                    let dotX = choices.count == 1 ? geometry.size.width / 2 : 17 + (geometry.size.width - 34) * CGFloat(i) / CGFloat(choices.count - 1)
                    Circle().fill(index != nil && i <= index! ? Color.white.opacity(0.4) : PColor.muted.opacity(0.3)).frame(width: 5, height: 5).offset(x: dotX - 2.5)
                }
                if index != nil {
                    Circle().fill(.black.opacity(0.09)).frame(width: 36, height: 36).offset(x: x - 18, y: 1)
                    Circle().fill(.white).frame(width: 33, height: 33).offset(x: x - 16.5)
                }
            }.frame(height: 48).contentShape(Rectangle())
                .animation(motion.animation(PocketMotion.press), value: fraction)
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    guard enabled, !choices.isEmpty else { return }
                    let next = AssistantModelPresentation.effortIndex(x: value.location.x, width: geometry.size.width, count: choices.count)
                    if gestureIndex != next { gestureIndex = next; choose(choices[next]) }
                }.onEnded { _ in gestureIndex = nil })
        }.frame(height: 48).accessibilityElement().accessibilityLabel("思考强度")
            .accessibilityValue(AssistantModelPresentation.effortLabel(selected))
            .accessibilityAdjustableAction { direction in
                guard enabled, !choices.isEmpty else { return }
                let current = index ?? 0
                choose(choices[min(choices.count - 1, max(0, current + (direction == .increment ? 1 : -1)))])
            }.accessibilityIdentifier("effort-track")
    }
}

/// A native button supplies the actual window-space anchor while the Pocket label
/// and panel keep Android geometry. No native popover chrome is introduced.
struct AssistantModelAnchor: UIViewRepresentable {
    var open: (CGRect) -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.addAction(UIAction { [weak button, weak coordinator = context.coordinator] _ in
            if let button, let window = button.window { coordinator?.open(button.convert(button.bounds, to: window)) }
        }, for: .touchUpInside)
        button.accessibilityLabel = "选择模型"; button.accessibilityIdentifier = "assistant-model-open"
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) { context.coordinator.open = open; button.isEnabled = context.environment.isEnabled }
    final class Coordinator { var open: (CGRect) -> Void = { _ in } }
}
