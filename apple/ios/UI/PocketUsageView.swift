import SwiftUI
import PocketCore

/// The same independent ledgers, local-day query edges and reading order as Android UsageScreen.
struct PocketUsageView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var source = 0
    @State private var range = 1
    @State private var grouping = 0
    @State private var metric = 0
    @State private var response: JSON = .null
    @State private var loading = false
    @State private var failure: String?
    @State private var filters = false
    @State private var start = Calendar.current.date(byAdding: .day, value: -6, to: Date()) ?? Date()
    @State private var end = Date()
    @State private var detail: UsageDetail?
    @State private var narrowed: (String, String)?
    @State private var groupOffset = 0
    private var native: Bool { model.capabilities.contains("usage.v2") && source == 0 }
    private var sourceName: String { native ? "原生 Codex" : "CC Switch" }
    private var wire: String { native ? "native_codex" : "cc_switch" }
    private var data: JSON { response["data"] }
    private var totals: JSON { data["totals"] }
    private var capabilities: JSON { response["capabilities"] }
    private var cost: Bool { capabilities.isNull || capabilities["cost"].bool }
    private var status: Bool { capabilities.isNull || capabilities["status"].bool }
    private var available: Bool { model.online && (native || model.supports("usage/dashboard/read")) }
    private var groupNames: [String] { data["session_groups"].isNull ? ["上游", "模型"] : ["上游", "模型", "对话"] }
    private var groupKey: String { ["provider_groups", "model_groups", "session_groups"][min(2, grouping)] }
    private var requestKey: String { "\(model.computer?.id ?? ""):\(model.online):\(wire):\(range):\(start.timeIntervalSince1970):\(end.timeIntervalSince1970):\(narrowed?.0 ?? ""):\(narrowed?.1 ?? ""):\(grouping):\(groupOffset)" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                sourceCapsule
                HStack(spacing: 8) {
                    PocketSlideRow(selection: Binding(get: { range }, set: { next in if next == 3 { filters = true } else { range = next } }), count: 4, tint: PColor.surface) { index, active in
                        Text(["今天", "7 天", "30 天", "自定义"][index]).font(PFont.labelSmall).foregroundStyle(active ? PColor.ink : PColor.muted)
                    }.background(PColor.fill, in: Capsule())
                    PocketIconButton(icon: "Tune", label: "筛选") { filters = true }
                }
                Text(rangeLabel + " · Codex · " + (native ? "原生会话" : "代理请求")).pocketText(PType.caption).foregroundStyle(PColor.muted).padding(.horizontal, 4)
                if let narrowed {
                    Button { self.narrowed = nil; groupOffset = 0 } label: { PocketLabel(narrowed.1, icon: "Close") }.buttonStyle(PocketButtonStyle())
                }
                if loading && data.isNull { HStack(spacing: 10) { QuietWorking(); Text("正在读取用量").font(PFont.bodySmall) }.padding(12) }
                else if let failure { notice("暂时无法读取用量", detail: failure) }
                else if model.computer == nil { notice("连接电脑后查看用量", detail: "用量来自所选电脑保存的记录。") }
                else if !model.online { notice("电脑暂时离线", detail: "连接恢复后会自动读取。") }
                else if !available { notice("电脑需要更新", detail: "更新电脑上的 Pocket 后即可读取用量。") }
                else if data.isNull { notice("尚无可读取的记录", detail: availabilityText) }
                else if totals["requests"].int == 0 { notice("这段时间还没有用量", detail: "换一个时间范围看看。") }
                else {
                    overview
                    trend
                    groups
                    requests
                }
            }.padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
                .frame(maxWidth: 760).frame(maxWidth: .infinity, alignment: .top)
        }.pocketScreen().accessibilityIdentifier("usage-screen")
            .task(id: requestKey) { await read() }
            .pocketSheet(isPresented: $filters, fraction: 0.8) { NavigationStack { filterPage } }
            .pocketSheet(item: $detail, fraction: 0.8) { value in NavigationStack { detailPage(value) } }
    }
    private var sourceCapsule: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                PocketGlyph(icon: "Computer", size: 18).foregroundStyle(PColor.muted)
                Text(model.computer?.name ?? "这台电脑").font(PFont.label).frame(maxWidth: .infinity, alignment: .leading)
                PocketIconButton(icon: "Refresh", label: "刷新用量") { Task { await read(refresh: true) } }.disabled(!available || loading)
            }
            if model.capabilities.contains("usage.v2") {
                PocketSlideRow(selection: $source, count: 2, tint: PColor.surface) { index, selected in
                    Text(["原生 Codex", "CC Switch"][index]).font(PFont.labelSmall).foregroundStyle(selected ? PColor.ink : PColor.muted)
                }.background(PColor.fill, in: Capsule())
            } else { Text(sourceName).font(PFont.labelSmall).foregroundStyle(PColor.muted).frame(maxWidth: .infinity, alignment: .leading) }
        }.padding(.horizontal, 14).padding(.vertical, 4).pocketGlass(in: RoundedRectangle(cornerRadius: 28), dense: true)
            .onChange(of: source) { _, _ in narrowed = nil; groupOffset = 0 }
    }
    private var overview: some View {
        VStack(spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                if !cost || totals["costs"]["total"]["known_rows"].int > 0 {
                    tile("费用", cost ? money(totals["costs"]["total"]) : "未提供费用", cost ? "\(totals["costs"]["total"]["missing_rows"].int + totals["costs"]["total"]["invalid_rows"].int) 次费用未记录" : "此来源不记录金额", totals)
                }
                tile("调用", count(totals["requests"]), status ? "成功 \(count(totals["success"])) 次" : "每次模型请求计一次", totals)
            }
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("令牌").font(PFont.labelSmall).foregroundStyle(PColor.muted)
                    Text(count(totals["tokens"]["total"])).font(PFont.number).contentTransition(.numericText())
                    tokenBar(totals["tokens"])
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 4) {
                        ForEach(Array(tokenParts.enumerated()), id: \.offset) { index, part in
                            HStack(spacing: 4) { Circle().fill(series[index]).frame(width: 6, height: 6); Text(part.0 + " " + count(totals["tokens"][part.1])).font(PFont.caption).foregroundStyle(PColor.muted) }
                        }
                    }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading).pocketPanel()
                if status { tile("成功率", percent(totals["success"].int, totals["requests"].int), "失败 \(count(totals["errors"])) 次", totals).frame(maxWidth: 120) }
            }
        }.accessibilityIdentifier("usage-metrics")
    }
    private var trend: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("每日趋势").font(PFont.titleSmall)
                Spacer()
                PocketSlideRow(selection: $metric, count: cost ? 3 : 2, tint: PColor.surface) { index, selected in
                    Text((cost ? ["费用", "令牌", "调用"] : ["令牌", "调用"])[index]).font(PFont.labelSmall).foregroundStyle(selected ? PColor.ink : PColor.muted)
                }.frame(width: cost ? 180 : 128).background(PColor.fill, in: Capsule())
            }
            let values = data["trend"].array.map { row -> Double in
                if cost && metric == 0 { return Double(row["totals"]["costs"]["total"]["known_usd"].string) ?? 0 }
                return Double(row["totals"][metric == (cost ? 1 : 0) ? "tokens" : "requests"].object.isEmpty ? row["totals"]["requests"].int : row["totals"]["tokens"]["total"].int)
            }
            Canvas { context, size in
                let maxValue = max(1, values.max() ?? 1), width = size.width / CGFloat(max(1, values.count))
                for row in 0...3 {
                    let y = size.height * CGFloat(row) / 3
                    var path = Path(); path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(path, with: .color(PColor.line.opacity(0.7)), lineWidth: 0.5)
                }
                for (index, value) in values.enumerated() {
                    let height: CGFloat = size.height * CGFloat(value / maxValue)
                    let x: CGFloat = CGFloat(index) * width + CGFloat(3)
                    context.fill(Path(roundedRect: CGRect(x: x, y: size.height - height, width: max(CGFloat(1), width - CGFloat(6)), height: height), cornerRadius: 3), with: .color(PColor.accent))
                }
            }.frame(height: 144).accessibilityLabel("每日用量趋势")
            HStack { Text(dates.0, style: .date); Spacer(); Text(dates.1, style: .date) }.font(PFont.caption).foregroundStyle(PColor.muted)
        }.padding(14).pocketPanel()
    }
    private var groups: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("用量分布").font(PFont.titleSmall).padding(.horizontal, 4)
            PocketSegments(labels: groupNames, selection: $grouping)
            VStack(spacing: 0) {
                ForEach(Array(data[groupKey]["items"].array.enumerated()), id: \.offset) { _, row in
                    let name = row["name"].optionalString ?? row["title"].optionalString ?? row["model"].optionalString ?? row["provider_id"].optionalString ?? row["session_id"].string
                    Button { narrowed = (["provider_id", "model", "session_id"][grouping], row[["provider_id", "model", "session_id"][grouping]].string); groupOffset = 0 } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack { Text(name).font(PFont.titleSmall).lineLimit(2); Spacer(); Text(count(row["totals"]["tokens"]["total"])).font(PFont.label) }
                            Text("\(count(row["totals"]["requests"])) 次 · \(count(row["totals"]["tokens"]["total"])) token").font(PFont.caption).foregroundStyle(PColor.muted)
                            GeometryReader { size in Capsule().fill(PColor.accent).frame(width: size.size.width * min(1, Double(row["totals"]["tokens"]["total"].int) / Double(max(1, totals["tokens"]["total"].int)))) }.frame(height: 3).background(PColor.fill, in: Capsule())
                        }.padding(14)
                    }.buttonStyle(PocketRowButtonStyle())
                }
            }.pocketPanel()
            if groupOffset > 0 || data[groupKey]["has_more"].bool {
                HStack {
                    Button("上一页") { groupOffset = max(0, groupOffset - 50) }.disabled(groupOffset == 0)
                    Spacer(); Text("\(groupOffset + 1)–\(groupOffset + data[groupKey]["items"].array.count)").font(PFont.caption); Spacer()
                    Button("下一页") { groupOffset += 50 }.disabled(!data[groupKey]["has_more"].bool)
                }.font(PFont.labelSmall).frame(minHeight: 48)
            }
        }
    }
    private var requests: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !data["recent_requests"]["items"].array.isEmpty {
                Text("最近请求").font(PFont.titleSmall).padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(Array(data["recent_requests"]["items"].array.enumerated()), id: \.offset) { _, row in
                        Button { detail = UsageDetail(title: "请求明细", value: row) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(row["model"].string).font(PFont.titleSmall)
                                Text(row["provider_name"].optionalString ?? row["provider_id"].string).font(PFont.caption).foregroundStyle(PColor.muted)
                                Text(count(row["tokens"]["total"]) + " token · " + (row["session_title"].optionalString ?? "会话未记录")).font(PFont.caption).foregroundStyle(PColor.muted)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                        }.buttonStyle(PocketRowButtonStyle())
                    }
                }.pocketPanel()
            }
        }
    }
    private var filterPage: some View {
        PocketForm {
            PSection("时间范围") {
                DatePicker("开始", selection: $start, displayedComponents: .date).padding(12)
                DatePicker("结束", selection: $end, in: start..., displayedComponents: .date).padding(12)
            }
            Button("应用筛选") { range = 3; filters = false }.buttonStyle(PocketButtonStyle(primary: true))
                .disabled(Calendar.current.dateComponents([.day], from: start, to: end).day ?? 0 > 30)
        }.pocketNavigation(title: "筛选")
    }
    private func detailPage(_ value: UsageDetail) -> some View {
        PocketForm { PSection { ForEach(value.value.object.keys.sorted(), id: \.self) { key in
            if value.value[key].object.isEmpty && value.value[key].array.isEmpty {
                HStack { Text(fieldName(key)).font(PFont.bodySmall).foregroundStyle(PColor.muted); Spacer(); Text(value.value[key].isNull ? "未记录" : (value.value[key].optionalString ?? count(value.value[key]))).font(PFont.bodySmall).textSelection(.enabled) }.padding(12)
            }
        } } }.pocketNavigation(title: value.title)
    }
    private func tile(_ title: String, _ value: String, _ note: String, _ raw: JSON) -> some View {
        Button { detail = UsageDetail(title: title, value: raw) } label: {
            VStack(alignment: .leading, spacing: 6) { Text(title).font(PFont.labelSmall).foregroundStyle(PColor.muted); Text(value).font(value.count > 10 ? PFont.title : PFont.number).contentTransition(.numericText()); Text(note).font(PFont.caption).foregroundStyle(PColor.muted) }
                .frame(maxWidth: .infinity, alignment: .leading).padding(14).pocketPanel()
        }.buttonStyle(PocketRowButtonStyle())
    }
    private let tokenParts = [("缓存读", "cache_read"), ("输入", "fresh_input"), ("缓存写", "cache_write"), ("输出", "output")]
    private var series: [Color] { [PColor.accent, PColor.accent.opacity(0.42), PColor.warning.opacity(0.85), PColor.positive.opacity(0.85)] }
    private func tokenBar(_ tokens: JSON) -> some View {
        GeometryReader { size in
            HStack(spacing: 0) { ForEach(Array(tokenParts.enumerated()), id: \.offset) { index, part in
                series[index].frame(width: size.size.width * Double(tokens[part.1].int) / Double(max(1, tokens["total"].int)))
            } }
        }.frame(height: 8).background(PColor.fillStrong).clipShape(Capsule())
    }
    private func notice(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(title).font(PFont.title); Text(detail).font(PFont.bodySmall).foregroundStyle(PColor.muted) }.frame(maxWidth: .infinity, alignment: .leading).padding(14).pocketPanel()
    }
    private var dates: (Date, Date) {
        let day = Calendar.current.startOfDay(for: .now)
        return range == 3 ? (Calendar.current.startOfDay(for: start), Calendar.current.startOfDay(for: end)) : (Calendar.current.date(byAdding: .day, value: -([1, 7, 30][min(2, range)] - 1), to: day)!, day)
    }
    private var rangeLabel: String { dates.0.formatted(.dateTime.month(.twoDigits).day(.twoDigits)) + " – " + dates.1.formatted(.dateTime.month(.twoDigits).day(.twoDigits)) }
    private var availabilityText: String {
        switch response["availability"].string { case "missing": return "所选电脑尚未记录这个来源的用量。"; case "locked": return "记录正在使用，稍后再读取。"; case "unsupported_schema": return "电脑上的用量记录格式需要更新。"; default: return "请选择来源与时间范围后刷新。" }
    }
    private func count(_ value: JSON) -> String { value.isNull ? "—" : value.int.formatted() }
    private func money(_ value: JSON) -> String { value["known_rows"].int == 0 ? "未知" : "$" + value["known_usd"].string }
    private func percent(_ value: Int64, _ total: Int64) -> String { total == 0 ? "—" : String(format: "%.1f%%", Double(value) * 100 / Double(total)) }
    private func fieldName(_ key: String) -> String { ["requests":"调用", "success":"成功", "errors":"失败", "model":"模型", "request_id":"请求 ID", "session_id":"对话 ID", "session_title":"对话", "provider_id":"上游", "provider_name":"上游名称", "status_code":"状态", "cost_usd":"费用 USD", "created_at":"记录时间", "ttft_ms":"首字耗时 ms", "latency_ms":"请求耗时 ms", "tokens_per_second":"输出速度 tok/s"][key] ?? key }
    @MainActor private func read(refresh: Bool = false) async {
        response = .null; failure = nil
        guard available else { return }
        let owner = model.computer?.id, generation = model.generation, request = requestKey
        loading = true
        defer { if requestKey == request { loading = false } }
        let calendar = Calendar.current, period = dates
        let days = (calendar.dateComponents([.day], from: period.0, to: period.1).day ?? 0) + 1
        guard (1...31).contains(days) else { failure = "请选择 1 至 31 天。"; return }
        let edges = (0...days).map { JSON.integer(Int64(calendar.date(byAdding: .day, value: $0, to: period.0)!.timeIntervalSince1970)) }
        var filter: JSON = ["app_type":"codex", "data_source":"proxy", "provider_id":.null, "model":.null, "session_id":.null, "status":"all"]
        if let narrowed { filter[narrowed.0] = .string(narrowed.1) }
        let page: JSON = ["offset":0, "limit":50]
        var query: JSON = ["start_at":edges[0], "end_at":edges[days], "bucket_edges":.array(edges), "filters":filter, "provider_page":page, "model_page":page, "session_page":page, "request_page":["limit":50,"cursor":.null]]
        query[["provider_page", "model_page", "session_page"][grouping]] = ["offset":.integer(Int64(groupOffset)), "limit":50]
        var params: JSON = ["query":query]
        params[native ? "source" : "source_id"] = .string(wire)
        if refresh { params["refresh"] = true }
        do {
            let raw = try await model.read(native ? "usage/v2/read" : "usage/dashboard/read", params, timeout: 8_000)
            try Task.checkCancellation()
            guard model.computer?.id == owner, model.generation == generation, requestKey == request else { return }
            let result = raw["result"].isNull ? raw : raw["result"]
            guard result["source"]["kind"].string == wire, result["source"]["app_type"].string == "codex", raw["query"].isNull || raw["query"] == query else { throw PocketError.protocolFailure("usage source or query mismatch") }
            response = result
        } catch is CancellationError { } catch { if requestKey == request { failure = PocketModel.friendly(error) } }
    }
}
private struct UsageDetail: Identifiable { let id = UUID(); let title: String; let value: JSON }
