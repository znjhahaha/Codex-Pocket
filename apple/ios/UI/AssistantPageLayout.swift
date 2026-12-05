import SwiftUI

/// AssistantControls.kt: 16-point sides, 8-point top, 28-point bottom, 12 between cards.
struct AssistantPage<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) { content }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 28)
                .frame(maxWidth: 760).frame(maxWidth: .infinity).pocketSheetContent()
        }.scrollDismissesKeyboard(.interactively).pocketScreen()
    }
}

/// AssistantControls.kt opens choices in place inside the 18-point field.
struct AssistantChoice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]
    var icon: String? = nil
    @Environment(\.isEnabled) private var enabled
    @State private var expanded = false
    private var motion = PocketMotionPolicy()
    init(title: String, selection: Binding<Value>, options: [(Value, String)], icon: String? = nil) {
        self.title = title; _selection = selection; self.options = options; self.icon = icon
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).pocketText(PType.labelSmall).foregroundStyle(PColor.muted).padding(.horizontal, 4)
            VStack(spacing: 0) {
                Button { withAnimation(motion.animation(PocketMotion.unfold)) { expanded.toggle() } } label: {
                    HStack(spacing: 10) {
                        Text(options.first { $0.0 == selection }?.1 ?? "").pocketText(PType.body)
                            .foregroundStyle(enabled ? PColor.ink : PColor.muted).lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        PocketGlyph(icon: "ExpandMore", size: 18).rotationEffect(.degrees(expanded && enabled ? 180 : 0)).foregroundStyle(PColor.faint)
                    }.padding(.horizontal, 15).padding(.vertical, 10).frame(minHeight: 54)
                }.buttonStyle(PocketRowButtonStyle()).accessibilityValue(expanded ? "已展开" : "已收起")
                if expanded && enabled {
                    Rectangle().fill(PColor.line.opacity(0.5)).frame(height: 1)
                    VStack(spacing: 0) {
                        ForEach(options, id: \.0) { value, label in
                            Button {
                                withAnimation(motion.animation(PocketMotion.unfold)) { expanded = false; selection = value }
                            } label: {
                                HStack(spacing: 12) {
                                    Text(label).pocketText(PType.body).frame(maxWidth: .infinity, alignment: .leading)
                                    if selection == value { PocketGlyph(icon: "Check", size: 18).foregroundStyle(PColor.accent) }
                                }.padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 48)
                                    .background(selection == value ? PColor.accentSoft : .clear, in: RoundedRectangle(cornerRadius: PRadii.control))
                            }.buttonStyle(PocketRowButtonStyle()).accessibilityAddTraits(selection == value ? [.isSelected] : [])
                        }
                    }.padding(4).transition(.opacity)
                }
            }.background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.field))
                .overlay(RoundedRectangle(cornerRadius: PRadii.field).strokeBorder(PColor.line.opacity(0.5), lineWidth: 1).allowsHitTesting(false))
                .clipShape(RoundedRectangle(cornerRadius: PRadii.field))
        }.padding(.vertical, 4)
    }
}

/// Reading cards have no PSection row inset. Their contents own their padding.
struct AssistantReadingCard<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PColor.surface, in: RoundedRectangle(cornerRadius: PRadii.card))
            .overlay(RoundedRectangle(cornerRadius: PRadii.card).strokeBorder(PColor.line.opacity(scheme == .dark ? 0.5 : 0.7), lineWidth: 1).allowsHitTesting(false))
    }
}

struct AssistantPageNote: View {
    let text: String
    var body: some View {
        Text(text).pocketText(PType.body).foregroundStyle(PColor.muted)
            .padding(.horizontal, 4).padding(.vertical, 8)
    }
}

struct AssistantLabeledField<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).pocketText(PType.labelSmall).foregroundStyle(PColor.muted).padding(.horizontal, 4)
            content
        }
    }
}

