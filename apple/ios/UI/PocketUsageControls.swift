import SwiftUI
import PocketCore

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

struct PocketUsageRequestRow: View {
    let row: JSON
    let costAvailable: Bool
    let zone: String
    let open: () -> Void
    private var provider: String { row["provider_name"].optionalString ?? row["provider_id"].string }
    private var timestamp: String { String(PocketUsageReadings.time(row["created_at"], zone: zone).suffix(14)) }
    private var session: String {
        if let title = row["session_title"].optionalString { return title }
        if let id = row["session_id"].optionalString { return "会话 " + String(id.prefix(8)) + "…" + String(id.suffix(4)) }
        return "会话未记录"
    }
    private var facts: String {
        let tokens = row["tokens"].isNull ? "令牌未记录" : PocketUsageReadings.compact(row["tokens"]["total"]) + " token"
        guard costAvailable else { return tokens }
        return tokens + " · " + (row["cost_usd"].optionalString.map { "$" + $0 } ?? "费用未记录")
    }
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(row["model"].string).pocketText(PType.titleSmall).frame(maxWidth: .infinity, alignment: .leading)
                    if !row["status_code"].isNull {
                        Text(PocketUsageReadings.count(row["status_code"])).pocketText(PType.caption)
                            .foregroundStyle((200...299).contains(row["status_code"].int) ? PColor.positive : PColor.danger)
                    }
                }
                Text(provider + " · " + timestamp).pocketText(PType.caption).foregroundStyle(PColor.muted)
                Text(facts).pocketText(PType.caption).foregroundStyle(PColor.muted)
                Text(session).pocketText(PType.caption).foregroundStyle(PColor.muted)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 12)
        }.buttonStyle(PocketRowButtonStyle())
    }
}
