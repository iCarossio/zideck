import HanziKit
import XCTest

@MainActor
final class EndToEndUITests: XCTestCase {
    private struct Recorded {
        let character: String
        let pinyin: String
        let meaning: String
    }

    func testCharacterDaySurvivesRelaunch() throws {
        continueAfterFailure = false
        let content = try bundledContent()
        var app = launch(reset: true)
        startCharacters(in: app)

        var answers: [String: Recorded] = [:]
        var order: [String] = []
        var overrode = false
        var relaunched = false
        var resumedAnswer = false
        var sawEnd = false

        for step in 0..<80 {
            let gotIt = app.buttons["Got it"]
            let pinyinField = app.textFields["session-pinyin"]
            let done = app.buttons["Done"]
            guard waitForStep(app: app, gotIt: gotIt, pinyin: pinyinField, done: done) else {
                XCTFail("Session stopped after \(step) steps with \(order.count) introductions")
                return
            }
            if app.staticTexts["Session complete"].exists {
                sawEnd = true
                break
            }
            if gotIt.exists {
                let recorded = try recordIntroduction(in: app, content: content)
                if answers[recorded.character] == nil {
                    answers[recorded.character] = recorded
                    order.append(recorded.character)
                    if order.count == 1 { attach("e2e-introduction", app: app) }
                }
                let shown = app.descendants(matching: .any)["session-ruby"].label
                gotIt.tap()
                waitUntilIntroductionAdvances(from: shown, app: app, pinyin: pinyinField, done: done)
                continue
            }
            if pinyinField.exists {
                if overrode && !relaunched {
                    // Quit mid-session and resume, so the pinyin to meaning handoff is also checked after a relaunch.
                    app.terminate()
                    app = launch(reset: false)
                    XCTAssertTrue(app.staticTexts["today-characters-resume"].waitForExistence(timeout: 10))
                    startCharacters(in: app)
                    relaunched = true
                    continue
                }
                let character = app.buttons["session-prompt"].label
                let recorded = try XCTUnwrap(answers[character], "Quiz for \(character) before its introduction")
                let wrong = !overrode
                let capture = wrong ? "e2e-meaning-focus" : (relaunched && !resumedAnswer ? "e2e-meaning-focus-relaunched" : nil)
                answer(recorded, wrongMeaning: wrong, in: app, capture: capture)
                if relaunched { resumedAnswer = true }
                let verdict = app.descendants(matching: .any)["session-meaning-verdict"]
                XCTAssertTrue(verdict.waitForExistence(timeout: 10))
                if wrong {
                    let override = app.buttons["I was right"]
                    XCTAssertTrue(override.waitForExistence(timeout: 5))
                    XCTAssertTrue(override.isHittable)
                    attach("e2e-override", app: app)
                    override.tap()
                    overrode = true
                }
                let corrected = XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "label CONTAINS %@", "Correct"), object: verdict
                )
                XCTAssertEqual(XCTWaiter.wait(for: [corrected], timeout: 5), .completed, verdict.label)
                let advance = app.buttons["Continue"]
                XCTAssertTrue(advance.waitForExistence(timeout: 5))
                XCTAssertTrue(advance.isHittable)
                advance.tap()
                let left = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: verdict)
                XCTAssertEqual(XCTWaiter.wait(for: [left], timeout: 10), .completed)
                continue
            }
            XCTFail("No introduction or quiz at step \(step)")
            return
        }

        XCTAssertTrue(sawEnd)
        XCTAssertEqual(order.count, 10)
        XCTAssertTrue(overrode)
        XCTAssertTrue(resumedAnswer, "No card answered after the mid-session relaunch")
        XCTAssertEqual(app.staticTexts["session-summary-new"].value as? String, "10")
        attach("e2e-end", app: app)
        app.buttons["Done"].tap()

        assertNoNewCharacters(in: app)
        attach("e2e-today", app: app)
        openLearning(order, in: app)
        attach("e2e-learning", app: app)
        flag(order[0], in: app)
        attach("e2e-flagged", app: app)
        app.terminate()

        let reopened = launch(reset: false)
        let progress = reopened.descendants(matching: .any)["debug-progress-summary"]
        let saved = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "introduced=10;flags=1;overrides=1"), object: progress
        )
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 10), .completed, "\(progress.value ?? "<none>")")
        assertNoNewCharacters(in: reopened)
        openLearning(order, in: reopened)
    }

    private func bundledContent() throws -> ContentStore {
        let bundle = Bundle(for: EndToEndUITests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "content", withExtension: "sqlite"))
        return try ContentStore(path: url.path)
    }

    private func launch(reset: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingPersistent", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if reset { app.launchArguments.append("-resetStore") }
        app.launch()
        return app
    }

    private func recordIntroduction(in app: XCUIApplication, content: ContentStore) throws -> Recorded {
        let ruby = app.descendants(matching: .any)["session-ruby"]
        XCTAssertTrue(ruby.waitForExistence(timeout: 5))
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != nil AND value != ''"), object: ruby
        )
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
        let character = ruby.label
        let pinyin = toneless((ruby.value as? String) ?? "")
        XCTAssertFalse(pinyin.isEmpty, "Shown pinyin: \(ruby.value ?? "<none>")")
        let item = try XCTUnwrap(content.item(ItemID(kind: .character, key: character)))
        let meaning = try shownMeaning(for: item, in: app)
        return Recorded(character: character, pinyin: pinyin, meaning: meaning)
    }

    private func shownMeaning(for item: Item, in app: XCUIApplication) throws -> String {
        let primary = item.glosses.filter { $0.lang == .en && $0.isPrimary }.map(\.text).joined(separator: ", ")
        // The same string is also an example-word gloss for some characters (一 "one", 这 "this").
        // A unique-element query then fails while reading the label.
        let shownPrimary = app.staticTexts.matching(NSPredicate(format: "label == %@", primary)).firstMatch
        XCTAssertTrue(shownPrimary.waitForExistence(timeout: 5), primary)
        if let meaning = typeableMeaning(in: primary) {
            XCTAssertTrue(shownPrimary.label.contains(meaning), meaning)
            return meaning
        }
        let synonyms = app.buttons["Accepted synonyms"]
        XCTAssertTrue(synonyms.waitForExistence(timeout: 5), "No typeable primary meaning for \(item.text)")
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<3 where !synonyms.isHittable { scroll.swipeUp() }
        XCTAssertTrue(synonyms.isHittable)
        synonyms.tap()
        // SessionGlosses joins every synonym of one language into one Text.
        // XCUITest identifier queries reject strings longer than 128 characters.
        let english = item.glosses.filter { $0.lang == .en && !$0.isPrimary }
        let joined = english.map(\.text).joined(separator: ", ")
        let line = app.staticTexts.matching(NSPredicate(format: "label == %@", joined)).firstMatch
        for _ in 0..<4 {
            if line.waitForExistence(timeout: 2) { break }
            scroll.swipeUp()
        }
        XCTAssertTrue(line.exists, "No shown English synonyms for \(item.text)")
        for gloss in english {
            guard let meaning = typeableMeaning(in: gloss.text) else { continue }
            XCTAssertTrue(line.label.contains(gloss.text))
            XCTAssertTrue(line.label.contains(meaning))
            return meaning
        }
        XCTFail("No shown English meaning for \(item.text)")
        return ""
    }

    private func typeableMeaning(in gloss: String) -> String? {
        withoutParentheticals(gloss)
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { $0.count(where: { $0.isLetter || $0.isNumber }) > 1 }
    }

    private func withoutParentheticals(_ text: String) -> String {
        var depth = 0
        var result = ""
        for character in text {
            switch character {
            case "(":
                if depth == 0 { result.append(" ") }
                depth += 1
            case ")" where depth > 0:
                depth -= 1
            case _ where depth == 0:
                result.append(character)
            default:
                break
            }
        }
        return result
    }

    private func toneless(_ marks: String) -> String {
        marks.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .filter { $0.isLetter || $0.isWhitespace }
    }

    private func startCharacters(in app: XCUIApplication) {
        let start = app.buttons["today-start-characters"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
    }

    private func answer(_ recorded: Recorded, wrongMeaning: Bool, in app: XCUIApplication, capture: String? = nil) {
        let pinyin = app.textFields["session-pinyin"]
        XCTAssertTrue(pinyin.waitForExistence(timeout: 5))
        pinyin.tap()
        pinyin.typeText(recorded.pinyin + "\n")
        let meaning = wrongMeaning ? "volcano" : recorded.meaning
        let meaningField = app.textFields["session-meaning"]
        waitForKeyboardFocus(meaningField)
        if let capture { attach(capture, app: app) }
        meaningField.typeText(meaning + "\n")
    }

    /// Return on pinyin hands the keyboard to the meaning field; typing before the handoff lands fails.
    private func waitForKeyboardFocus(_ field: XCUIElement) {
        let focused = NSPredicate { element, _ in
            (element as? XCUIElement)?.value(forKey: "hasKeyboardFocus") as? Bool == true
        }
        let expectation = XCTNSPredicateExpectation(predicate: focused, object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, "\(field.identifier) has no keyboard focus")
    }

    private func assertNoNewCharacters(in app: XCUIApplication) {
        let count = app.staticTexts["today-characters-new"]
        XCTAssertTrue(count.waitForExistence(timeout: 10))
        let zero = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"), object: count)
        XCTAssertEqual(XCTWaiter.wait(for: [zero], timeout: 5), .completed, "\(count.value ?? "<none>")")
    }

    private func openLearning(_ characters: [String], in app: XCUIApplication) {
        let tab = app.tabBars.firstMatch.buttons["Characters"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        let learning = app.buttons["characters-filter-learning"]
        XCTAssertTrue(learning.waitForExistence(timeout: 10))
        learning.tap()
        XCTAssertEqual(learning.value as? String, "10")
        for character in characters {
            XCTAssertTrue(reveal(character, in: app), character)
        }
    }

    private func flag(_ character: String, in app: XCUIApplication) {
        let cell = app.buttons["character-\(character)"]
        let results = app.scrollViews["characters-results"]
        for _ in 0..<4 where !cell.isHittable { results.swipeUp() }
        XCTAssertTrue(cell.isHittable)
        cell.tap()
        XCTAssertTrue(app.staticTexts["Character details"].waitForExistence(timeout: 5))
        let flag = app.buttons["Flag this card"]
        XCTAssertTrue(flag.waitForExistence(timeout: 5))
        XCTAssertTrue(flag.isHittable)
        flag.tap()
        XCTAssertTrue(app.buttons["Flagged"].waitForExistence(timeout: 5))
    }

    private func reveal(_ character: String, in app: XCUIApplication) -> Bool {
        let cell = app.buttons["character-\(character)"]
        let results = app.scrollViews["characters-results"]
        for _ in 0..<6 {
            if cell.exists { return true }
            results.swipeUp()
        }
        return cell.exists
    }

    private func waitForStep(
        app: XCUIApplication, gotIt: XCUIElement, pinyin: XCUIElement, done: XCUIElement
    ) -> Bool {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if app.staticTexts["Session complete"].exists || gotIt.exists || pinyin.exists { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return done.exists || app.staticTexts["Session complete"].exists
    }

    private func waitUntilIntroductionAdvances(
        from character: String, app: XCUIApplication, pinyin: XCUIElement, done: XCUIElement
    ) {
        let ruby = app.descendants(matching: .any)["session-ruby"]
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if pinyin.exists || done.exists || app.staticTexts["Session complete"].exists { return }
            if ruby.label != character { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTFail("Introduction for \(character) did not advance")
    }

    private func attach(_ name: String, app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
