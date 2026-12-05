import XCTest
import PocketCore
@testable import CodexPocket

final class UsageFilterTests: XCTestCase {
    func testMissingAndFullWidthCountersKeepTheirMeaning() throws {
        XCTAssertEqual(PocketUsageReadings.count(.null), "—")
        XCTAssertEqual(PocketUsageReadings.count(0), "0")
        XCTAssertEqual(PocketUsageReadings.count(.unsigned(UInt64.max)), UInt64.max.formatted())
        XCTAssertGreaterThan(try XCTUnwrap(PocketUsageReadings.number(.unsigned(UInt64.max))), Double(Int64.max))
    }
    func testDSTKeepsLocalDayEdgesInsteadOfFixed24HourDays() throws {
        var filter = PocketUsageFilter(); filter.zone = "America/New_York"; filter.start = "2026-03-07"; filter.end = "2026-03-09"
        let query = try XCTUnwrap(filter.query(native: false))
        let edges = query["bucket_edges"].array.map(\.int)
        XCTAssertEqual(zip(edges, edges.dropFirst()).map { $1 - $0 }, [86400,82800,86400])
    }
    func testNativeFiltersRejectForeignLedgerDimensionsAndInvalidDates() {
        var filter = PocketUsageFilter(); filter.app = "claude"
        XCTAssertNil(filter.query(native: true)); XCTAssertNotNil(filter.query(native: false))
        filter.app = "codex"; filter.start = "2026-02-30"
        XCTAssertNil(filter.query(native: false))
        filter.start = "2026-01-01"; filter.end = "2026-02-01"
        XCTAssertNil(filter.query(native: false))
    }
}
