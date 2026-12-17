import HanziKit
import XCTest

@MainActor
final class FinalQAUITests: XCTestCase {
    func testCompletesUnlockedWordSession() throws {
        continueAfterFailure = false
        let app = launch()
        let word = try unlockOneWord(in: app)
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

        tap("Easy", in: app)
        tap("Continue", in: app)
        XCTAssertTrue(app.staticTexts["Session complete"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["session-summary-new"].value as? String, "1")
        XCTAssertEqual(app.staticTexts["session-summary-reviewed"].value as? String, "1")
        attach("final-qa-word-end", in: app)
        tap("Done", in: app)
    }

    func testAlreadyKnownOverrideAndFlagSurviveRelaunch() throws {
        continueAfterFailure = false
        let app = launch()
        let word = try unlockOneWord(in: app)
        tap("words-filter-new", in: app)
        tap("word-\(word.text)", in: app)
        tap("I already know this", in: app)
        XCTAssertTrue(app.buttons["First quiz queued"].waitForExistence(timeout: 5))
        tap("Flag this card", in: app)
        XCTAssertTrue(app.buttons["Flagged"].waitForExistence(timeout: 5))
        attach("final-qa-known-and-flagged", in: app)
        app.terminate()

        let reopened = launch(reset: false)
        assertProgress("introduced=3;flags=1;overrides=0", in: reopened)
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
        tap("Good", in: reopened)
        tap("Continue", in: reopened)
        XCTAssertTrue(reopened.staticTexts["Session complete"].waitForExistence(timeout: 10))
        reopened.terminate()

        let reviewed = launch(reset: false)
        assertProgress("introduced=4;flags=1;overrides=1", in: reviewed)
        openTab("Words", in: reviewed)
        tap("words-filter-learning", in: reviewed)
        tap("word-\(word.text)", in: reviewed)
        let nextReview = reviewed.staticTexts["word-next-review"]
        XCTAssertTrue(nextReview.waitForExistence(timeout: 5))
        XCTAssertTrue(nextReview.label.hasPrefix("Next review: "), nextReview.label)
        XCTAssertNotEqual(nextReview.label, "Next review: Due now")
        XCTAssertNotEqual(nextReview.label, "Next review: Not scheduled")
    }

    private func launch(reset: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingPersistent", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if reset { app.launchArguments.append("-resetStore") }
        app.launch()
        return app
    }

    private func unlockOneWord(in app: XCUIApplication) throws -> Item {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "content", withExtension: "sqlite"))
        let content = try ContentStore(path: url.path)
        let prerequisites = content.characters(range: 1...3)
        let introduced = Set(prerequisites.map(\.id))
        let unlocked = content.words(range: 1...content.counts.words).filter {
            content.characterIDs(ofWord: $0.id).isSubset(of: introduced)
        }
        XCTAssertEqual(unlocked.count, 1)
        let word = try XCTUnwrap(unlocked.first.flatMap { content.item($0.id) })

        openTab("Characters", in: app)
        tap("Study characters", in: app)
        let ruby = app.descendants(matching: .any)["session-ruby"]
        for (index, row) in prerequisites.enumerated() {
            let presented = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", row.text),
                                                       object: ruby)
            XCTAssertEqual(XCTWaiter.wait(for: [presented], timeout: 10), .completed)
            if index < prerequisites.count - 1 { tap("Got it", in: app) }
        }
        tap("Close session", in: app)
        openTab("Words", in: app)
        let new = app.buttons["words-filter-new"]
        let available = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: new)
        XCTAssertEqual(XCTWaiter.wait(for: [available], timeout: 10), .completed)
        return word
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
