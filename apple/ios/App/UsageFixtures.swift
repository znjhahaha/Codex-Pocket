#if DEBUG
import Foundation
import PocketCore

extension PocketModel {
    /// Same native-ledger records as Android UsageNativeSourceTest, only on explicit UI-test launch.
    func usageFixtureReply(_ method: String, params: JSON) throws -> JSON? {
        guard testFixture, ProcessInfo.processInfo.arguments.contains("--usage-fixture"), method == "usage/v2/read" else { return nil }
        var raw = try JSON(text: #"{"schema":2,"source":"native_codex","query":{},"result":{"availability":"ready","coverage":{"scope":"native_ledger","complete":false,"matched_rows":1280,"first_observed_at":0,"last_observed_at":0,"rollups_present":false,"rollups_included":false,"cost_known_rows":0,"cost_missing_rows":1280,"cost_invalid_rows":0,"zero_cost_rows":0,"token_invalid_rows":0,"confirmed_free_rows":null,"zero_cost_interpretation":"cost_not_provided","sessions":1,"unanchored_rows":0,"inherited_rows":2,"history_import":{"state":"complete","complete":true}},"source":{"kind":"native_codex","table":"native_usage_events","app_type":"codex","data_source":null,"schema_version":1},"capabilities":{"cost":false,"performance":false,"status":false,"providers":true,"models":true,"sessions":true,"requests":true},"errors":[{"code":"cost_not_provided","message":"Native Codex usage carries no cost evidence; cost amounts are not provided."},{"code":"incomplete_coverage","message":"Only usage the agent observed live or found in retained native history is counted."}],"data":{"totals":{"requests":1280,"success":null,"errors":null,"tokens":{"fresh_input":1200,"cache_read":8000,"cache_write":0,"output":640,"total":9840,"invalid_rows":0,"reasoning_output":210},"costs":null,"performance":null},"trend":[],"provider_groups":{"items":[{"provider_id":"openai","app_type":"codex","name":null,"totals":{"requests":1280,"success":null,"errors":null,"tokens":{"fresh_input":1200,"cache_read":8000,"cache_write":0,"output":640,"total":9840,"invalid_rows":0,"reasoning_output":210},"costs":null,"performance":null}}],"offset":0,"limit":50,"total_groups":1,"has_more":false},"model_groups":{"items":[{"model":"gpt-5.2-codex","totals":{"requests":1280,"success":null,"errors":null,"tokens":{"fresh_input":1200,"cache_read":8000,"cache_write":0,"output":640,"total":9840,"invalid_rows":0,"reasoning_output":210},"costs":null,"performance":null}}],"offset":0,"limit":50,"total_groups":1,"has_more":false},"session_groups":{"items":[{"session_id":"01a1e7c0-9589-72b0-b1d0-0d58957e18f9","title":null,"totals":{"requests":1280,"success":null,"errors":null,"tokens":{"fresh_input":1200,"cache_read":8000,"cache_write":0,"output":640,"total":9840,"invalid_rows":0,"reasoning_output":210},"costs":null,"performance":null}}],"offset":0,"limit":50,"total_groups":1,"has_more":false},"recent_requests":{"items":[{"request_id":"41","created_at":0,"provider_id":"openai","provider_name":null,"model":"gpt-5.2-codex","session_id":"01a1e7c0-9589-72b0-b1d0-0d58957e18f9","session_title":null,"turn_id":"turn-7","observed_by":"live","status_code":null,"tokens":{"fresh_input":400,"cache_read":2600,"cache_write":0,"output":210,"total":3210,"invalid_rows":0,"reasoning_output":70},"cost_usd":null,"ttft_ms":null,"latency_ms":null,"tokens_per_second":null}],"limit":50,"has_more":false,"next_cursor":null}}},"cache":{"state":"fresh","sampled_at":0,"age_seconds":0,"ttl_seconds":60,"stale_reason":null}}"#)
        let query = params["query"], edges = query["bucket_edges"].array
        raw["query"] = query
        var result = raw["result"], data = result["data"]
        data["trend"] = .array(zip(edges, edges.dropFirst()).map { first, last in
            ["start_at": first, "end_at": last, "totals": data["totals"]]
        })
        var requests = data["recent_requests"], rows = requests["items"].array
        if !rows.isEmpty { rows[0]["created_at"] = .integer((edges.first?.int ?? 0) + 60) }
        requests["items"] = .array(rows); data["recent_requests"] = requests; result["data"] = data
        raw["result"] = result; raw["cache"] = ["state":"fresh", "sampled_at":.integer(Int64(Date().timeIntervalSince1970))]
        return raw
    }
}
#endif
