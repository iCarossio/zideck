import SwiftUI
import XCTest
@testable import Hanzi

final class PlaceholderTests: XCTestCase {
    func testAppHostsUnitTests() {
        XCTAssertEqual(Bundle.main.bundleIdentifier, "tech.escape.hanzi")
    }

    func testSessionMotionResolvesStandardAndReducedEffects() {
        let cases: [(Motion, Animation, Motion.Resolved.Effect)] = [
            (.gradePress, .easeOut(duration: 0.10), .scale(0.96)),
            (.cardExit, .easeInOut(duration: 0.15), .crossfade),
            (.cardArrival, .easeInOut(duration: 0.15), .crossfade),
            (.flip, .smooth(duration: 0.35), .rotation),
            (.progress, .easeInOut(duration: 0.25), .width),
            (.summary, .easeOut(duration: 0.30), .slide(CGSize(width: 0, height: 12))),
        ]
        let crossfade = Motion.Resolved(animation: .easeInOut(duration: 0.15), effect: .crossfade)
        XCTAssertEqual(cases.map { $0.0 }, Motion.allCases)
        for (motion, animation, effect) in cases {
            XCTAssertEqual(motion.resolve(reduceMotion: false), .init(animation: animation, effect: effect), "\(motion)")
            XCTAssertEqual(motion.resolve(reduceMotion: true), crossfade, "\(motion)")
        }
    }
}
