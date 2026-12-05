import Foundation
import PocketCore

/// Android's schedule form uses date/time text fields. Unedited text must retain
/// the original instant, including milliseconds and an expired one-shot time.
enum AssistantScheduleFields {
    private static func formatter(_ pattern: String, zone: String) -> DateFormatter {
        let result = DateFormatter(); result.locale = Locale(identifier: "en_US_POSIX")
        result.calendar = Calendar(identifier: .gregorian); result.timeZone = TimeZone(identifier: zone) ?? .current
        result.dateFormat = pattern; result.isLenient = false
        return result
    }
    static func date(_ draft: AssistantScheduleDraft) -> String { formatter("yyyy-MM-dd", zone: draft.zone).string(from: draft.date) }
    static func time(_ draft: AssistantScheduleDraft) -> String { formatter("HH:mm", zone: draft.zone).string(from: draft.date) }
    static func applying(to draft: AssistantScheduleDraft, original: AssistantScheduleDraft, date: String, time: String, interval: String) throws -> AssistantScheduleDraft {
        var result = draft
        guard TimeZone(identifier: draft.zone) != nil else { throw PocketError.unavailable("请输入有效时区。") }
        if draft.kind == "Interval" {
            guard let minutes = Int(interval), (1...527040).contains(minutes) else { throw PocketError.unavailable("请输入 1 到 527040 之间的间隔分钟数。") }
            result.interval = minutes
            return result
        }
        if date == Self.date(original), time == Self.time(original), draft.zone == original.zone {
            result.date = original.date
            return result
        }
        let source = date + " " + time, format = formatter("yyyy-MM-dd HH:mm", zone: draft.zone)
        guard let parsed = format.date(from: source), format.string(from: parsed) == source else {
            throw PocketError.unavailable("请输入有效日期和时间，格式为 YYYY-MM-DD 和 HH:mm。")
        }
        result.date = parsed
        return result
    }
    static func label(_ schedule: JSON) -> String {
        let kind = schedule["spec"]["kind"], zone = schedule["spec"]["zone"]["name"].string
        if !kind["Once"].isNull { return "一次 · " + assistantScheduleDate(kind["Once"]["at_ms"], zone: zone) }
        if !kind["Daily"].isNull { return String(format: "每天 · %02d:%02d", kind["Daily"]["hour"].int, kind["Daily"]["minute"].int) }
        if !kind["Weekly"].isNull {
            let days = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"], index = Int(kind["Weekly"]["weekday"].int)
            return (days.indices.contains(index) ? days[index] : "星期待确认") + String(format: " · %02d:%02d", kind["Weekly"]["hour"].int, kind["Weekly"]["minute"].int)
        }
        if !kind["Interval"].isNull {
            let millis = kind["Interval"]["every_ms"].int
            return millis >= 60000 ? "每 \(millis / 60000) 分钟" : "每 \(millis / 1000) 秒"
        }
        return "定时类型待确认"
    }
}
