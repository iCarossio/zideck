import HanziKit
import XCTest

final class SmokeUITests: XCTestCase {
    @MainActor
    func testTabsShowBundledCounts() throws {
        let bundle = Bundle(for: SmokeUITests.self)
        let database = try XCTUnwrap(bundle.url(forResource: "content", withExtension: "sqlite"))
        let counts = try ContentStore(path: database.path).counts
        let locale = Locale(identifier: "en_US")
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-AppleLanguages", "(en)", "-AppleLocale", locale.identifier]
        continueAfterFailure = false
        app.launch()

        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10))
        for title in ["Today", "Characters", "Words", "Settings"] {
            XCTAssertTrue(tabBar.buttons[title].exists)
        }

        let progress = app.descendants(matching: .any)["debug-progress-summary"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        let emptyProgress = NSPredicate(format: "value == %@", "introduced=0;flags=0;overrides=0")
        let summary = XCTNSPredicateExpectation(predicate: emptyProgress, object: progress)
        XCTAssertEqual(XCTWaiter.wait(for: [summary], timeout: 5), .completed)
        XCTAssertTrue(app.descendants(matching: .any)["debug-audio-state"].exists)

        let cards = counts.characters + counts.wordCards
        let screens: [(String, Int?)] = [
            ("Today", nil), ("Characters", counts.characters), ("Words", counts.words), ("Settings", cards)
        ]
        for (title, count) in screens {
            let tab = tabBar.buttons[title]
            if !tab.isSelected {
                tab.tap()
            }
            XCTAssertTrue(tab.isSelected)
            XCTAssertTrue(app.staticTexts[title].exists)
            if let count {
                let expected = count.formatted(.number.locale(locale))
                if title == "Settings" {
                    // About exposes the title and count together in the row's accessibility label.
                    let rowPrefix = "Cards offline, "
                    let offline = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", rowPrefix)).firstMatch
                    let list = app.collectionViews.firstMatch
                    for _ in 0..<8 {
                        if offline.exists && offline.frame.maxY <= tabBar.frame.minY { break }
                        list.swipeUp()
                    }
                    XCTAssertTrue(offline.exists)
                    XCTAssertEqual(offline.label, rowPrefix + expected)
                } else {
                    XCTAssertTrue(app.staticTexts[expected].waitForExistence(timeout: 5), title)
                }
            } else {
                XCTAssertTrue(app.buttons["today-start-characters"].waitForExistence(timeout: 5))
            }
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = title.lowercased()
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
    }
}
