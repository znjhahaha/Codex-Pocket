import SwiftUI

/// AssistantControls.kt: 16-point sides, 8-point top, 28-point bottom, 12 between cards.
struct AssistantPage<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) { content }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 28)
                .frame(maxWidth: 760).frame(maxWidth: .infinity)
        }.scrollDismissesKeyboard(.interactively).pocketScreen()
    }
}

/// The platform still handles selection and keyboard access; the closed row is Pocket's.
struct AssistantChoice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]
    var icon: String? = nil
    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.0) { value, label in Text(label).tag(value) }
            }
        } label: {
            PRow(title: title, subtitle: options.first { $0.0 == selection }?.1, icon: icon)
        }
    }
}

struct AssistantSearchField: View {
    @Binding var text: String
    var body: some View {
        HStack(spacing: 10) {
            Image(pocket: "magnifyingglass").resizable().scaledToFit().frame(width: 18, height: 18).foregroundStyle(PColor.muted)
            TextField("查找工作对话", text: $text).textFieldStyle(PocketTextFieldStyle(bare: true))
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
