import HanziKit
import XCTest

@MainActor
final class CharactersUITests: XCTestCase {
    func testSeededGridAndSearch() throws {
        let database = try bundledDeck()
        let rows = database.characters(range: 1...31)
        let allCount = database.counts.characters.formatted(.number.locale(Locale(identifier: "en_US")))
        let app = launch(["-seedProgress"])
        openCharacters(in: app)

        assertCount(allCount, in: "All", app: app)
        assertCount("100", in: "Learned", app: app)
        assertCount("50", in: "Learning", app: app)
        assertCount((database.counts.characters - 150).formatted(.number.locale(Locale(identifier: "en_US"))),
                    in: "New", app: app)
        XCTAssertTrue(app.descendants(matching: .any)["Ranks 1 to 100, 60 learned"].exists)
        attach("all", app: app)

        filter("Learned", app: app).tap()
        XCTAssertTrue(cell(rows[0].text, app: app).exists)
        XCTAssertEqual(cell(rows[0].text, app: app).value as? String, "Rank \(rows[0].rank), Learned")
        XCTAssertFalse(cell(rows[20].text, app: app).exists)
        attach("learned", app: app)

        filter("Learning", app: app).tap()
        XCTAssertFalse(cell(rows[0].text, app: app).exists)
        // Learning, review and lapsed cards all show In progress.
        for index in [20, 24, 27] {
            let item = cell(rows[index].text, app: app)
            XCTAssertTrue(item.exists)
            XCTAssertEqual(item.value as? String, "Rank \(rows[index].rank), In progress")
        }
        attach("learning", app: app)

        filter("New", app: app).tap()
        XCTAssertTrue(cell(rows[30].text, app: app).exists)
        XCTAssertEqual(cell(rows[30].text, app: app).value as? String, "Rank \(rows[30].rank), New")
        XCTAssertFalse(cell(rows[20].text, app: app).exists)
        attach("new", app: app)
        cell(rows[30].text, app: app).tap()
        let markKnown = app.buttons["I already know this"]
        XCTAssertTrue(markKnown.waitForExistence(timeout: 5))
        XCTAssertTrue(markKnown.isHittable)
        XCTAssertTrue(app.buttons["Flag this card"].isHittable)
        attach("new-card", app: app)
        app.buttons["Close details"].tap()

        filter("All", app: app).tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("ni")
        let you = cell("你", app: app)
        XCTAssertTrue(you.waitForExistence(timeout: 5))
        XCTAssertFalse(cell(rows[0].text, app: app).exists)
        attach("search", app: app)

        you.tap()
        XCTAssertTrue(app.staticTexts["Character details"].waitForExistence(timeout: 5))
        let ruby = app.descendants(matching: .any)["session-ruby"]
        XCTAssertEqual(ruby.label, "你")
        XCTAssertTrue(app.staticTexts["Rank 4"].exists)
        XCTAssertTrue(app.staticTexts["character-next-review"].label.hasPrefix("Next review: in "))
        XCTAssertFalse(app.buttons["I already know this"].exists)
        XCTAssertFalse(app.buttons["Continue"].exists)
        XCTAssertTrue(app.buttons["Flag this card"].isHittable)
        attach("detail", app: app)
        app.terminate()

        let fresh = launch(["-uiTesting"])
        openCharacters(in: fresh)
        filter("Learned", app: fresh).tap()
        XCTAssertTrue(fresh.staticTexts["No learned characters yet"].waitForExistence(timeout: 5))
        attach("empty-learned", app: fresh)
    }

