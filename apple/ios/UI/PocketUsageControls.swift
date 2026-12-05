import SwiftUI

struct PocketUsageSegments: View {
    let labels: [String]
    @Binding var selection: Int
    var body: some View {
        PocketSlideRow(selection: $selection, count: labels.count, tint: PColor.surface, inset: 4) { index, active in
            Text(labels[index]).pocketText(PType.labelSmall).foregroundStyle(active ? PColor.ink : PColor.muted)
                .lineLimit(1).minimumScaleFactor(0.62)
        }.background(PColor.fill, in: Capsule())
    }
}

struct PocketUsageSparkline: View {
    let values: [Double?]
    var color: Color = PColor.accent
    var body: some View {
        Canvas { context, size in
            let actual = values.compactMap { $0 }
            guard let smallest = actual.min(), let largest = actual.max() else { return }
            var path = Path(), connected = false
            var last: CGPoint?
            for (index, value) in values.enumerated() {
                guard let value else { connected = false; continue }
                let point = CGPoint(x: 2 + CGFloat(index) / CGFloat(max(1, values.count - 1)) * max(0, size.width - 4),
                                    y: largest == smallest ? size.height / 2 : 2 + CGFloat(1 - (value - smallest) / (largest - smallest)) * max(0, size.height - 4))
                if connected { path.addLine(to: point) } else { path.move(to: point) }
                connected = true; last = point
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            if let last { context.fill(Path(ellipseIn: CGRect(x: last.x - 2, y: last.y - 2, width: 4, height: 4)), with: .color(color)) }
        }.frame(width: 44, height: 20).accessibilityHidden(true)
    }
}

extension View {
    func pocketUsageCard() -> some View { background(PColor.surface, in: RoundedRectangle(cornerRadius: PRadii.card)) }
}