/// AssistantInputDock uses PIconButton within the composer's glass surface.
struct AssistantDockIconControl: View {
    let icon: String
    let label: String
    var expanded: Bool? = nil
    let action: () -> Void
    @State private var taps = 0
    private var motion = PocketMotionPolicy()
    init(icon: String, label: String, expanded: Bool? = nil, action: @escaping () -> Void) {
        self.icon = icon; self.label = label; self.expanded = expanded; self.action = action
    }
    var body: some View {
        Button { taps += 1; action() } label: {
            Group {
                if let expanded { PocketToggleGlyph(name: "PlusClose", progress: expanded ? 1 : 0) }
                else { PocketGlyph(icon: icon, trigger: taps) }
            }.frame(width: 48, height: 48).accessibilityHidden(true)
        }.buttonStyle(AssistantDockButtonStyle(pressedScale: 0.92, highlight: true))
            .accessibilityLabel(label).animation(motion.animation(PocketMotion.state), value: expanded)
    }
}

private struct AssistantDockButtonStyle: ButtonStyle {
    let pressedScale: CGFloat
    let highlight: Bool
    @Environment(\.isEnabled) private var enabled
    private var motion = PocketMotionPolicy()
    init(pressedScale: CGFloat, highlight: Bool) { self.pressedScale = pressedScale; self.highlight = highlight }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(enabled ? PColor.ink : PColor.muted.opacity(0.6))
            .background(Circle().fill(PColor.ink.opacity(highlight && enabled && configuration.isPressed ? 0.08 : 0)))
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed && motion.allowed ? pressedScale : 1)
            .animation(motion.animation(configuration.isPressed ? PocketMotion.press : PocketMotion.release), value: configuration.isPressed)
    }
}

/// AssistantInputDock.kt: 38-point solid circle inside a 48-point tap target.
struct AssistantSendControl: View {
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var taps = 0
    var body: some View {
        Button { taps += 1; action() } label: {
            PocketGlyph(icon: "ArrowUpward", size: 18, trigger: taps)
                .foregroundStyle(enabled ? PColor.onSolid : PColor.faint)
                .frame(width: 38, height: 38).background(enabled ? PColor.solid : PColor.fillStrong, in: Circle())
                .frame(width: 48, height: 48).contentShape(Circle())
        }.buttonStyle(AssistantDockButtonStyle(pressedScale: 0.9, highlight: false)).accessibilityLabel("发送给助理")
    }
}

enum AssistantPresentation {
    static func greeting(hour: Int) -> String {
        switch hour {
        case 5...10: "早上好"
        case 11...12: "中午好"
        case 13...17: "下午好"
        case 18...22: "晚上好"
        default: "夜深了"
        }
    }

    static func noteQuery(_ draft: String) -> Range<String.Index>? {
        guard let range = draft.range(of: #"(?:^|\s)#([^\s#\[\]]{0,24})$"#, options: .regularExpression),
              let mark = draft[range].lastIndex(of: "#") else { return nil }
        return mark..<draft.endIndex
    }
}

struct AssistantSearchField: View {
    @Binding var text: String
    var body: some View {
        HStack(spacing: 10) {
            PocketGlyph(icon: "Search", size: 18).foregroundStyle(PColor.muted)
            TextField("查找工作对话", text: $text).pocketTextField(bare: true)
                .accessibilityIdentifier("assistant-tasks-search")
        }.padding(15).background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.field))
            .overlay { RoundedRectangle(cornerRadius: PRadii.field).strokeBorder(PColor.line.opacity(0.5), lineWidth: 1) }
    }
}

/// Wrapping starter pills retain their intrinsic width, as in Android's FlowRow.
struct AssistantStarterLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width ?? 320, subviews: subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrangement(width: bounds.width, subviews: subviews)
        for (index, point) in layout.points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                                 anchor: .topLeading, proposal: ProposedViewSize(width: min(bounds.width, subviews[index].sizeThatFits(.unspecified).width), height: nil))
        }
    }
    private func arrangement(width: CGFloat, subviews: Subviews) -> (size: CGSize, points: [CGPoint]) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: min(width, view.sizeThatFits(.unspecified).width), height: nil))
            if x > 0 && x + size.width > width { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y)); x += size.width + spacing; row = max(row, size.height)
        }
        return (CGSize(width: width, height: y + row), points)
    }
}
