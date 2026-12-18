import Foundation
import XCTest
@testable import HanziKit

final class PartOfSpeechTests: XCTestCase {
    func testPartOfSpeechFromBundledDatabase() async throws {
        let databaseURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // HanziKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // HanziKit
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("Content/parts.sqlite")
        let store = try PartsStore(path: databaseURL.path)
        let cases: [(String, String?)] = [
            ("什么", "pronoun"),
            ("学生", "noun"),
            ("好", "adjective"),
            ("A", nil),
        ]
        for (text, expected) in cases {
            let tag = try await store.partOfSpeech(of: text)
            XCTAssertEqual(tag, expected, text)
        }
    }
}
