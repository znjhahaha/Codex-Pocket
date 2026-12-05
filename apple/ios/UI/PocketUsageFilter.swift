import SwiftUI
import PocketCore

struct PocketUsageFilter: Equatable {
    var start: String
    var end: String
    var zone = TimeZone.current.identifier
    var app = "codex"
    var dataSource = "proxy"
    var status = "all"
    var provider = ""
    var model = ""
    var session = ""
    init(days: Int = 7) {
        let calendar = Calendar.current, today = calendar.startOfDay(for: .now)
        start = Self.string(calendar.date(byAdding: .day, value: -(days - 1), to: today)!, zone: calendar.timeZone)
        end = Self.string(today, zone: calendar.timeZone)
    }
    static func string(_ date: Date, zone: TimeZone) -> String {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = zone; formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
    func query(native: Bool, group: Int = 0, offset: Int = 0) -> JSON? {
        guard let zone = TimeZone(identifier: zone), ["codex", "claude", "gemini", "grokbuild"].contains(app),
              ["proxy", "codex_session"].contains(dataSource), ["all", "success", "error"].contains(status),
              !native || (app == "codex" && dataSource == "proxy" && status == "all"),
              dataSource != "codex_session" || app == "codex",
              [provider, model, session].allSatisfy({ $0.utf8.count <= 256 && !$0.contains("\0") }), (0...10_000).contains(offset) else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = zone; formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
        guard let first = formatter.date(from: start), let last = formatter.date(from: end), formatter.string(from: first) == start, formatter.string(from: last) == end,
              let days = calendar.dateComponents([.day], from: first, to: last).day, (0...30).contains(days) else { return nil }
        let edges = (0...days + 1).map { JSON.integer(Int64(calendar.date(byAdding: .day, value: $0, to: first)!.timeIntervalSince1970)) }
        guard edges[0].int >= 0, edges[days + 1].int <= 253402300799,
              zip(edges, edges.dropFirst()).allSatisfy({ $1.int > $0.int && $1.int - $0.int <= 27 * 3600 }) else { return nil }
        let fields: JSON = ["app_type":.string(app), "data_source":.string(dataSource), "status":.string(status),
            "provider_id":provider.isEmpty ? .null : .string(provider), "model":model.isEmpty ? .null : .string(model), "session_id":session.isEmpty ? .null : .string(session)]
        let page: JSON = ["offset":0, "limit":50]
        var query: JSON = ["start_at":edges[0], "end_at":edges[days + 1], "bucket_edges":.array(edges), "filters":fields,
            "provider_page":page, "model_page":page, "session_page":page, "request_page":["limit":50,"cursor":.null]]
        query[["provider_page", "model_page", "session_page"][min(2, max(0, group))]] = ["offset":.integer(Int64(offset)), "limit":50]
        return query
    }
}

struct PocketUsageFilterSheet: View {
    private var dismiss = PocketDismiss()
    @State var filter: PocketUsageFilter
    let native: Bool
    let apply: (PocketUsageFilter) -> Void
    @State private var quick = 1
    init(filter: PocketUsageFilter, native: Bool, apply: @escaping (PocketUsageFilter) -> Void) {
        _filter = State(initialValue: filter); self.native = native; self.apply = apply
    }
    var body: some View {
        PocketForm {
            Text("日期包含开始与结束当天。").pocketText(PType.caption).foregroundStyle(PColor.muted).padding(.horizontal, 4)
            PocketUsageSegments(labels: ["近 1 天", "近 7 天", "近 30 天"], selection: $quick)
                .onChange(of: quick) { _, index in let dates = PocketUsageFilter(days: [1,7,30][index]); filter.start = dates.start; filter.end = dates.end }
            field("开始日期 yyyy-MM-dd", $filter.start)
            field("结束日期 yyyy-MM-dd", $filter.end)
            field("时区", $filter.zone)
            if !native {
                Text("应用").font(PFont.titleSmall)
                LazyVGrid(columns: [GridItem(.flexible()),GridItem(.flexible())], spacing: 6) {
                    ForEach(["codex", "claude", "gemini", "grokbuild"], id: \.self) { app in
                        Button { filter.app = app; if app != "codex" { filter.dataSource = "proxy" }; filter.provider = ""; filter.model = ""; filter.session = "" } label: {
                            Text(["codex":"Codex","claude":"Claude","gemini":"Gemini","grokbuild":"Grok Build"][app]!).frame(maxWidth: .infinity)
                        }.buttonStyle(PocketButtonStyle(primary: filter.app == app))
                    }
                }
                Text("记录来源").font(PFont.titleSmall)
                ForEach([("proxy","代理请求"),("codex_session","Codex 会话导入")], id: \.0) { value in
                    Button { filter.dataSource = value.0; filter.provider = ""; filter.model = ""; filter.session = "" } label: { Text(value.1).frame(maxWidth: .infinity) }
                        .buttonStyle(PocketButtonStyle(primary: filter.dataSource == value.0)).disabled(value.0 == "codex_session" && filter.app != "codex")
                }
                Text("代理请求与会话导入分别统计。").font(PFont.caption).foregroundStyle(PColor.muted)
                Text("状态").font(PFont.titleSmall)
                PocketUsageSegments(labels: ["全部状态","成功","失败"], selection: Binding(get: { ["all","success","error"].firstIndex(of: filter.status) ?? 0 }, set: { filter.status = ["all","success","error"][$0] }))
            }
            field("上游 ID（空白为全部）", $filter.provider)
            field("模型（空白为全部）", $filter.model)
            field("对话 ID（空白为全部）", $filter.session)
            if filter.query(native: native) == nil { Text("请检查日期、时区与筛选值。日期最多 31 天，标识最多 256 字节。").font(PFont.bodySmall).foregroundStyle(PColor.danger) }
        }.safeAreaInset(edge: .bottom) {
            Button { apply(filter); dismiss() } label: { Text("应用筛选").frame(maxWidth: .infinity) }
                .buttonStyle(PocketButtonStyle(primary: true)).disabled(filter.query(native: native) == nil).padding(.horizontal,16).padding(.vertical,8)
        }.pocketNavigation(title: "日期与筛选", subtitle: "按自然日统计 · 最多 31 天")
    }
    private func field(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) { Text(label).font(PFont.labelSmall).foregroundStyle(PColor.muted); TextField(label, text: text).textInputAutocapitalization(.never).autocorrectionDisabled().pocketTextField() }
    }
}
