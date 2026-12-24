import HanziKit
import XCTest

@MainActor
final class ScreenshotUITests: XCTestCase {
    func testCaptureTodayWithOnlyCharactersDue() async throws {
        continueAfterFailure = false
        let app = resetApp()
        defer { app.terminate() }

        let now = Date(timeIntervalSince1970: 1_765_800_000)
        let reviewed = now.addingTimeInterval(-3 * 86_400)
        let fixture = try ProgressStore(clock: TestClock(now: reviewed))
        try await fixture.save(settings: UserSettings(newWordsPerDay: 0))
        try await fixture.save(state: reviewState(
            ItemID(kind: .character, key: "到"), due: now.addingTimeInterval(-60), reviewed: reviewed
        ))
        try await qaProgressStore().replaceProgress(with: fixture.exportJSON())

        app.launch()
        XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["today-characters-due"].value as? String, "1")
        for count in ["due", "new"] {
            XCTAssertEqual(app.staticTexts["today-words-\(count)"].value as? String, "0")
        }
        XCTAssertEqual(app.staticTexts["today-words-next-review"].label, "Nothing due today")
        for action in ["start", "review-only"] {
            let characters = app.buttons["today-\(action)-characters"]
            let words = app.buttons["today-\(action)-words"]
            XCTAssertTrue(characters.isEnabled)
            XCTAssertTrue(characters.isHittable)
            XCTAssertGreaterThanOrEqual(characters.frame.width, 44)
            XCTAssertGreaterThanOrEqual(characters.frame.height, 44)
            XCTAssertTrue(words.exists)
            XCTAssertFalse(words.isEnabled)
        }
        attach("today-words-at-zero", app.screenshot())
        attachTree("today-words-at-zero-tree", in: app)
    }

    func testCaptureV2() async throws {
        continueAfterFailure = false

        let database = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "content", withExtension: "sqlite"))
        let content = try ContentStore(path: database.path)
        let student = try XCTUnwrap(content.item(ItemID(kind: .word, key: "学生")))
        let typed = try XCTUnwrap(content.item(ItemID(kind: .character, key: "好")))
        let flip = try XCTUnwrap(content.item(ItemID(kind: .character, key: "到")))
        let app = resetApp()
        defer { app.terminate() }

        let store = try qaProgressStore()
        let now = Date(timeIntervalSince1970: 1_765_800_000)
        let clock = TestClock(now: now.addingTimeInterval(-3 * 86_400))
        let fixture = try ProgressStore(clock: clock)
        var settings = UserSettings(displayLangs: [.fr, .en, .es], enabledVarieties: [.fullTone])
        try await fixture.save(settings: settings)
        // Mixed component status makes the word details comparison informative.
        try await fixture.save(state: reviewState(
            ItemID(kind: .character, key: "学"), due: .distantFuture, reviewed: clock.now
        ))
        let due = now.addingTimeInterval(-60)
        for item in [typed, student] {
            try await fixture.save(state: reviewState(item.id, due: due, reviewed: clock.now))
        }
        try await store.replaceProgress(with: fixture.exportJSON())

        app.launch()
        XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
        attach("today", app.screenshot())
        attachTree("today-tree", in: app)
        for deck in ["characters", "words"] {
            let study = app.buttons["today-start-\(deck)"]
            let review = app.buttons["today-review-only-\(deck)"]
            reveal(review, in: app.scrollViews.firstMatch)
            XCTAssertTrue(study.isEnabled)
            XCTAssertTrue(review.isEnabled)
            XCTAssertEqual(study.frame.size, review.frame.size)
            attachTree("today-\(deck)-actions", in: app)
        }
        app.tabBars.firstMatch.buttons["Characters"].tap()
        XCTAssertTrue(app.buttons["character-的"].waitForExistence(timeout: 10))
        attach("characters", app.screenshot())
        attachTree("characters-tree", in: app)
        app.tabBars.firstMatch.buttons["Words"].tap()
        XCTAssertTrue(app.buttons["word-我们"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["words-filter-locked"].exists)
        try await frameWordsList(in: app)
        attach("words", app.screenshot())
        attachTree("words-tree", in: app)
        app.tabBars.firstMatch.buttons["Settings"].tap()
        XCTAssertTrue(app.switches["settings-type-answers"].waitForExistence(timeout: 10))
        attach("settings", app.screenshot())
        captureSettings(in: app)
        app.tabBars.firstMatch.buttons["Today"].tap()

        start(.character, in: app)
        let typedPinyin = focusPinyin(for: typed, in: app)
        let typedReading = try XCTUnwrap(typed.standardPronunciations.first)
        let keyboard = app.keyboards.firstMatch
        let swipeOnboarding = app.otherElements["UIContinuousPathIntroductionView"].buttons["Continue"]
        if swipeOnboarding.waitForExistence(timeout: 1) && swipeOnboarding.isHittable {
            swipeOnboarding.tap()
        }
        let letters = typedReading.pinyin.filter(\.isLetter)
        let visible = NSPredicate { _, _ in
            keyboard.frame.height > 100 && app.frame.contains(keyboard.frame)
                && keyboard.keys["q"].isHittable
        }
        let keyboardShown = XCTNSPredicateExpectation(predicate: visible, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [keyboardShown], timeout: 5), .completed, app.debugDescription)
        for letter in letters {
            keyboard.keys[String(letter)].tap()
        }
        XCTAssertEqual(typedPinyin.value as? String, letters)
        XCTAssertTrue(keyboard.keys["q"].isHittable)
        XCTAssertLessThanOrEqual(keyboard.frame.maxY, app.frame.maxY)
        attach("card-front-typing", XCUIScreen.main.screenshot())
        app.buttons["Close session"].tap()

        start(.word, reviewOnly: true, in: app)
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
        reveal(app.buttons["variant-play-full_tone"], in: app.scrollViews.firstMatch)
        XCTAssertTrue(app.buttons["Good"].isHittable)
        XCTAssertTrue(app.buttons["Continue"].isHittable)
        let heading = app.descendants(matching: .any)["word-details-heading"]
        XCTAssertFalse(heading.exists)
        attach("word-back-closed", app.screenshot())
        assertGrades(in: app)
        attachTree("typed-word-back-tree", in: app)

        let sentence = app.descendants(matching: .any)["session-sentence"]
        let anchor = sentence.buttons["\(student.text), show details"]
        reveal(anchor, in: app.scrollViews.firstMatch)
        anchor.tap()
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertEqual(heading.label, student.text)
        attach("word-back-open", app.screenshot())
        XCTAssertEqual(app.descendants(matching: .any)["word-details-status-学"].label, "In progress")
        XCTAssertEqual(app.descendants(matching: .any)["word-details-status-生"].label, "New")
        attachTree("word-details-tree", in: app)

        app.descendants(matching: .any)["word-details"].buttons["Close details"].tap()
        XCTAssertTrue(heading.waitForNonExistence(timeout: 5))
        try await finishRetry(of: student, after: 0, typed: true, in: app, store: store)
        app.terminate()
        settings.typeAnswers = false
        settings.displayLangs = [.en, .fr]
        settings.newCharactersPerDay = 0
        try await fixture.save(settings: settings)
        try await fixture.save(state: reviewState(typed.id, due: .distantFuture, reviewed: clock.now))
        try await fixture.save(state: reviewState(student.id, due: .distantFuture, reviewed: clock.now))
        try await fixture.save(state: reviewState(flip.id, due: due, reviewed: clock.now))
        let flipWord = try XCTUnwrap(content.item(ItemID(kind: .word, key: "不会")))
        try await fixture.save(state: reviewState(flipWord.id, due: due, reviewed: clock.now))
        try await store.replaceProgress(with: fixture.exportJSON())
        app.launch()
        start(.character, in: app)
        let show = app.buttons["Show answer"]
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["session-prompt"].label, flip.text)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        let front = app.staticTexts["session-prompt"].frame
        let card = app.scrollViews.containing(.any, identifier: "session-status").firstMatch
        let frontCard = card.frame
        let progress = app.staticTexts["session-progress"].label
        attach("flip-front", app.screenshot())
        attachTree("flip-front-tree", in: app)
        let plays = app.playCount
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.midX, dy: app.frame.maxY - 20)).tap()
        XCTAssertTrue(app.buttons["Good"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["session-ruby"].exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        let glyph = app.buttons["session-ruby"]
        XCTAssertEqual(glyph.label, "\(flip.text), show details")
        XCTAssertEqual(glyph.frame, front)
        XCTAssertEqual(card.frame, frontCard)
        XCTAssertEqual(app.staticTexts["session-progress"].label, progress)
        app.assertPlayCount(plays + 1)
        try assertBundledPlayback(of: flip, in: app)
        assertGrades(in: app)
        let disclosure = app.buttons["session-common-words"]
        let examples = app.descendants(matching: .any).matching(identifier: "session-example-word")
        XCTAssertEqual(disclosure.value as? String, "Collapsed")
        XCTAssertFalse(examples.firstMatch.exists)
        attach("flip-back", app.screenshot())
        attachTree("flip-back-tree", in: app)
        glyph.tap()
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertEqual(heading.label, flip.text)
        app.assertPlayCount(plays + 2)
        attach("character-popover", app.screenshot())
        attachTree("character-popover-tree", in: app)
        app.descendants(matching: .any)["word-details"].buttons["Close details"].tap()
        XCTAssertTrue(heading.waitForNonExistence(timeout: 5))
        reveal(disclosure, in: card)
        disclosure.tap()
        XCTAssertTrue(examples.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(disclosure.value as? String, "Expanded")
        XCTAssertEqual(app.staticTexts["session-progress"].label, progress)
        app.assertPlayCount(plays + 2)
        attach("flip-back-expanded", app.screenshot())
        attachTree("flip-back-expanded-tree", in: app)
        app.buttons["Again"].tap()
        XCTAssertTrue(app.staticTexts["session-previous-mistake"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["session-prompt"].label, flip.text)
        XCTAssertEqual(app.staticTexts["session-progress"].label, progress)
        attach("character-retry-front", app.screenshot())
        show.tap()
        XCTAssertTrue(app.buttons["Good"].waitForExistence(timeout: 5))
        app.assertPlayCount(plays + 3)
        XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
        XCTAssertEqual(disclosure.value as? String, "Collapsed")
        XCTAssertFalse(examples.firstMatch.exists)
        assertGrades(in: app)
        attach("character-retry-back", app.screenshot())
        attachTree("character-retry-back-tree", in: app)
        try await finishRetry(of: flip, after: 1, typed: false, in: app, store: store)

        start(.word, in: app)
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["session-prompt"].label, flipWord.text)
        attach("word-flip-front", app.screenshot())
        show.tap()
        XCTAssertTrue(app.buttons["Good"].waitForExistence(timeout: 5))
        try assertBundledPlayback(of: flipWord, in: app)
        assertGrades(in: app)
        attach("word-flip-back", app.screenshot())
        attachTree("word-flip-back-tree", in: app)
    }

    func testCaptureCommonWordsAndRetryOrder() async throws {
        continueAfterFailure = false
        let database = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "content", withExtension: "sqlite"))
        let content = try ContentStore(path: database.path)
        let first = try XCTUnwrap(content.item(ItemID(kind: .character, key: "会")))
        let second = try XCTUnwrap(content.item(ItemID(kind: .character, key: "说")))
        let example = try XCTUnwrap(first.examples.first)
        let lastExample = try XCTUnwrap(first.examples.last)
        let app = resetApp()
        defer { app.terminate() }
        let store = try qaProgressStore()
        let due = Date(timeIntervalSince1970: 1_765_800_000).addingTimeInterval(-120)
        let fixture = try ProgressStore()
        try await fixture.save(settings: UserSettings(newCharactersPerDay: 0, typeAnswers: false))
        try await fixture.save(state: reviewState(first.id, due: due, reviewed: due))
        try await fixture.save(state: reviewState(second.id, due: due.addingTimeInterval(60), reviewed: due))
        try await store.replaceProgress(with: fixture.exportJSON())
        app.launch()

        app.tabBars.firstMatch.buttons["Characters"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText(first.text)
        search.typeKey("\n", modifierFlags: [])
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let tile = app.buttons["character-\(first.text)"]
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        tile.tap()
        XCTAssertTrue(app.staticTexts["Character details"].waitForExistence(timeout: 5))
        let detail = app.scrollViews.firstMatch
        let lastRow = app.buttons["\(lastExample.word), show details"]
        for _ in 0..<4 where !lastRow.isHittable || !detail.frame.contains(lastRow.frame) {
            detail.swipeUp()
        }
        XCTAssertTrue(lastRow.isHittable)
        XCTAssertTrue(detail.frame.contains(lastRow.frame))
        attach("character-detail-common-words", app.screenshot())
        attachTree("character-detail-common-words-tree", in: app)
        app.buttons["Close details"].tap()
        app.tabBars.firstMatch.buttons["Today"].tap()

        start(.character, reviewOnly: true, in: app)
        let show = app.buttons["Show answer"]
        let prompt = app.staticTexts["session-prompt"]
        let progress = app.staticTexts["session-progress"]
        let mistake = app.staticTexts["session-previous-mistake"]
        for (index, item) in [first, second, first].enumerated() {
            XCTAssertTrue(show.waitForExistence(timeout: 5))
            XCTAssertEqual(prompt.label, item.text)
            XCTAssertEqual(progress.label, "1 of 2")
            XCTAssertEqual(mistake.exists, index == 2)
            show.tap()
            XCTAssertTrue(app.buttons["Again"].waitForExistence(timeout: 5))
            if index == 0 {
                let card = app.scrollViews.firstMatch
                let disclosure = app.buttons["session-common-words"]
                reveal(disclosure, in: card)
                disclosure.tap()
                let exampleButton = app.buttons["\(example.word), show details"]
                reveal(exampleButton, in: card)
                exampleButton.tap()
                let heading = app.descendants(matching: .any)["word-details-heading"]
                XCTAssertTrue(heading.waitForExistence(timeout: 5))
                XCTAssertEqual(heading.label, example.word)
                attach("common-word-details", app.screenshot())
                attachTree("common-word-details-tree", in: app)
                app.descendants(matching: .any)["word-details"].buttons["Close details"].tap()
                XCTAssertTrue(heading.waitForNonExistence(timeout: 5))
                XCTAssertEqual(progress.label, "1 of 2")
                assertGrades(in: app)
            }
            app.buttons["Again"].tap()
        }
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        XCTAssertTrue(mistake.exists)
        XCTAssertEqual(prompt.label, second.text)
        XCTAssertEqual(progress.label, "1 of 2")
        let reviews = try await qaReviewLog(in: store)
        XCTAssertEqual(reviews.map(\.item), [first.id, second.id, first.id])
        XCTAssertEqual(reviews.map(\.rating), [.again, .again, .again])
        attach("next-ready-after-again-on-retry", app.screenshot())
        attachTree("next-ready-after-again-on-retry-tree", in: app)
    }

    private func resetApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingPersistent", "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-resetStore"]
        app.launch()
        XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
        app.terminate()
        app.launchArguments.removeLast()
        return app
    }

    private func finishRetry(
        of item: Item, after priorMisses: Int, typed: Bool, in app: XCUIApplication, store: ProgressStore
    ) async throws {
        let progress = app.staticTexts["session-progress"]
        let mistake = app.staticTexts["session-previous-mistake"]
        let complete = app.staticTexts["Session complete"]
        let front = app.buttons[typed ? "session-skip" : "Show answer"]
        let prompt = typed ? app.buttons["session-prompt"] : app.staticTexts["session-prompt"]
        let name = typed ? "typed" : "flip"

        func grade(_ rating: String) {
            app.buttons[rating].tap()
            if typed { app.buttons["Continue"].tap() }
        }

        func assertPending() {
            XCTAssertTrue(front.waitForExistence(timeout: 10))
            XCTAssertTrue(mistake.waitForExistence(timeout: 5))
            XCTAssertEqual(prompt.label, item.text)
            XCTAssertEqual(progress.label, "1 of 1")
            XCTAssertFalse(complete.exists)
        }

        for miss in priorMisses..<3 {
            if miss > priorMisses {
                reveal(front, in: app.scrollViews.firstMatch)
                front.tap()
                XCTAssertTrue(app.buttons["Again"].waitForExistence(timeout: 5))
            }
            grade("Again")
            assertPending()
        }
        attach("\(name)-only-retry-pending", app.screenshot())
        app.buttons["Close session"].tap()
        XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        // The typed word case starts in Review only. The flip character case starts in Study.
        start(item.id.kind, reviewOnly: typed, in: app)
        assertPending()
        let missed = try await qaReviewLog(in: store)
        XCTAssertEqual(missed.map(\.item), Array(repeating: item.id, count: 3))
        XCTAssertEqual(missed.map(\.rating), [.again, .again, .again])
        reveal(front, in: app.scrollViews.firstMatch)
        front.tap()
        XCTAssertTrue(app.buttons["Good"].waitForExistence(timeout: 5))
        assertGrades(in: app)
        attach("\(name)-only-retry-answer", app.screenshot())
        grade("Good")
        XCTAssertTrue(complete.waitForExistence(timeout: 10))
        XCTAssertEqual(progress.label, "1 of 1")
        XCTAssertEqual(app.staticTexts["session-summary-reviewed"].value as? String, "4")
        XCTAssertEqual(app.staticTexts["session-summary-again"].value as? String, "3")
        let finished = try await qaReviewLog(in: store)
        XCTAssertEqual(finished.map(\.item), Array(repeating: item.id, count: 4))
        XCTAssertEqual(finished.map(\.rating), [.again, .again, .again, .good])
        attach("\(name)-retry-complete", app.screenshot())
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
    }

    private func assertBundledPlayback(of item: Item, in app: XCUIApplication) throws {
        let key = try XCTUnwrap(item.standardPronunciations.first?.audioKey)
        let playback = app.descendants(matching: .any)["debug-audio-state"]
        let expected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "\(key)|file"), object: playback
        )
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 5), .completed)
    }

    private func assertGrades(in app: XCUIApplication) {
        for label in ["Again", "Hard", "Good", "Easy"] {
            let grade = app.buttons[label]
            XCTAssertTrue(grade.isHittable, label)
            XCTAssertEqual(grade.label, label)
            XCTAssertEqual(grade.value as? String ?? "", "")
        }
    }

    private func captureSettings(in app: XCUIApplication) {
        let list = app.collectionViews.firstMatch
        let last = app.descendants(matching: .any)["settings-attributions"].firstMatch
        for page in 1...12 {
            attachTree("settings-page-\(page)-tree", in: app)
            if page > 1 { attach("settings-page-\(page)", app.screenshot()) }
            if last.isHittable && app.frame.contains(last.frame) { return }
            let lower = list.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.75))
            let upper = list.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.32))
            lower.press(forDuration: 0.05, thenDragTo: upper)
        }
        XCTFail("Could not reach Attributions")
    }

    private func attachTree(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(string: app.debugDescription)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func reviewState(_ id: ItemID, due: Date, reviewed: Date) -> CardState {
        CardState(item: id, status: .review, stability: 3, difficulty: 5, due: due, lastReview: reviewed, reps: 1)
    }

    private func start(_ kind: ItemKind, reviewOnly: Bool = false, in app: XCUIApplication) {
        let deck = kind == .word ? "words" : "characters"
        let action = reviewOnly ? "review-only" : "start"
        let button = app.buttons["today-\(action)-\(deck)"]
        reveal(button, in: app.scrollViews.firstMatch)
        button.tap()
    }

    private func focusPinyin(for item: Item, in app: XCUIApplication) -> XCUIElement {
        let prompt = app.buttons["session-prompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertEqual(prompt.label, item.text)
        let pinyin = app.textFields["session-pinyin"]
        reveal(pinyin, in: app.scrollViews.firstMatch)
        pinyin.tap()
        let ready = NSPredicate { _, _ in
            pinyin.value(forKey: "hasKeyboardFocus") as? Bool == true
                && app.keyboards.firstMatch.frame.height > 100
        }
        let focus = XCTNSPredicateExpectation(predicate: ready, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [focus], timeout: 5), .completed)
        return pinyin
    }

    private func frameWordsList(in app: XCUIApplication) async throws {
        let list = app.scrollViews["words-results"]
        let study = app.buttons["Study words"]
        guard list.waitForExistence(timeout: 5), study.exists else { return }

        let viewportTop = list.frame.minY
        // studyButton sits in a safe-area inset with 8 pt vertical padding above the button.
        let viewportBottom = study.frame.minY - 8
        let rows = list.buttons.allElementsBoundByIndex
        guard let first = rows.first(where: { $0.frame.maxY > viewportTop }),
              let last = rows.last(where: { $0.frame.minY < viewportBottom }),
              let firstTextTop = first.staticTexts.allElementsBoundByIndex.map(\.frame.minY).min(),
              let lastTextBottom = last.staticTexts.allElementsBoundByIndex.map(\.frame.maxY).max()
        else { return }

        // Only nudge when the clipped bottom row fits inside the vertical padding budget.
        let topPadding = max(0, firstTextTop - viewportTop)
        let bottomOverflow = lastTextBottom - viewportBottom
        guard bottomOverflow > 0, bottomOverflow <= topPadding + 8 else { return }

        // PingFangSC leaves ~5.5 pt of descender space below hanzi strokes, and pinyin leaves ~1.5 pt above.
        let targetShift = min(topPadding + 1.5, max(0, bottomOverflow - 5.5))
        let targetMinY = first.frame.minY - targetShift
        var scrolled = false
        for _ in 0..<4 {
            let remaining = first.frame.minY - targetMinY
            if remaining <= 1 { break }
            let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            // Account for UIScrollView's ~10 pt pan recognition threshold; hold to stop inertia.
            let drag = remaining + 10
            let end = start.withOffset(CGVector(dx: 0, dy: -drag))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
            scrolled = true
        }
        if scrolled {
            // Let the scroll indicator fade out before capturing the screenshot.
            try await Task.sleep(for: .seconds(1))
        }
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

func qaReviewLog(in store: ProgressStore) async throws -> [ReviewLog] {
    struct Export: Decodable {
        struct Review: Decodable { let log: ReviewLog }
        let reviewLog: [Review]
    }
    return try JSONDecoder().decode(Export.self, from: await store.exportJSON()).reviewLog.map(\.log)
}

func qaProgressStore() throws -> ProgressStore {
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
