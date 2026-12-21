import HanziKit
import XCTest

@MainActor
final class FinalQAUITests: XCTestCase {
    func testCompletesUnlockedWordSession() async throws {
        continueAfterFailure = false
        let app = launch()
        let word = try await prepareFirstWordSession(in: app)
        assertProgress("introduced=0;flags=0;overrides=0", in: app)
        tap("Study words", in: app)

        let ruby = app.descendants(matching: .any)["session-ruby"]
        XCTAssertTrue(ruby.waitForExistence(timeout: 10))
        XCTAssertEqual(ruby.label, word.text)
        tap("Got it", in: app)
        try typeAnswer(for: word, in: app)

        let meaning = app.descendants(matching: .any)["session-meaning-verdict"]
        XCTAssertTrue(meaning.waitForExistence(timeout: 5))
        XCTAssertTrue(meaning.label.contains("Correct"), meaning.label)
        let pinyin = app.descendants(matching: .any)["session-pinyin-verdict"]
        XCTAssertTrue(pinyin.label.contains("Correct"), pinyin.label)
        let sentence = try XCTUnwrap(word.sentence)
        let sentenceRuby = app.descendants(matching: .any)["session-sentence"]
        let scroll = app.scrollViews.firstMatch
        XCTAssertEqual(ruby.label, word.text)
        XCTAssertFalse((ruby.value as? String ?? "").isEmpty)
        XCTAssertTrue(scroll.frame.contains(ruby.frame), ruby.label)

        XCTAssertTrue(sentenceRuby.exists)
        XCTAssertEqual(sentenceRuby.label, sentence.hanzi)
        let english = app.staticTexts[try XCTUnwrap(sentence.translations[.en])]
        XCTAssertTrue(english.exists)
        if !scroll.frame.contains(sentenceRuby.frame.union(english.frame)) {
            attach("final-qa-word-back-heading", in: app)
            for _ in 0..<3 where !scroll.frame.contains(sentenceRuby.frame.union(english.frame)) {
                scroll.swipeUp()
            }
        }
        XCTAssertTrue(scroll.frame.contains(sentenceRuby.frame), sentenceRuby.label)
        XCTAssertTrue(scroll.frame.contains(english.frame), english.label)
        attach("final-qa-word-back", in: app)

        assertGrades(in: app)
        tap("Easy", in: app)
        tap("Continue", in: app)
        XCTAssertTrue(app.staticTexts["Session complete"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["session-summary-new"].value as? String, "1")
        XCTAssertEqual(app.staticTexts["session-summary-reviewed"].value as? String, "1")
        attach("final-qa-word-end", in: app)
        tap("Done", in: app)
        try await assertStoredGrade(.easy, for: word)
    }

    func testAlreadyKnownOverrideAndFlagSurviveRelaunch() async throws {
        continueAfterFailure = false
        let app = launch()
        let word = try await prepareFirstWordSession(in: app)
        assertProgress("introduced=0;flags=0;overrides=0", in: app)
        tap("words-filter-new", in: app)
        tap("word-\(word.text)", in: app)
        tap("I already know this", in: app)
        XCTAssertTrue(app.staticTexts["First quiz queued"].waitForExistence(timeout: 5))
        tap("Flag this card", in: app)
        XCTAssertTrue(app.buttons["Flagged"].waitForExistence(timeout: 5))
        attach("final-qa-known-and-flagged", in: app)
        app.terminate()

        let reopened = launch(reset: false)
        assertProgress("introduced=0;flags=1;overrides=0", in: reopened)
        openTab("Words", in: reopened)
        tap("Study words", in: reopened)
        // A persisted known card goes straight to its first quiz after relaunch.
        try typeAnswer(for: word, meaning: "volcano", in: reopened)
        let verdict = reopened.descendants(matching: .any)["session-meaning-verdict"]
        XCTAssertTrue(verdict.waitForExistence(timeout: 5))
        XCTAssertFalse(verdict.label.contains("Correct"), verdict.label)
        tap("I was right", in: reopened)
        XCTAssertTrue(verdict.label.contains("Correct"), verdict.label)
        attach("final-qa-override", in: reopened)
        assertGrades(in: reopened)
        tap("Good", in: reopened)
        tap("Continue", in: reopened)
        XCTAssertTrue(reopened.staticTexts["Session complete"].waitForExistence(timeout: 10))
        reopened.terminate()

        let reviewed = launch(reset: false)
        assertProgress("introduced=1;flags=1;overrides=1", in: reviewed)
        openTab("Words", in: reviewed)
        tap("words-filter-learning", in: reviewed)
        tap("word-\(word.text)", in: reviewed)
        let nextReview = reviewed.staticTexts["next-review"]
        XCTAssertTrue(nextReview.waitForExistence(timeout: 5))
        XCTAssertEqual(nextReview.label, "Thu 18 Dec · in 3 days")
        try await assertStoredGrade(.good, for: word)
    }

    private func launch(reset: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingPersistent", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if reset { app.launchArguments.append("-resetStore") }
        app.launch()
        return app
    }

    private func assertGrades(in app: XCUIApplication) {
        for title in ["Again", "Hard", "Good", "Easy"] {
            let grade = app.buttons[title]
            XCTAssertTrue(grade.isHittable, title)
            XCTAssertEqual(grade.label, title)
            XCTAssertEqual(grade.value as? String ?? "", "")
        }
    }

    private func assertStoredGrade(_ rating: Rating, for word: Item) async throws {
        let store = try qaProgressStore()
        let logs = try await qaReviewLog(in: store)
        XCTAssertEqual(logs.map(\.item), [word.id])
        XCTAssertEqual(logs.map(\.rating), [rating])
        let characters = try await store.states(kind: .character)
        XCTAssertTrue(characters.isEmpty)
    }

    private func typeAnswer(for word: Item, meaning: String? = nil, in app: XCUIApplication) throws {
        let prompt = app.buttons["session-prompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertEqual(prompt.label, word.text)
        let standard = try XCTUnwrap(word.pronunciations.first { $0.variety == .standard })
        let answer = try meaning ?? XCTUnwrap(word.glosses.first { $0.lang == .en && $0.isPrimary }?.text)
        let pinyin = app.textFields["session-pinyin"]
        pinyin.tap()
        pinyin.typeText(standard.pinyin + "\n")
        app.textFields["session-meaning"].typeText(answer + "\n")
    }

    private func openTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.firstMatch.buttons[name]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
    }

    private func tap(_ name: String, in app: XCUIApplication) {
        let button = app.buttons[name]
        XCTAssertTrue(button.waitForExistence(timeout: 10), name)
        button.tap()
    }

    private func assertProgress(_ summary: String, in app: XCUIApplication) {
        let state = app.descendants(matching: .any)["debug-progress-summary"]
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", summary), object: state)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 10), .completed, "\(state.value ?? "<none>")")
    }

    private func attach(_ name: String, in app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

/// Give a fresh learner one new word and no new characters so the entire first word session can complete.
@MainActor
func prepareFirstWordSession(in app: XCUIApplication) async throws -> Item {
    let url = try XCTUnwrap(Bundle(for: FinalQAUITests.self).url(forResource: "content", withExtension: "sqlite"))
    let content = try ContentStore(path: url.path)
    let first = try XCTUnwrap(content.words(range: 1...content.counts.words).first)
    let word = try XCTUnwrap(content.item(first.id))
    XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
    app.terminate()
    let store = try qaProgressStore()
    try await store.save(settings: UserSettings(newCharactersPerDay: 0, newWordsPerDay: 1))
    app.launchArguments.removeAll { $0 == "-resetStore" }
    app.launch()
    XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.staticTexts["today-words-new"].value as? String, "1")
    XCTAssertFalse(app.buttons["today-start-characters"].isEnabled)
    app.tabBars.firstMatch.buttons["Words"].tap()
    let new = app.buttons["words-filter-new"]
    XCTAssertTrue(new.waitForExistence(timeout: 10))
    XCTAssertEqual((new.value as? String)?.filter(\.isNumber), String(content.counts.wordCards))
    return word
}
