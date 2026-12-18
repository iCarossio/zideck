import HanziKit
import XCTest

@MainActor
final class ScreenshotUITests: XCTestCase {
    func testCaptureV2() async throws {
        guard ProcessInfo.processInfo.environment["HANZI_CAPTURE_V2"] == "1" else {
            throw XCTSkip("Requires scripts/screenshots.sh --set v2")
        }
        continueAfterFailure = false

        let database = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "content", withExtension: "sqlite"))
        let content = try ContentStore(path: database.path)
        let student = try XCTUnwrap(content.item(ItemID(kind: .word, key: "学生")))
        let typed = try XCTUnwrap(content.item(ItemID(kind: .character, key: "好")))
        let flip = try XCTUnwrap(content.item(ItemID(kind: .character, key: "看")))
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingPersistent", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchArguments.append("-resetStore")
        app.launch()
        XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
        app.terminate()
        app.launchArguments.removeLast()
        defer { app.terminate() }

        let store = try persistentProgressStore()
        let now = Date(timeIntervalSince1970: 1_765_800_000)
        let clock = TestClock(now: now.addingTimeInterval(-3 * 86_400))
        let fixture = try ProgressStore(clock: clock)
        var settings = UserSettings(displayLangs: [.fr, .en, .es], enabledVarieties: [.fullTone])
        try await fixture.save(settings: settings)
        for character in student.text.map(String.init) {
            try await fixture.save(state: reviewState(
                ItemID(kind: .character, key: character), due: .distantFuture, reviewed: clock.now
            ))
        }
        let due = now.addingTimeInterval(-60)
        for item in [typed, student] {
            try await fixture.save(state: reviewState(item.id, due: due, reviewed: clock.now))
        }
        try await store.replaceProgress(with: fixture.exportJSON())

        app.launch()
        XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
        attach("today", app.screenshot())
        app.tabBars.firstMatch.buttons["Characters"].tap()
        XCTAssertTrue(app.buttons["character-的"].waitForExistence(timeout: 10))
        attach("characters", app.screenshot())
        app.tabBars.firstMatch.buttons["Settings"].tap()
        XCTAssertTrue(app.switches["settings-type-answers"].waitForExistence(timeout: 10))
        attach("settings", app.screenshot())
        app.tabBars.firstMatch.buttons["Today"].tap()

        start(.character, in: app)
        let typedPinyin = focusPinyin(for: typed, in: app)
        let typedReading = try XCTUnwrap(typed.standardPronunciations.first)
        let keyboard = app.keyboards.firstMatch
        let letters = typedReading.pinyin.filter(\.isLetter)
        for letter in letters {
            keyboard.keys[String(letter)].tap()
        }
        XCTAssertEqual(typedPinyin.value as? String, letters)
        XCTAssertTrue(keyboard.keys["q"].isHittable)
        XCTAssertLessThanOrEqual(keyboard.frame.maxY, app.frame.maxY)
        attach("card-front-typing", XCUIScreen.main.screenshot())
        app.buttons["Close session"].tap()

        start(.word, in: app)
        let pinyin = focusPinyin(for: student, in: app)
        let reading = try XCTUnwrap(student.standardPronunciations.first)
        pinyin.typeText(reading.pinyin + "\n")
        let meaning = app.textFields["session-meaning"]
        let focused = NSPredicate { element, _ in
            (element as? XCUIElement)?.value(forKey: "hasKeyboardFocus") as? Bool == true
        }
        let focus = XCTNSPredicateExpectation(predicate: focused, object: meaning)
        XCTAssertEqual(XCTWaiter.wait(for: [focus], timeout: 5), .completed)
        let gloss = try XCTUnwrap(student.glosses.first { $0.lang == .fr && $0.isPrimary })
        meaning.typeText(gloss.text + "\n")
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["variant-play-full_tone"].isHittable)
        XCTAssertTrue(app.buttons["Good"].isHittable)
        XCTAssertTrue(app.buttons["Continue"].isHittable)
        let heading = app.descendants(matching: .any)["word-details-heading"]
        XCTAssertFalse(heading.exists)
        attach("word-back-closed", app.screenshot())

        let sentence = app.descendants(matching: .any)["session-sentence"]
        let anchor = sentence.buttons["\(student.text), show details"]
        reveal(anchor, in: app.scrollViews.firstMatch)
        anchor.tap()
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertEqual(heading.label, student.text)
        attach("word-back-open", app.screenshot())

        app.descendants(matching: .any)["word-details"].buttons["Close details"].tap()
        XCTAssertTrue(heading.waitForNonExistence(timeout: 5))
        app.terminate()
        settings.typeAnswers = false
        try await store.save(settings: settings)
        try await store.save(state: reviewState(typed.id, due: .distantFuture, reviewed: clock.now))
        try await store.save(state: reviewState(flip.id, due: due, reviewed: clock.now))
        app.launch()
        start(.character, in: app)
        let show = app.buttons["Show answer"]
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["session-prompt"].label, flip.text)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        attach("flip-front", app.screenshot())
        show.tap()
        XCTAssertTrue(app.buttons["Knew it"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["session-ruby"].exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        attach("flip-back", app.screenshot())
    }

    private func persistentProgressStore() throws -> ProgressStore {
        // On the simulator, the runner and app have sibling data containers.
        let containers = URL(fileURLWithPath: NSHomeDirectory()).deletingLastPathComponent()
        let directories = try FileManager.default.contentsOfDirectory(at: containers, includingPropertiesForKeys: nil)
        let container = try XCTUnwrap(directories.first { directory in
            let metadata = directory.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
            guard let data = try? Data(contentsOf: metadata),
                  let properties = try? PropertyListSerialization.propertyList(from: data, format: nil)
                    as? [String: Any] else { return false }
            return properties["MCMMetadataIdentifier"] as? String == "tech.escape.hanzi"
        }, "Hanzi simulator data container")
        let path = container.appendingPathComponent("Library/Application Support/Hanzi/UITesting/progress.sqlite").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), path)
        return try ProgressStore(path: path)
    }

    private func reviewState(_ id: ItemID, due: Date, reviewed: Date) -> CardState {
        CardState(item: id, status: .review, stability: 3, difficulty: 5, due: due, lastReview: reviewed, reps: 1)
    }

    private func start(_ kind: ItemKind, in app: XCUIApplication) {
        let deck = kind == .word ? "words" : "characters"
        reveal(app.buttons["today-start-\(deck)"], in: app.scrollViews.firstMatch)
        app.buttons["today-start-\(deck)"].tap()
    }

    private func focusPinyin(for item: Item, in app: XCUIApplication) -> XCUIElement {
        let prompt = app.buttons["session-prompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertEqual(prompt.label, item.text)
        let pinyin = app.textFields["session-pinyin"]
        reveal(pinyin, in: app.scrollViews.firstMatch)
        pinyin.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        return pinyin
    }

    private func reveal(_ element: XCUIElement, in scroll: XCUIElement) {
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))
        for _ in 0..<4 {
            if element.isHittable { return }
            scroll.swipeUp()
        }
        XCTAssertTrue(element.isHittable, element.identifier)
    }

    private func attach(_ name: String, _ screenshot: XCUIScreenshot) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
