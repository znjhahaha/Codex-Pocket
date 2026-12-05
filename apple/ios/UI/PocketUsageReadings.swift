import Foundation
import PocketCore

enum PocketUsageReadings {
    static func number(_ value: JSON) -> Double? {
        switch value {
        case .integer(let n): return Double(n)
        case .unsigned(let n): return Double(n)
        case .number(let n): return n.isFinite ? n : nil
        default: return nil
        }
    }
    static func count(_ value: JSON) -> String {
        switch value {
        case .integer(let n): return n.formatted()
        case .unsigned(let n): return n.formatted()
        default: return "—"
        }
    }
    static func compact(_ value: JSON) -> String {
        guard let n = number(value) else { return "—" }
        let scale: (Double, String) = n >= 1_000_000_000 ? (1_000_000_000, "B") : n >= 1_000_000 ? (1_000_000, "M") : n >= 1_000 ? (1_000, "K") : (1, "")
        return scale.0 == 1 ? count(value) : String(format: "%.1f", n / scale.0).replacingOccurrences(of: ".0", with: "") + scale.1
    }
    static func percent(_ value: Double?, _ total: Double?) -> String {
        guard let value, let total, total > 0 else { return "—" }
        return String(format: "%.1f%%", value * 100 / total)
    }
    static func decimal(_ value: JSON, unit: String = "") -> String {
        guard let value = number(value) else { return "未记录" }
        return value.formatted(.number.precision(.fractionLength(0...2))) + unit
    }
    static func time(_ value: JSON, zone: String) -> String {
        guard let n = number(value) else { return "未知" }
        let formatter = DateFormatter(); formatter.timeZone = TimeZone(identifier: zone); formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: n))
    }
}
