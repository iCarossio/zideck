import XCTest

final class PlaceholderTests: XCTestCase {
    func testAppHostsUnitTests() {
        XCTAssertEqual(Bundle.main.bundleIdentifier, "tech.escape.hanzi")
    }
}
