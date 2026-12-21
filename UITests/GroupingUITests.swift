import HanziKit
import XCTest

/// K3: Show pinyin hides every ruby line after a cold launch, on the detail sheets and the study back. The
/// pinyin-on captures show grouped words; the pinyin-off captures have Group words off too.
@MainActor
final class GroupingUITests: XCTestCase {
    func testShowPinyinAppliesToCardBackAfterColdLaunch() async throws {
        let app = launch(["-uiTestingPersistent", "-resetStore"])
        let word = try await prepareFirstWordSession(in: app)
        assertRuby(shown: true, in: app)
        try assertStudyBack(of: word, shown: true, in: app)
        tap("Close session", in: app)
        app.terminate()
        // A due character tests the disclosure separately from the fresh word session.
        let store = try qaProgressStore()
        try await store.save(state: CardState(item: ItemID(kind: .character, key: "学"), status: .review,
                                              stability: 3, difficulty: 5, reps: 1))
        app.launch()
        assertCharacterStudyBack(shown: true, in: app)

        openTab("Settings", in: app)
        // Both off is the layout with the least room: every word still keeps its own touch target.
        for identifier in ["settings-show-pinyin", "settings-group-words"] {
            let toggle = app.switches[identifier]
            XCTAssertTrue(toggle.waitForExistence(timeout: 10))
            XCTAssertEqual(toggle.value as? String, "1")
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            waitForValue("0", in: toggle)
        }
        app.terminate()

        let reopened = launch(["-uiTestingPersistent"])
        assertRuby(shown: false, in: reopened)
        try assertStudyBack(of: word, shown: false, in: reopened)
        tap("Close session", in: reopened)
        assertCharacterStudyBack(shown: false, in: reopened)
    }

    /// Studies the word and answers its meaning wrongly, so the study back shows its ruby and every kept
    /// action: I was right, Flag this card and Continue.
    private func assertStudyBack(of word: Item, shown: Bool, in app: XCUIApplication) throws {
        openTab("Words", in: app)
        tap("Study words", in: app)
        let prompt = app.buttons["session-prompt"]
        let introduction = app.buttons["Got it"]
        let started = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in prompt.exists || introduction.exists }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [started], timeout: 10), .completed)
        // The first study introduces the word; after that it goes straight to its quiz.
        if introduction.exists { introduction.tap() }
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertEqual(prompt.label, word.text)
        let standard = try XCTUnwrap(word.pronunciations.first { $0.variety == .standard })
        let pinyin = app.textFields["session-pinyin"]
        pinyin.tap()
        pinyin.typeText(standard.pinyin + "\n")
        app.textFields["session-meaning"].typeText("volcano\n")

        let reading = element("session-ruby", in: app)
        XCTAssertTrue(reading.waitForExistence(timeout: 5))
        XCTAssertEqual((reading.value as? String ?? "").isEmpty, !shown)
        let sentence = element("session-sentence", in: app)
        if word.sentence != nil {
            XCTAssertTrue(sentence.waitForExistence(timeout: 5))
            XCTAssertEqual((sentence.value as? String ?? "").isEmpty, !shown)
        }
        XCTAssertEqual(element("tone-colour-key", in: app).exists, shown)
        for action in ["I was right", "Flag this card", "Continue"] {
            XCTAssertTrue(app.buttons[action].waitForExistence(timeout: 5), action)
            XCTAssertTrue(app.buttons[action].isHittable, action)
        }
        attach("study-back-\(shown ? "pinyin-on" : "pinyin-off")", in: app)
    }

    private func assertCharacterStudyBack(shown: Bool, in app: XCUIApplication) {
        openTab("Characters", in: app)
        tap("Study characters", in: app)
        tap("session-skip", in: app)
        let disclosure = app.buttons["session-common-words"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
        XCTAssertEqual(disclosure.value as? String, "Collapsed")
        let examples = app.descendants(matching: .any).matching(identifier: "session-example-word")
        XCTAssertFalse(examples.firstMatch.exists)
        attach("character-study-collapsed-\(shown ? "pinyin-on" : "pinyin-off")", in: app)
        let progress = app.staticTexts["session-progress"].label
        disclosure.tap()
        XCTAssertTrue(examples.firstMatch.waitForExistence(timeout: 5))
        for ruby in examples.allElementsBoundByIndex {
            XCTAssertEqual((ruby.value as? String ?? "").isEmpty, !shown, ruby.label)
        }
        XCTAssertEqual(disclosure.value as? String, "Expanded")
        XCTAssertEqual(app.staticTexts["session-progress"].label, progress)
        attach("character-study-expanded-\(shown ? "pinyin-on" : "pinyin-off")", in: app)
        tap("Close session", in: app)
    }

    private func tap(_ name: String, in app: XCUIApplication) {
        let button = app.buttons[name]
        XCTAssertTrue(button.waitForExistence(timeout: 10), name)
        button.tap()
    }

    /// Opens 学生, whose sentence is 她是学生。, and the character 学 with its common words. Each ruby keeps
    /// its characters as the label; its value is the pinyin drawn above them.
    private func assertRuby(shown: Bool, in app: XCUIApplication) {
        let suffix = shown ? "pinyin-on" : "pinyin-off"
        openTab("Words", in: app)
        search("学生", in: app)
        let word = app.buttons["word-学生"]
        XCTAssertTrue(word.waitForExistence(timeout: 10))
        word.tap()
        XCTAssertTrue(app.staticTexts["Word details"].waitForExistence(timeout: 5))

        let reading = element("session-ruby", in: app)
        XCTAssertTrue(reading.waitForExistence(timeout: 5))
        XCTAssertEqual(reading.label, "学生")
        let sentence = element("session-sentence", in: app)
        XCTAssertTrue(sentence.waitForExistence(timeout: 5))
        XCTAssertEqual(sentence.label, "她是学生。")
        for ruby in [reading, sentence] {
            XCTAssertEqual((ruby.value as? String ?? "").isEmpty, !shown, ruby.label)
        }
        XCTAssertEqual(element("tone-colour-key", in: app).exists, shown)
        attach("word-back-\(suffix)", in: app)
        app.buttons["Close details"].tap()
        endSearch(in: app)

        openTab("Characters", in: app)
        search("学", in: app)
        let character = app.buttons["character-学"]
        XCTAssertTrue(character.waitForExistence(timeout: 10))
        character.tap()
        let examples = app.descendants(matching: .any).matching(identifier: "session-example-word")
        XCTAssertTrue(examples.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual((element("session-ruby", in: app).value as? String ?? "").isEmpty, !shown)
        for ruby in examples.allElementsBoundByIndex {
            XCTAssertEqual((ruby.value as? String ?? "").isEmpty, !shown, ruby.label)
        }
        attach("character-back-\(suffix)", in: app)
        app.buttons["Close details"].tap()
        endSearch(in: app)
    }

    /// An active search keeps the keyboard up over the tab bar.
    private func endSearch(in app: XCUIApplication) {
        let close = app.buttons["Close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    private func openTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.firstMatch.buttons[name]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
    }

    private func search(_ term: String, in app: XCUIApplication) {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        if let current = field.value as? String, !current.isEmpty, current != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        field.typeText(term)
    }

    private func waitForValue(_ value: String, in element: XCUIElement) {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 10), .completed, element.debugDescription)
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier]
    }

    private func attach(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
