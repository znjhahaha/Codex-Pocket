import SwiftUI
import PocketCore

struct PocketUsageTrend: View {
    let buckets: [JSON]
    let costAvailable: Bool
    let zone: String
    let open: (JSON) -> Void
    @State private var metric = 0
    @State private var selected: Int?
    private var names: [String] {
        (costAvailable ? ["费用"] : []) + ["令牌", "调用"]
            + (buckets.contains { !$0["totals"]["performance"]["ttft"]["average_ms"].isNull } ? ["延迟"] : [])
            + (buckets.contains { !$0["totals"]["performance"]["output_speed"]["tokens_per_second"].isNull } ? ["速度"] : [])
    }
    private var chosen: String { names[min(metric, names.count - 1)] }
    private var token: Bool { chosen == "令牌" }
    private var costs: Bool { chosen == "费用" }
    private var line: Bool { chosen == "延迟" || chosen == "速度" }
    private var unit: String { costs ? "USD" : token ? "token" : chosen == "延迟" ? "ms" : chosen == "速度" ? "tok/s" : "次" }
    private var colors: [Color] { [PColor.accent, PColor.accent.opacity(0.42), PColor.warning.opacity(0.85), PColor.positive.opacity(0.85)] }
    private let keys = ["cache_read", "fresh_input", "cache_write", "output"]
    private func amount(_ row: JSON) -> Double? {
        if costs { return row["totals"]["costs"]["total"]["known_rows"].int > 0 ? Double(row["totals"]["costs"]["total"]["known_usd"].string) : nil }
        if token { return row["totals"]["requests"].int > 0 && row["totals"]["tokens"]["invalid_rows"] == row["totals"]["requests"] ? nil : PocketUsageReadings.number(row["totals"]["tokens"]["total"]) }
        if chosen == "延迟" { return PocketUsageReadings.number(row["totals"]["performance"]["ttft"]["average_ms"]) }
        if chosen == "速度" { return PocketUsageReadings.number(row["totals"]["performance"]["output_speed"]["tokens_per_second"]) }
        return PocketUsageReadings.number(row["totals"]["requests"])
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text("趋势").font(PFont.titleSmall); Spacer(); Text(unit).font(PFont.caption).foregroundStyle(PColor.muted) }
            PocketSlideRow(selection: $metric, count: names.count, tint: PColor.surface, inset: 4) { index, active in
                Text(names[index]).font(PFont.labelSmall).foregroundStyle(active ? PColor.ink : PColor.muted)
            }.background(PColor.fill, in: Capsule())
            Text(selected.flatMap { buckets.indices.contains($0) ? date(buckets[$0]) + " · " + reading(buckets[$0]) : nil } ?? "拖动查看每日数值，点按查看当日明细")
                .font(PFont.caption).foregroundStyle(PColor.muted).frame(minHeight: 36, alignment: .leading)
            if token {
                HStack(spacing: 12) { ForEach(Array(["缓存读","输入","缓存写","输出"].enumerated()), id: \.offset) { index, name in
                    HStack(spacing: 5) { Circle().fill(colors[index]).frame(width: 7,height: 7); Text(name).font(PFont.caption).foregroundStyle(PColor.muted) }
                } }
            }
            let maximum = max(1, buckets.compactMap(amount).max() ?? 1)
            HStack(alignment: .top, spacing: 6) {
                VStack { Text(short(maximum)); Spacer(); Text("0") }.font(PFont.caption).foregroundStyle(PColor.muted).frame(width: 38, height: 168, alignment: .trailing)
                GeometryReader { geometry in
                    Canvas { context, size in
                        let width = size.width / CGFloat(max(1, buckets.count))
                        for row in 0...3 {
                            let y: CGFloat = size.height * CGFloat(row) / 3
                            var path = Path(); path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y))
                            context.stroke(path, with: .color(PColor.line.opacity(0.7)), lineWidth: 0.7)
                        }
                        var trace = Path(), connected = false
                        for (index, bucket) in buckets.enumerated() {
                            guard let value = amount(bucket) else { connected = false; continue }
                            let bar = min(22.0, width * 0.5)
                            let x: CGFloat = CGFloat(index) * width + (width - bar) / 2
                            if selected == index { context.fill(Path(CGRect(x: CGFloat(index) * width, y: 0, width: width, height: size.height)), with: .color(PColor.accent.opacity(0.08))) }
                            if line {
                                let point = CGPoint(x: x + bar / 2, y: size.height * (1 - CGFloat(value / maximum)))
                                if connected { trace.addLine(to: point) } else { trace.move(to: point) }
                                context.fill(Path(ellipseIn: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)), with: .color(PColor.accent))
                                connected = true
                            } else if token {
                                var bottom = size.height
                                for (part, key) in keys.enumerated() {
                                    let height = size.height * CGFloat((PocketUsageReadings.number(bucket["totals"]["tokens"][key]) ?? 0) / maximum)
                                    bottom -= height
                                    context.fill(Path(CGRect(x: x, y: bottom, width: bar, height: height)), with: .color(colors[part]))
                                }
                            } else {
                                let height = size.height * CGFloat(value / maximum)
                                context.fill(Path(CGRect(x: x, y: size.height - height, width: bar, height: height)), with: .color(PColor.accent))
                            }
                        }
                        if line { context.stroke(trace, with: .color(PColor.accent), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)) }
                    }.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { value in selected = bucket(at: value.location.x, width: geometry.size.width) }
                            .onEnded { value in
                                let index = bucket(at: value.location.x, width: geometry.size.width); selected = index
                                if abs(value.translation.width) < 5 && abs(value.translation.height) < 5 && buckets.indices.contains(index) { open(buckets[index]) }
                            })
                }.frame(height: 168)
            }
            HStack { Text(buckets.first.map(date) ?? ""); Spacer(); Text(buckets.last.map(date) ?? "") }.font(PFont.caption).foregroundStyle(PColor.muted).padding(.leading,44)
            Text("无样本留空；已记录的零值保留。").font(PFont.caption).foregroundStyle(PColor.muted)
        }.padding(14).pocketUsageCard().onChange(of: names) { _, _ in metric = 0; selected = nil }
    }
    private func bucket(at x: CGFloat, width: CGFloat) -> Int { min(max(0,buckets.count-1),max(0,Int(x/max(1,width)*CGFloat(buckets.count)))) }
    private func date(_ bucket: JSON) -> String {
        let formatter = DateFormatter(); formatter.timeZone = TimeZone(identifier: zone); formatter.dateFormat = "MM-dd"
        return formatter.string(from: Date(timeIntervalSince1970: Double(bucket["start_at"].int)))
    }
    private func reading(_ bucket: JSON) -> String { amount(bucket).map { short($0) + " " + unit } ?? "未记录" }
    private func short(_ value: Double) -> String {
        let scale: (Double,String) = value >= 1_000_000 ? (1_000_000,"M") : value >= 1_000 ? (1_000,"K") : (1, "")
        return String(format: scale.0 == 1 ? "%.0f" : "%.1f",value/scale.0).replacingOccurrences(of: ".0",with: "") + scale.1
    }
}
