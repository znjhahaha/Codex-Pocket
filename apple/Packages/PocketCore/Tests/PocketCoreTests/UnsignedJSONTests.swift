import XCTest
@testable import PocketCore

final class UnsignedJSONTests: XCTestCase {
    func testFullWidthUsageCountersRoundTripWithoutDoubleRounding() throws {
        let text = "{\"tokens\":18446744073709551615,\"normal\":42}"
        let value = try JSON(text: text)
        XCTAssertEqual(value["tokens"], .unsigned(UInt64.max))
        XCTAssertEqual(value["normal"], .integer(42))
        XCTAssertTrue(try value.encoded().contains("18446744073709551615"))
        XCTAssertEqual(try JSON(text: value.encoded()), value)
    }
}