    func testSearchByMeaningAndCharacter() {
        let app = launch(["-uiTesting"])
        openCharacters(in: app)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("courteous")
        XCTAssertTrue(cell("你", app: app).waitForExistence(timeout: 5))
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "courteous".count))
        search.typeText("的")
        XCTAssertTrue(cell("的", app: app).waitForExistence(timeout: 5))
        XCTAssertFalse(cell("你", app: app).exists)
        search.typeText("qzqzqz")
        XCTAssertTrue(app.staticTexts["No matches"].waitForExistence(timeout: 5))
        attach("no-matches", app: app)
    }

    func testSearchAppliesStatusFilterBeforeResultLimit() throws {
        let query = "a"
        let database = try bundledDeck()
        let unfiltered = database.search(query, kind: .character)
        XCTAssertEqual(unfiltered.count, 100)
        XCTAssertFalse(unfiltered.contains { $0.text == "日" })

        let app = launch(["-seedProgress"])
        openCharacters(in: app)
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText(query)
        let newMatch = cell("阿", app: app)
        XCTAssertTrue(newMatch.waitForExistence(timeout: 5))

        filter("Learning", app: app).tap()
        XCTAssertTrue(cell("啊", app: app).waitForExistence(timeout: 5))
        XCTAssertFalse(newMatch.exists)
        let matchBeyondLimit = cell("日", app: app)
        // Return ends editing and lowers the keyboard, which can cover the short filtered list.
        search.typeKey("\n", modifierFlags: [])
        let results = app.scrollViews["characters-results"]
        // The bundled glosses decide how many seeded matches come first: scroll until it shows.
        // Slow swipes stop without a fling, so a tile cannot pass the viewport between two checks.
        for _ in 0..<12 where !matchBeyondLimit.isHittable {
            results.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(matchBeyondLimit.isHittable)
        XCTAssertEqual(matchBeyondLimit.value as? String, "Rank 104, In progress")

        let last = try XCTUnwrap(database.characters(range: 190...190).first)
        let lastTile = cell(last.text, app: app)
        let study = app.buttons["Study characters"]
        for _ in 0..<12 where !lastTile.exists || lastTile.frame.maxY > study.frame.minY {
            results.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(lastTile.isHittable)
        XCTAssertTrue(results.frame.contains(lastTile.frame))
        XCTAssertLessThanOrEqual(lastTile.frame.maxY, study.frame.minY)
        attach("filtered-search-end", app: app)

        filter("New", app: app).tap()
        XCTAssertTrue(newMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(cell("啊", app: app).exists)
    }

    func testFreshLearnedAndSessionProgress() throws {
        let first = try XCTUnwrap(bundledDeck().characters(range: 1...1).first?.text)
        let app = launch(["-uiTesting"])
        openCharacters(in: app)
        assertCount("0", in: "Learned", app: app)
        filter("Learned", app: app).tap()
        XCTAssertTrue(app.staticTexts["No learned characters yet"].waitForExistence(timeout: 5))

        app.buttons["Study characters"].tap()
        let gotIt = app.buttons["Got it"]
        XCTAssertTrue(gotIt.waitForExistence(timeout: 10))
        let skip = app.buttons["session-skip"]
        let done = app.buttons["Done"]
        for _ in 0..<10 {
            for _ in 0..<10 {
                guard gotIt.exists else { break }
                gotIt.tap()
            }
            XCTAssertTrue(skip.waitForExistence(timeout: 5))
            skip.tap()
            let easy = app.buttons["Easy"]
            XCTAssertTrue(easy.waitForExistence(timeout: 5))
            easy.tap()
            app.buttons["Continue"].tap()
        }
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        let learning = filter("Learning", app: app)
        XCTAssertTrue(learning.waitForExistence(timeout: 5))
        learning.tap()
        XCTAssertTrue(cell(first, app: app).waitForExistence(timeout: 5))
        XCTAssertEqual(cell(first, app: app).value as? String, "Rank 1, In progress")
        assertCount("10", in: "Learning", app: app)
    }

    func testDetailActionsSurviveRelaunch() throws {
        let first = try XCTUnwrap(bundledDeck().characters(range: 1...1).first?.text)
        let app = launch(["-uiTestingPersistent", "-resetStore"])
        openCharacters(in: app)
        let firstCell = cell(first, app: app)
        XCTAssertTrue(firstCell.waitForExistence(timeout: 5))
        firstCell.tap()
        XCTAssertTrue(app.staticTexts["Next review: Not scheduled"].waitForExistence(timeout: 5))
        app.buttons["I already know this"].tap()
        XCTAssertTrue(app.buttons["First quiz queued"].waitForExistence(timeout: 5))
        app.buttons["Flag this card"].tap()
        XCTAssertTrue(app.buttons["Flagged"].waitForExistence(timeout: 5))
        attach("new-detail", app: app)
        app.terminate()

        let reopened = launch(["-uiTestingPersistent"])
        let progress = reopened.descendants(matching: .any)["debug-progress-summary"]
        let saved = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "introduced=0;flags=1;overrides=0"), object: progress
        )
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 5), .completed)
        let start = reopened.buttons["today-start-characters"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        let quiz = reopened.buttons["session-prompt"]
        XCTAssertTrue(quiz.waitForExistence(timeout: 5))
        XCTAssertEqual(quiz.label, first)
        XCTAssertFalse(reopened.buttons["Got it"].exists)
    }

    func testLongExampleWrapsInDetail() throws {
        let item = try XCTUnwrap(bundledDeck().item(ItemID(kind: .character, key: "矶")))
        let example = try XCTUnwrap(item.examples.max { $0.word.count < $1.word.count })
        XCTAssertGreaterThanOrEqual(example.word.count, 7)

        let app = launch(["-uiTesting"])
        openCharacters(in: app)
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText(item.text)
        let character = cell(item.text, app: app)
        XCTAssertTrue(character.waitForExistence(timeout: 5))
        character.tap()

        let scroll = app.scrollViews.firstMatch
        let ruby = app.descendants(matching: .any).matching(identifier: "session-example-word")
            .matching(NSPredicate(format: "label == %@", example.word)).firstMatch
        XCTAssertTrue(ruby.waitForExistence(timeout: 5))
        if !scroll.frame.contains(ruby.frame) { scroll.swipeUp() }
        XCTAssertTrue(scroll.frame.contains(ruby.frame))
        XCTAssertEqual(ruby.value as? String, example.pinyinMarks)
        attach("long-example", app: app)
    }

    func testCaptureTranslatedCharacter() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["HANZI_CHARACTERS_CAPTURE"] == "translations",
            "This capture needs the reviewed translations staged in its simulator build."
        )
        let app = launch(["-seedProgress"])
        openCharacters(in: app)
        let search = app.searchFields.firstMatch
        search.tap()
        let french = "aimer beaucoup"
        search.typeText(french)
        XCTAssertTrue(cell("好", app: app).waitForExistence(timeout: 5))
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: french.count))
        search.typeText("qzqzqz")
        XCTAssertTrue(app.staticTexts["No matches"].waitForExistence(timeout: 5))
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "qzqzqz".count))
        search.typeText("ser aficionado a")
        let good = cell("好", app: app)
        XCTAssertTrue(good.waitForExistence(timeout: 5))
        good.tap()
        let synonyms = app.buttons["Accepted synonyms"]
        if !synonyms.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(synonyms.isHittable)
        synonyms.tap()
        XCTAssertTrue(app.staticTexts["fine, all right, okay, be fond of"].exists)
        let spanish = app.staticTexts["adecuado, de acuerdo, agradable, ser aficionado a"]
        XCTAssertTrue(spanish.waitForExistence(timeout: 5))
        XCTAssertTrue(spanish.isHittable)
        attach("three-languages", app: app)
    }

    func testCaptureLoadError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["HANZI_CHARACTERS_CAPTURE"] == "error",
            "This capture needs a simulator build with an unreadable ranked row."
        )
        let app = launch(["-uiTesting"])
        let tab = app.tabBars.firstMatch.buttons["Characters"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        let retry = app.buttons["Try Again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Couldn’t load characters"].exists)
        XCTAssertTrue(retry.isHittable)
        attach("error", app: app)
    }

    private func bundledDeck() throws -> ContentStore {
        let bundle = Bundle(for: CharactersUITests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "content", withExtension: "sqlite"))
        return try ContentStore(path: url.path)
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    private func openCharacters(in app: XCUIApplication) {
        let tab = app.tabBars.firstMatch.buttons["Characters"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        XCTAssertTrue(filter("All", app: app).waitForExistence(timeout: 10))
    }

    private func filter(_ name: String, app: XCUIApplication) -> XCUIElement {
        app.buttons["characters-filter-\(name.lowercased())"]
    }

    private func assertCount(_ count: String, in name: String, app: XCUIApplication) {
        let segment = filter(name, app: app)
        XCTAssertEqual(segment.value as? String, count, name)
    }

    private func cell(_ text: String, app: XCUIApplication) -> XCUIElement {
        app.buttons["character-\(text)"]
    }

    private func attach(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
