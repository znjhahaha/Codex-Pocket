import SwiftUI
import PocketCore

struct PocketUsageDetails: View {
    let title: String
    let value: JSON
    let capabilities: JSON
    let native: Bool
    let zone: String
    private var cost: Bool { capabilities.isNull || capabilities["cost"].bool }
    private var performance: Bool { capabilities.isNull || capabilities["performance"].bool }
    private var status: Bool { capabilities.isNull || capabilities["status"].bool }
    private var request: Bool { title == "请求明细" }
    private var coverage: Bool { title == "统计口径与记录覆盖" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if request { requestContent }
                else if coverage { coverageContent }
                else { totalsContent }
            }.padding(.horizontal, 16).padding(.bottom, 8)
                .pocketSheetContent()
        }.pocketScreen().pocketNavigation(title: coverage ? "统计口径" : title,
            subtitle: request ? PocketUsageReadings.time(value["created_at"], zone: zone) + " · " + zone : nil)
    }
    private var requestContent: some View {
        Group {
            card {
                Text(value["model"].string).font(PFont.title)
                Text(value["session_title"].optionalString ?? value["session_id"].optionalString ?? "会话未记录").font(PFont.bodySmall).foregroundStyle(PColor.muted)
            }
            card {
                if !value["status_code"].isNull { field("状态", PocketUsageReadings.count(value["status_code"])) }
                field("上游", value["provider_name"].optionalString ?? value["provider_id"].string)
                field("费用", value["cost_usd"].optionalString.map { "USD " + $0 } ?? (cost ? "未记录" : "未提供费用"))
                if value["tokens"].isNull { field("令牌", "未记录或无效") } else { tokenFields(value["tokens"]) }
                if performance {
                    field("首字耗时", PocketUsageReadings.decimal(value["ttft_ms"], unit: " ms"))
                    field("请求耗时", PocketUsageReadings.decimal(value["latency_ms"], unit: " ms"))
                    field("输出速度", PocketUsageReadings.decimal(value["tokens_per_second"], unit: " tok/s"))
                }
            }
            card { field("请求 ID", value["request_id"].string); if !value["session_id"].isNull { field("对话 ID", value["session_id"].string) } }
        }
    }
    private var totalsContent: some View {
        Group {
            card {
                field("调用", PocketUsageReadings.count(value["requests"]))
                if status { field("成功", PocketUsageReadings.count(value["success"])); field("失败", PocketUsageReadings.count(value["errors"])) }
                Divider(); tokenFields(value["tokens"])
            }
            if cost {
                card {
                    Text("保存的费用").font(PFont.titleSmall)
                    ForEach(Array([("费用合计","total"),("输入基础费用","input"),("输出基础费用","output"),("缓存读取基础费用","cache_read"),("缓存写入基础费用","cache_write")].enumerated()), id: \.offset) { index, pair in
                        let amount = value["costs"][pair.1]
                        if index > 0 { Divider() }
                        Text(pair.0).font(PFont.bodySmall).foregroundStyle(PColor.muted)
                        ScrollView(.horizontal) { Text((PocketUsageReadings.number(amount["known_rows"]) ?? 0) > 0 ? "USD " + amount["known_usd"].string : "未知").font(PFont.number).fixedSize().textSelection(.enabled) }
                        note("已知 \(PocketUsageReadings.count(amount["known_rows"])) 条 · 缺失 \(PocketUsageReadings.count(amount["missing_rows"])) 条 · 无效 \(PocketUsageReadings.count(amount["invalid_rows"])) 条")
                    }
                    Divider(); note("费用合计为已保存的含倍率金额，四项基础费用可能与合计不同；未按令牌补价或再次乘倍率。")
                }
            } else { card { Text("费用").font(PFont.titleSmall); note("未提供费用：此来源只记录令牌，不记录金额；这里不按令牌估算。") } }
            if performance {
                card {
                    Text("成功请求实测性能").font(PFont.titleSmall)
                    note("仅成功代理请求贡献样本；TTFT 和输出速度仅使用成功流式记录。")
                    ForEach([("TTFT","ttft","average_ms"," ms"),("平均耗时","duration","average_ms"," ms"),("输出速度","output_speed","tokens_per_second"," tok/s")], id: \.0) { item in
                        let metric = value["performance"][item.1]
                        Divider(); field(item.0, PocketUsageReadings.decimal(metric[item.2], unit: item.3))
                        note("样本 \(PocketUsageReadings.count(metric["sample_rows"])) 条 · 缺失 \(PocketUsageReadings.count(metric["missing_rows"])) 条 · 无效 \(PocketUsageReadings.count(metric["invalid_rows"])) 条 · 排除 \(PocketUsageReadings.count(metric["excluded_rows"])) 条")
                    }
                    Divider(); note("耗时读取保存的 latency_ms；输出速度为合格样本总输出 / 总生成时间，排除输出少于 100 token 或生成少于 100 ms 的样本。")
                }
            }
        }
    }
    private var coverageContent: some View {
        card {
            Text("记录覆盖").font(PFont.titleSmall)
            note(native ? "只统计这台电脑在运行时观察到、或保留在本机原生历史中的 Codex 用量；更早或已清理的会话不在其中。不与 CC Switch 合计。" : "仅统计保留明细，历史可能不完整；未混加日汇总或其他来源。")
            Divider()
            field("匹配记录", PocketUsageReadings.count(value["matched_rows"]) + " 条")
            if native { field("费用", "未提供") }
            else {
                field("费用已知", PocketUsageReadings.count(value["cost_known_rows"]))
                field("费用缺失", PocketUsageReadings.count(value["cost_missing_rows"]))
                field("费用无效", PocketUsageReadings.count(value["cost_invalid_rows"]))
                field("日汇总表", value["rollups_present"].bool ? "存在，未计入" : "未发现")
            }
            field("无效 token 行", PocketUsageReadings.count(value["token_invalid_rows"]))
            field(native ? "首次记录" : "首次保留记录", PocketUsageReadings.time(value["first_observed_at"], zone: zone))
            field(native ? "最后记录" : "最后保留记录", PocketUsageReadings.time(value["last_observed_at"], zone: zone))
            Divider()
            note(native ? "同一会话的重复上报、历史导入与恢复或分叉继承的部分只计一次。" : "已记录为 0 的费用有 \(PocketUsageReadings.count(value["zero_cost_rows"])) 条，定价状态未知；无法确认免费条数。")
        }
    }
    private func tokenFields(_ tokens: JSON) -> some View {
        ForEach([("输入","fresh_input"),("缓存读","cache_read"),("缓存写","cache_write"),("输出","output")], id: \.0) { pair in field(pair.0, PocketUsageReadings.count(tokens[pair.1])) }
    }
    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content).frame(maxWidth: .infinity, alignment: .leading).padding(14).pocketPanel()
    }
    private func note(_ text: String) -> some View { Text(text).font(PFont.caption).foregroundStyle(PColor.muted).fixedSize(horizontal: false, vertical: true) }
    private func field(_ label: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 16) { Text(label).font(PFont.bodySmall).foregroundStyle(PColor.muted); Spacer(minLength: 0); Text(text).font(PFont.bodySmall).monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled) }
    }
}
