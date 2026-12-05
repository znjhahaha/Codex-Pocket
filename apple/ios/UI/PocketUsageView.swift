import SwiftUI
import PocketCore

/// The same independent ledgers, local-day query edges and reading order as Android UsageScreen.
struct PocketUsageView: View {
    var chooseLocation: () -> Void = {}
    @EnvironmentObject private var model: PocketModel
    @State private var source = 0
    @State private var range = 1
    @State private var grouping = 0
    @State private var groupTokens = [false, false, false]
    @State private var response: JSON = .null
    @State private var loading = false
    @State private var failure: String?
    @State private var loadedKey: String?
    @State private var requestFailure: String?
    @State private var filters = false
    @State private var filter = PocketUsageFilter()
    @State private var sampled: Date?
    @State private var requestCursor: JSON = .null
    @State private var requestItems: [JSON] = []
    @State private var moreRequests = false
    @State private var pagingRequests = false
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
    private var tokenGroups: Bool { number(totals["costs"]["total"]["known_rows"]) == 0 || groupTokens[grouping] }
    private var dataKey: String { "\(model.computer?.id ?? ""):\(wire):\(range):\((try? filter.query(native: native)?.encoded()) ?? "invalid"):\(narrowed?.0 ?? ""):\(narrowed?.1 ?? ""):\(grouping):\(groupOffset)" }
    private var requestKey: String { dataKey + ":\(model.online)" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    PocketSlideRow(selection: Binding(get: { range }, set: { next in if next == 3 { filters = true } else { range = next; let dates = PocketUsageFilter(days: [1,7,30][next]); filter.start = dates.start; filter.end = dates.end } }), count: 4, tint: PColor.surface, inset: 4) { index, active in
                        Text(["今天", "7 天", "30 天", "自定义"][index]).font(PFont.labelSmall).foregroundStyle(active ? PColor.ink : PColor.muted)
                    }.background(PColor.fill, in: Capsule())
                    Button { filters = true } label: { PocketLabel("筛选", icon: "Tune").padding(.horizontal, 16).frame(height: 48).background(PColor.fill, in: Capsule()) }.buttonStyle(.plain)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text("调用统计").font(PFont.titleSmall)
                    Spacer()
                    Text(rangeLabel + " · " + filter.app.capitalized + " · " + (native ? "原生会话" : filter.dataSource == "proxy" ? "代理请求" : "Codex 会话导入")).font(PFont.caption).foregroundStyle(PColor.muted)
                }.padding(.horizontal, 4)
                if let sampled { HStack(spacing: 8) { Circle().fill(PColor.positive).frame(width: 7,height: 7); Text("已更新 · " + sampled.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute())).font(PFont.caption).foregroundStyle(PColor.muted) }.padding(.horizontal,4) }
                if let narrowed {
                    Button { self.narrowed = nil; groupOffset = 0 } label: { PocketLabel(narrowed.1, icon: "Close") }.buttonStyle(PocketButtonStyle())
                }
                if loading && data.isNull { HStack(spacing: 10) { QuietWorking(); Text("正在读取用量").font(PFont.bodySmall) }.padding(12) }
                else if let failure, data.isNull { notice("暂时无法读取用量", detail: failure) }
                else if model.computer == nil { notice("连接电脑后查看用量", detail: "用量来自所选电脑保存的记录。") }
                else if !model.online { notice("电脑暂时离线", detail: "连接恢复后会自动读取。") }
                else if !available { notice("电脑需要更新", detail: "更新电脑上的 Pocket 后即可读取用量。") }
                else if data.isNull { notice("尚无可读取的记录", detail: availabilityText) }
                else if number(totals["requests"]) == 0 { notice("这段时间还没有用量", detail: "换一个时间范围看看。") }
                else {
                    if let failure { Text("显示上次统计 · " + failure).font(PFont.caption).foregroundStyle(PColor.muted) }
                    overview
                    trend
                    performanceTiles
                    groups
                    requests
                    Button { detail = UsageDetail(title: "统计口径与记录覆盖", value: response["coverage"]) } label: { PRow(title: "统计口径与记录覆盖", icon: "Info") }.pocketUsageCard()
                    Text(filter.zone + " · " + (native ? "原生 Codex 未提供费用；只统计这台电脑观察到或保留在本机历史中的用量，不与 CC Switch 合计。" : "代理请求与会话导入分别统计；未记录的费用保留为未知。"))
                        .pocketText(PType.caption).foregroundStyle(PColor.muted).padding(.horizontal,4)
                }
            }.padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
                .frame(maxWidth: 760).frame(maxWidth: .infinity, alignment: .top)
        }.pocketScreen().accessibilityIdentifier("usage-screen")
            .safeAreaInset(edge: .top, spacing: 0) { sourceCapsule.padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 10) }
            .task(id: requestKey) { await read() }
            .onChange(of: grouping) { _, _ in groupOffset = 0 }
            .pocketSheet(isPresented: $filters, fraction: 0.9) { NavigationStack { PocketUsageFilterSheet(filter: filter, native: native) { filter = $0; range = 3; narrowed = nil; groupOffset = 0 } } }
            .pocketSheet(item: $detail, fraction: 0.8) { value in NavigationStack { detailPage(value) } }
    }
    private var sourceCapsule: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: chooseLocation) {
                    HStack(spacing: 8) {
                        PocketGlyph(icon: "Computer", size: 18).foregroundStyle(PColor.muted)
                        Text(model.computer?.name ?? "这台电脑").font(PFont.label).lineLimit(1)
                        PocketGlyph(icon: "ExpandMore", size: 16).foregroundStyle(PColor.muted)
                        Spacer(minLength: 0)
                    }.frame(minHeight: 48).contentShape(Capsule())
                }.buttonStyle(PocketRowButtonStyle()).accessibilityLabel("切换执行位置")
                PocketIconButton(icon: "Refresh", label: "刷新用量") { Task { await read(refresh: true) } }.disabled(!available || loading)
            }.frame(minHeight: 52)
            if model.capabilities.contains("usage.v2") {
                PocketSlideRow(selection: $source, count: 2, tint: PColor.surface, inset: 4) { index, selected in
                    Text(["原生 Codex", "CC Switch"][index]).font(PFont.labelSmall).foregroundStyle(selected ? PColor.ink : PColor.muted)
                }.background(PColor.fill, in: Capsule()).padding(.trailing, 14).padding(.bottom, 10)
            } else { Text(sourceName).font(PFont.labelSmall).foregroundStyle(PColor.muted).frame(maxWidth: .infinity, alignment: .leading) }
        }.padding(.leading, 16).padding(.trailing, 2).pocketGlass(in: RoundedRectangle(cornerRadius: 28), dense: true)
            .onChange(of: source) { _, _ in narrowed = nil; groupOffset = 0; filter.provider = ""; filter.model = ""; filter.session = ""; if native { filter.app = "codex"; filter.dataSource = "proxy"; filter.status = "all" } }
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
                    HStack { Text("令牌").pocketText(PType.labelSmall).foregroundStyle(PColor.muted); Spacer(); spark("令牌") }.frame(minHeight: 20)
                    Text(compact(totals["tokens"]["total"])).pocketText(PType.number).contentTransition(.numericText())
                    tokenBar(totals["tokens"])
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 4) {
                        ForEach(Array(tokenParts.enumerated()), id: \.offset) { index, part in
                            HStack(spacing: 4) { Circle().fill(series[index]).frame(width: 6, height: 6); Text(part.0 + " " + compact(totals["tokens"][part.1])).font(PFont.caption).foregroundStyle(PColor.muted) }
                        }
                    }
                    Rectangle().fill(PColor.line.opacity(0.7)).frame(height: 1).padding(.vertical, 4)
                    HStack {
                        Text("缓存命中率").font(PFont.caption).foregroundStyle(PColor.muted)
                        Spacer()
                        spark("缓存命中率")
                        Text(percent(number(totals["tokens"]["cache_read"]), number(totals["tokens"]["fresh_input"]) + number(totals["tokens"]["cache_read"]) + number(totals["tokens"]["cache_write"]))).font(PFont.label)
                    }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading).pocketUsageCard()
                if status { tile("成功率", percent(number(totals["success"]), number(totals["requests"])), "失败 \(count(totals["errors"])) 次", totals).frame(maxWidth: 120) }
            }
        }.accessibilityIdentifier("usage-metrics")
    }
    private var trend: some View {
        PocketUsageTrend(buckets: data["trend"].array, costAvailable: cost && totals["costs"]["total"]["known_rows"].int > 0,
                         zone: filter.zone) { bucket in detail = UsageDetail(title: "当天用量", value: bucket["totals"]) }
    }
    @ViewBuilder private var performanceTiles: some View {
        let p = totals["performance"]
        if capabilities.isNull || capabilities["performance"].bool {
            if !p["ttft"]["average_ms"].isNull || !p["duration"]["average_ms"].isNull || !p["output_speed"]["tokens_per_second"].isNull {
                VStack(alignment: .leading, spacing: 8) {
                    Text("性能").font(PFont.titleSmall).padding(.horizontal, 4)
                    HStack(alignment: .top, spacing: 8) {
                        if !p["ttft"]["average_ms"].isNull { tile("首字耗时", PocketUsageReadings.decimal(p["ttft"]["average_ms"], unit: " ms"), "仅成功流式请求", totals) }
                        else if !p["duration"]["average_ms"].isNull { tile("平均耗时", PocketUsageReadings.decimal(p["duration"]["average_ms"], unit: " ms"), "仅成功请求", totals) }
                        if !p["output_speed"]["tokens_per_second"].isNull { tile("输出速度", PocketUsageReadings.decimal(p["output_speed"]["tokens_per_second"]), "tok/s · 输出 " + compact(totals["tokens"]["output"]), totals) }
                    }
                }.padding(.top, 8)
            }
        }
    }
    private var groups: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("用量分布").font(PFont.titleSmall).padding(.horizontal, 4)
                Spacer()
                if number(totals["costs"]["total"]["known_rows"]) > 0 {
                    PocketUsageSegments(labels: ["费用", "令牌"], selection: Binding(get: { groupTokens[grouping] ? 1 : 0 }, set: { groupTokens[grouping] = $0 == 1 })).frame(width: 128)
                }
            }.frame(minHeight: 48)
            PocketUsageSegments(labels: groupNames, selection: $grouping)
            VStack(spacing: 0) {
                ForEach(Array(data[groupKey]["items"].array.enumerated()), id: \.offset) { _, row in
                    let name = row["name"].optionalString ?? row["title"].optionalString ?? row["model"].optionalString ?? row["provider_id"].optionalString ?? row["session_id"].string
                    Button { narrowed = (["provider_id", "model", "session_id"][grouping], row[["provider_id", "model", "session_id"][grouping]].string); groupOffset = 0 } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack { Text(name).pocketText(PType.titleSmall).lineLimit(2); Spacer(); Text(tokenGroups ? compact(row["totals"]["tokens"]["total"]) : money(row["totals"]["costs"]["total"])).pocketText(PType.label) }
                            if grouping == 0 { Text(filter.app.capitalized + " · " + row["provider_id"].string).pocketText(PType.caption).foregroundStyle(PColor.muted) }
                            else if grouping == 2 { Text(row["session_id"].string).pocketText(PType.caption).foregroundStyle(PColor.muted) }
                            Text(groupFacts(row["totals"])).pocketText(PType.caption).foregroundStyle(PColor.muted)
                            GeometryReader { size in Capsule().fill(PColor.accent.opacity(0.8)).frame(width: size.size.width * groupShare(row["totals"])) }.frame(height: 3).background(PColor.fillStrong, in: Capsule()).padding(.top, 4)
                        }.padding(14)
                    }.buttonStyle(PocketRowButtonStyle())
                }
            }.pocketUsageCard()
            if groupOffset > 0 || data[groupKey]["has_more"].bool {
                HStack {
                    Button("上一页") { groupOffset = max(0, groupOffset - 50) }.disabled(groupOffset == 0)
                    Spacer(); Text("\(groupOffset + 1)–\(groupOffset + data[groupKey]["items"].array.count)").font(PFont.caption); Spacer()
                    Button("下一页") { groupOffset += 50 }.disabled(!data[groupKey]["has_more"].bool)
                }.font(PFont.labelSmall).frame(minHeight: 48)
            }
        }
    }
    private func groupShare(_ value: JSON) -> Double {
        let numerator = tokenGroups ? number(value["tokens"]["total"]) : Double(value["costs"]["total"]["known_usd"].string) ?? 0
        let denominator = tokenGroups ? number(totals["tokens"]["total"]) : Double(totals["costs"]["total"]["known_usd"].string) ?? 0
        return denominator > 0 ? min(1, max(0, numerator / denominator)) : 0
    }
    private func groupFacts(_ value: JSON) -> String {
        var parts: [String] = []
        if !tokenGroups { parts.append(compact(value["tokens"]["total"]) + " token") }
        else if number(value["costs"]["total"]["known_rows"]) > 0 { parts.append(money(value["costs"]["total"])) }
        if !value["performance"]["output_speed"]["tokens_per_second"].isNull { parts.append(PocketUsageReadings.decimal(value["performance"]["output_speed"]["tokens_per_second"], unit: " tok/s")) }
        parts.append(compact(value["requests"]) + " 次")
        return parts.joined(separator: " · ")
    }
    private var requests: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !requestItems.isEmpty {
                Text("最近请求").font(PFont.titleSmall).padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(Array(requestItems.enumerated()), id: \.offset) { _, row in
                        Button { detail = UsageDetail(title: "请求明细", value: row) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack { Text(row["model"].string).pocketText(PType.titleSmall); Spacer(); if !row["status_code"].isNull { Text(count(row["status_code"])).font(PFont.caption).foregroundStyle((200...299).contains(row["status_code"].int) ? PColor.positive : PColor.danger) } }
                                Text((row["provider_name"].optionalString ?? row["provider_id"].string) + " · " + String(PocketUsageReadings.time(row["created_at"], zone: filter.zone).suffix(14))).pocketText(PType.caption).foregroundStyle(PColor.muted)
                                Text((row["tokens"].isNull ? "令牌未记录" : compact(row["tokens"]["total"]) + " token") + (cost ? " · " + (row["cost_usd"].optionalString.map { "$" + $0 } ?? "费用未记录") : "")).pocketText(PType.caption).foregroundStyle(PColor.muted)
                                Text(row["session_title"].optionalString ?? row["session_id"].optionalString.map { "会话 " + $0.prefix(8) + "…" + $0.suffix(4) } ?? "会话未记录").pocketText(PType.caption).foregroundStyle(PColor.muted)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                        }.buttonStyle(PocketRowButtonStyle())
                    }
                }.pocketUsageCard()
                if let requestFailure { Text(requestFailure).font(PFont.bodySmall).foregroundStyle(PColor.danger) }
                if moreRequests {
                    Button("更多请求") { Task { await loadMoreRequests() } }.buttonStyle(PocketButtonStyle()).disabled(pagingRequests)
                } else { Text("已展示当前范围内的请求。").font(PFont.caption).foregroundStyle(PColor.muted).padding(.horizontal,4) }
            }
        }
    }
    private func detailPage(_ value: UsageDetail) -> some View {
        PocketUsageDetails(title: value.title, value: value.value, capabilities: capabilities, native: native, zone: filter.zone)
    }
    private func tile(_ title: String, _ value: String, _ note: String, _ raw: JSON) -> some View {
        Button { detail = UsageDetail(title: title, value: raw) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text(title).pocketText(PType.labelSmall).foregroundStyle(PColor.muted); Spacer(minLength: 4); spark(title) }.frame(minHeight: 20)
                Text(value).pocketText(PType.number).lineLimit(1).minimumScaleFactor(0.6).contentTransition(.numericText())
                Text(note).pocketText(PType.caption).foregroundStyle(PColor.muted)
            }
                .frame(maxWidth: .infinity, alignment: .leading).padding(14).pocketUsageCard()
        }.buttonStyle(PocketRowButtonStyle())
    }
    private func spark(_ title: String) -> some View {
        PocketUsageSparkline(values: data["trend"].array.map { bucket in
            let t = bucket["totals"]
            switch title {
            case "调用": return PocketUsageReadings.number(t["requests"])
            case "令牌": return PocketUsageReadings.number(t["tokens"]["total"])
            case "费用": return cost ? Double(t["costs"]["total"]["known_usd"].string) : nil
            case "缓存命中率": let input = number(t["tokens"]["fresh_input"]) + number(t["tokens"]["cache_read"]) + number(t["tokens"]["cache_write"]); return input > 0 ? number(t["tokens"]["cache_read"]) / input : nil
            case "首字耗时": return PocketUsageReadings.number(t["performance"]["ttft"]["average_ms"])
            case "输出速度": return PocketUsageReadings.number(t["performance"]["output_speed"]["tokens_per_second"])
            default: return nil
            }
        })
    }
    private let tokenParts = [("缓存读", "cache_read"), ("输入", "fresh_input"), ("缓存写", "cache_write"), ("输出", "output")]
    private var series: [Color] { [PColor.accent, PColor.accent.opacity(0.42), PColor.warning.opacity(0.85), PColor.positive.opacity(0.85)] }
    private func tokenBar(_ tokens: JSON) -> some View {
        GeometryReader { size in
            HStack(spacing: 0) { ForEach(Array(tokenParts.enumerated()), id: \.offset) { index, part in
                series[index].frame(width: size.size.width * number(tokens[part.1]) / max(1, number(tokens["total"])))
            } }
        }.frame(height: 8).background(PColor.fillStrong).clipShape(Capsule())
    }
    private func notice(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(title).font(PFont.title); Text(detail).font(PFont.bodySmall).foregroundStyle(PColor.muted) }.frame(maxWidth: .infinity, alignment: .leading).padding(14).pocketUsageCard()
    }
    private var rangeLabel: String { String(filter.start.suffix(5)) + " – " + String(filter.end.suffix(5)) }
    private var availabilityText: String {
        switch response["availability"].string { case "missing": return "所选电脑尚未记录这个来源的用量。"; case "locked": return "记录正在使用，稍后再读取。"; case "unsupported_schema": return "电脑上的用量记录格式需要更新。"; default: return "请选择来源与时间范围后刷新。" }
    }
    private func compact(_ value: JSON) -> String { PocketUsageReadings.compact(value) }
    private func count(_ value: JSON) -> String { PocketUsageReadings.count(value) }
    private func number(_ value: JSON) -> Double { PocketUsageReadings.number(value) ?? 0 }
    private func money(_ value: JSON) -> String { number(value["known_rows"]) == 0 ? "未知" : "$" + value["known_usd"].string }
    private func percent(_ value: Double, _ total: Double) -> String { PocketUsageReadings.percent(value, total) }
    @MainActor private func read(refresh: Bool = false) async {
        failure = nil; requestFailure = nil
        if loadedKey != dataKey {
            response = .null; sampled = nil; requestItems = []; requestCursor = .null; moreRequests = false
        }
        guard available else { return }
        let owner = model.computer?.id, generation = model.generation, request = requestKey
        loading = true
        defer { if requestKey == request { loading = false } }
        var activeFilter = filter
        if let narrowed { switch narrowed.0 { case "provider_id": activeFilter.provider = narrowed.1; case "model": activeFilter.model = narrowed.1; case "session_id": activeFilter.session = narrowed.1; default: break } }
        guard let query = activeFilter.query(native: native, group: grouping, offset: groupOffset) else { failure = "请检查日期、时区与筛选值。"; return }
        var params: JSON = ["query":query]
        params[native ? "source" : "source_id"] = .string(wire)
        if refresh { params["refresh"] = true }
        do {
            let raw = try await model.read(native ? "usage/v2/read" : "usage/dashboard/read", params, timeout: 8_000)
            try Task.checkCancellation()
            guard model.computer?.id == owner, model.generation == generation, requestKey == request else { return }
            let result = raw["result"].isNull ? raw : raw["result"]
            guard result["source"]["kind"].string == wire, result["source"]["app_type"].string == filter.app, raw["query"].isNull || raw["query"] == query else { throw PocketError.protocolFailure("usage source or query mismatch") }
            response = result; loadedKey = dataKey; sampled = raw["cache"]["sampled_at"].isNull ? nil : Date(timeIntervalSince1970: Double(raw["cache"]["sampled_at"].int))
            requestItems = result["data"]["recent_requests"]["items"].array
            requestCursor = result["data"]["recent_requests"]["next_cursor"]
            moreRequests = result["data"]["recent_requests"]["has_more"].bool
        } catch is CancellationError { } catch { if requestKey == request { failure = PocketModel.friendly(error) } }
    }
    @MainActor private func loadMoreRequests() async {
        guard moreRequests, !requestCursor.isNull, !pagingRequests, native || model.supports("usage/requests/read") else { return }
        let request = requestKey, owner = model.computer?.id, generation = model.generation
        pagingRequests = true; requestFailure = nil; defer { pagingRequests = false }
        var active = filter
        if let narrowed { switch narrowed.0 { case "provider_id": active.provider = narrowed.1; case "model": active.model = narrowed.1; case "session_id": active.session = narrowed.1; default: break } }
        guard var query = active.query(native: native) else { return }
        query["request_page"] = ["limit":50,"cursor":requestCursor]
        var params: JSON = ["query":query]; params[native ? "source" : "source_id"] = .string(wire)
        do {
            let raw = try await model.read(native ? "usage/v2/requests/read" : "usage/requests/read", params, timeout: 8_000)
            guard requestKey == request, model.computer?.id == owner, model.generation == generation else { return }
            let result = raw["result"].isNull ? raw : raw["result"]
            guard result["source"]["kind"].string == wire, raw["query"].isNull || raw["query"] == query else { throw PocketError.protocolFailure("usage request source mismatch") }
            let page = result["data"]["requests"]
            guard !page.isNull else { throw PocketError.protocolFailure("usage request page missing") }
            var seen = Set(requestItems.map { $0["request_id"].string })
            requestItems += page["items"].array.filter { seen.insert($0["request_id"].string).inserted }
            requestItems = Array(requestItems.prefix(1000)); requestCursor = page["next_cursor"]; moreRequests = page["has_more"].bool && requestItems.count < 1000
        } catch { if requestKey == request { requestFailure = PocketModel.friendly(error) } }
    }
}
private struct UsageDetail: Identifiable { let id = UUID(); let title: String; let value: JSON }
