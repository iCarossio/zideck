import Foundation
import XCTest
@testable import HanziKit

final class CharacterPartsTests: XCTestCase {
    private func repoPartsPath() -> String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // HanziKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // HanziKit
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("Content/parts.sqlite")
            .path
    }

    func testPartsAndMeaningsFromBundledDatabase() async throws {
        let store = try PartsStore(path: repoPartsPath())

        let shi = try await store.parts(of: "什")
        XCTAssertEqual(shi.map(\.part), ["亻", "十"])
        XCTAssertTrue(try XCTUnwrap(shi.first).meaning.contains("person"))
        XCTAssertTrue(try XCTUnwrap(shi.last).meaning.contains("ten"))

        let sheng = try await store.parts(of: "生")
        XCTAssertEqual(sheng.map(\.part), ["一", "土"])

        let yi = try await store.parts(of: "一")
        XCTAssertEqual(yi.map(\.part), ["一"])
        XCTAssertTrue(try XCTUnwrap(yi.first).meaning.hasPrefix("ideograph: "))

        let lin = try await store.meaning(of: "啉")
        XCTAssertEqual(lin, "stupid; slow")
        let unknownParts = try await store.parts(of: "A")
        XCTAssertEqual(unknownParts, [])
        let unknownMeaning = try await store.meaning(of: "A")
        XCTAssertNil(unknownMeaning)
    }
}
