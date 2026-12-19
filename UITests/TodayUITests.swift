import HanziKit
import XCTest

@MainActor
final class TodayUITests: XCTestCase {
    func testDueCountAgreesWithReviewLabel() async throws {
        continueAfterFailure = false
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "content", withExtension: "sqlite"))
        let content = try ContentStore(path: url.path)
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingPersistent", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchArguments.append("-resetStore")
        app.launch()
        XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
        app.terminate()
        app.launchArguments.removeLast()

        let progress = try persistentProgressStore()
        let words = content.words(range: 1...100).prefix(3)
        XCTAssertEqual(words.count, 3)
        let learningWord = try XCTUnwrap(words.last?.id)
        let characters = Set(words.flatMap { content.characterIDs(ofWord: $0.id) })
        let dueCharacter = try XCTUnwrap(characters.min(by: { $0.key < $1.key }))
        let reviewed = Date(timeIntervalSince1970: 1_765_800_000 - 86_400)
        for id in words.map(\.id) + Array(characters) {
            try await progress.save(state: CardState(
                item: id, status: id == learningWord ? .learning : .review, stability: 3, difficulty: 5,
                due: (id.kind == .word && id != learningWord) || id == dueCharacter ? reviewed : .distantFuture,
                lastReview: reviewed, reps: 1
            ))
        }

        app.launch()
        XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
        for (deck, count, label) in [("characters", 1, "review due"), ("words", 2, "reviews due")] {
            let id = "\(deck)-due"
            assertMetric(id, count, in: app)
            XCTAssertEqual(app.staticTexts["today-\(id)"].label, label)
        }
        attach("today-review-only", in: app)
        let wordsReview = app.buttons["today-review-only-words"]
        let charactersReview = app.buttons["today-review-only-characters"]
        let tabBar = app.tabBars.firstMatch
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<4 where !wordsReview.isHittable || wordsReview.frame.maxY >= tabBar.frame.minY {
            scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        }
        XCTAssertLessThan(wordsReview.frame.maxY, tabBar.frame.minY)
        XCTAssertTrue(charactersReview.isHittable)
        XCTAssertGreaterThanOrEqual(charactersReview.frame.minY, scroll.frame.minY)
        attach("today-review-only-decks", in: app)
        for (deck, count) in [("characters", 1), ("words", 3)] {
            let review = app.buttons["today-review-only-\(deck)"]
            if !review.isHittable { app.scrollViews.firstMatch.swipeUp() }
            XCTAssertTrue(review.isHittable)
            XCTAssertTrue(review.isEnabled)
            XCTAssertEqual(review.label, "Review only")
            XCTAssertEqual(review.value as? String, count.formatted())
            review.tap()

            let skip = app.buttons["session-skip"]
            XCTAssertTrue(skip.waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["Got it"].exists)
            if deck == "characters" { attach("review-only-front", in: app) }
            for _ in 0..<count {
                XCTAssertTrue(skip.waitForExistence(timeout: 5))
                skip.tap()
                grade("Easy", in: app)
            }
            let done = app.buttons["Done"]
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["session-summary-new"].value as? String, "0")
            XCTAssertEqual(app.staticTexts["session-summary-reviewed"].value as? String, count.formatted())
            if deck == "characters" { attach("review-only-complete", in: app) }
            done.tap()
        }
    }

    func testResumesWordRetryBeforeItIsDue() async throws {
        continueAfterFailure = false
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "content", withExtension: "sqlite"))
        let content = try ContentStore(path: url.path)
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingPersistent", "-resetStore", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        app.tabBars.firstMatch.buttons["Settings"].tap()
        let decrease = app.buttons["Decrease new characters per day"]
        XCTAssertTrue(decrease.waitForExistence(timeout: 10))
        // The stepper sits below the display settings, under the tab bar.
        let list = app.collectionViews.firstMatch
        let tabBar = app.tabBars.firstMatch
        for _ in 0..<8 where !(decrease.isHittable && decrease.frame.maxY < tabBar.frame.minY) {
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.32)))
        }
        XCTAssertLessThan(decrease.frame.maxY, tabBar.frame.minY)
        for _ in 3..<UserSettings().newCharactersPerDay { decrease.tap() }
        app.tabBars.firstMatch.buttons["Today"].tap()

        let start = app.buttons["today-start-characters"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        assertMetric("characters-new", 3, in: app)
        start.tap()
        let gotIt = app.buttons["Got it"]
        XCTAssertTrue(gotIt.waitForExistence(timeout: 10))
        attach("character-introduction", in: app)
        let prompt = app.buttons["session-prompt"]
        for _ in 0..<3 where !prompt.exists { gotIt.tap() }
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        let first = try XCTUnwrap(content.item(ItemID(kind: .character, key: prompt.label)))
        try typeAnswer(for: first, in: app, keyboardCapture: "character-front")
        XCTAssertTrue(app.buttons["Easy"].waitForExistence(timeout: 10))
        attach("character-back", in: app)
        grade("Easy", in: app)
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        let second = try XCTUnwrap(content.item(ItemID(kind: .character, key: prompt.label)))
        try typeAnswer(for: second, in: app)
        grade("Easy", in: app)
        let skip = app.buttons["session-skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        skip.tap()
        grade("Again", in: app)
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        app.buttons["Close session"].tap()

        let startWords = app.buttons["today-start-words"]
        XCTAssertTrue(startWords.waitForExistence(timeout: 10))
        let progress = try persistentProgressStore()
        let backup = try await progress.backupCounts()
        XCTAssertEqual(backup.reviews, 3)
        try await assertProgress("characters", kind: .character, store: progress, in: app)
        assertMetric("words-new", 1, in: app)
        if !startWords.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(startWords.isHittable)
        attach("today-after-short-session", in: app)
        startWords.tap()
        XCTAssertTrue(gotIt.waitForExistence(timeout: 10))
        gotIt.tap()

        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        let word = try XCTUnwrap(content.item(ItemID(kind: .word, key: prompt.label)))
        try typeAnswer(for: word, in: app)

        let good = app.buttons["Good"]
        XCTAssertTrue(good.waitForExistence(timeout: 10))
        good.tap()
        app.buttons["Continue"].tap()
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertEqual(prompt.label, word.text)
        app.buttons["Close session"].tap()

        XCTAssertTrue(startWords.waitForExistence(timeout: 10))
        let newCount = app.staticTexts["today-words-new"]
        let refreshed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: newCount)
        XCTAssertEqual(XCTWaiter.wait(for: [refreshed], timeout: 10), .completed)
        try await assertProgress("words", kind: .word, store: progress, in: app)
        assertMetric("words-due", 0, in: app)
        XCTAssertEqual(app.staticTexts["today-words-resume"].label, "Session in progress")
        XCTAssertFalse(app.staticTexts["today-words-next-review"].exists)
        XCTAssertEqual(startWords.label, "Resume")
        XCTAssertTrue(startWords.isEnabled)
        if !startWords.isHittable { app.scrollViews.firstMatch.swipeUp() }
        attach("today-word-retry", in: app)
        startWords.tap()
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertEqual(prompt.label, word.text)
    }

    func testFreshCountsAndFinishingToday() throws {
        continueAfterFailure = false
        let bundle = Bundle(for: TodayUITests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "content", withExtension: "sqlite"))
        let content = try ContentStore(path: url.path)
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let startCharacters = app.buttons["today-start-characters"]
        let startWords = app.buttons["today-start-words"]
        XCTAssertTrue(startCharacters.waitForExistence(timeout: 10))
        assertMetric("characters-due", 0, in: app)
        assertMetric("characters-new", 10, in: app)
        assertMetric("words-due", 0, in: app)
        assertMetric("words-new", 0, in: app)
        assertMetric("streak", 0, in: app)
        XCTAssertTrue(app.staticTexts["Locked until you learn more characters"].exists)
        XCTAssertFalse(startWords.isEnabled)
        XCTAssertEqual(startWords.label, "Study words")
        for deck in ["characters", "words"] {
            let count = app.staticTexts["today-\(deck)-learned"]
            XCTAssertEqual(count.label, "0 learned · 0 in progress")
            let review = app.buttons["today-review-only-\(deck)"]
            XCTAssertEqual(review.value as? String, "0")
            XCTAssertFalse(review.isEnabled)
        }
        XCTAssertEqual(startCharacters.label, "Study characters")
        let order = [
            app.staticTexts["today-streak"], app.staticTexts["today-characters-learned"],
            app.staticTexts["today-words-learned"], app.staticTexts["today-study"],
            app.staticTexts["today-characters-new"], startCharacters, app.staticTexts["today-words-new"],
        ].map(\.frame.minY)
        XCTAssertEqual(order, order.sorted(), "Progress and the streak come before the study cards")
        attach("today-fresh", in: app)

        startCharacters.tap()
        let card = app.descendants(matching: .any)["session-ruby"]
        let first = try XCTUnwrap(content.characters(range: 1...1).first)
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertEqual(card.label, first.text)
        finish(10, in: app)

        let introduced = Set(content.characters(range: 1...10).map(\.id))
        let eligibleWords = content.words(range: 1...content.counts.words).filter {
            content.characterIDs(ofWord: $0.id).isSubset(of: introduced)
        }
        XCTAssertFalse(eligibleWords.isEmpty)
        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(startWords.waitForExistence(timeout: 5))
        XCTAssertFalse(startCharacters.isEnabled)
        XCTAssertEqual(startWords.label, "Study words")
        XCTAssertTrue(app.staticTexts["today-characters-next-review"].label.hasPrefix("Nothing due. Next review in "))
        assertMetric("characters-due", 0, in: app)
        assertMetric("characters-new", 0, in: app)
        assertMetric("words-new", eligibleWords.count, in: app)
        assertMetric("streak", 1, in: app)
        if !startWords.isHittable { scroll.swipeUp() }
        XCTAssertTrue(startWords.isHittable)
        attach("today-after-characters", in: app)

        startWords.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertEqual(card.label, eligibleWords.first?.text)
        finish(eligibleWords.count, in: app)

        let nextReview = app.staticTexts["today-words-next-review"]
        XCTAssertTrue(nextReview.waitForExistence(timeout: 5))
        for deck in ["characters", "words"] {
            XCTAssertTrue(app.staticTexts["today-\(deck)-next-review"].label.hasPrefix("Nothing due. Next review in "))
        }
        assertMetric("characters-due", 0, in: app)
        assertMetric("characters-new", 0, in: app)
        assertMetric("words-due", 0, in: app)
        assertMetric("words-new", 0, in: app)
        assertMetric("streak", 1, in: app)
        XCTAssertFalse(startCharacters.isEnabled)
        XCTAssertFalse(startWords.isEnabled)
        XCTAssertFalse(app.staticTexts["Locked until you learn more characters"].exists)
        XCTAssertLessThan(startWords.frame.maxY, app.tabBars.firstMatch.frame.minY, "Both study buttons clear the tab bar")
        attach("today-done", in: app)
    }

    private func typeAnswer(for item: Item, in app: XCUIApplication, keyboardCapture: String? = nil) throws {
        let standard = try XCTUnwrap(item.standardPronunciations.first)
        let meaning = try XCTUnwrap(item.glosses.first { $0.lang == .en && $0.isPrimary })
        let pinyin = app.textFields["session-pinyin"]
        pinyin.tap()
        pinyin.typeText(standard.pinyin)
        if let keyboardCapture {
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            attach(keyboardCapture, screenshot: XCUIScreen.main.screenshot())
        }
        pinyin.typeText("\n")
        app.textFields["session-meaning"].typeText(meaning.text + "\n")
    }

    private func finish(_ count: Int, in app: XCUIApplication) {
        let introduction = app.buttons["Got it"]
        let skip = app.buttons["session-skip"]
        for _ in 0..<count {
            for _ in 0..<count where introduction.exists {
                introduction.tap()
            }
            XCTAssertTrue(skip.waitForExistence(timeout: 5))
            skip.tap()
            grade("Easy", in: app)
        }
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["session-summary-reviewed"].value as? String, count.formatted())
        done.tap()
    }

    private func grade(_ title: String, in app: XCUIApplication) {
        let rating = app.buttons[title]
        XCTAssertTrue(rating.waitForExistence(timeout: 5))
        rating.tap()
        app.buttons["Continue"].tap()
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

    private func assertProgress(
        _ deck: String, kind: ItemKind, store: ProgressStore, in app: XCUIApplication
    ) async throws {
        let counts = try await store.counts(kind: kind)
        let learned = counts[.learned, default: 0]
        let inProgress = counts[.learning, default: 0] + counts[.review, default: 0] + counts[.lapsed, default: 0]
        XCTAssertGreaterThan(inProgress, 0)
        let locale = Locale(identifier: "en_US")
        let learnedText = learned.formatted(.number.locale(locale))
        let inProgressText = inProgress.formatted(.number.locale(locale))
        XCTAssertEqual(
            app.staticTexts["today-\(deck)-learned"].label,
            "\(learnedText) learned · \(inProgressText) in progress"
        )
    }

    private func assertMetric(_ id: String, _ value: Int, in app: XCUIApplication) {
        XCTAssertEqual(app.staticTexts["today-\(id)"].value as? String, value.formatted(), id)
    }

    private func attach(_ name: String, in app: XCUIApplication) {
        attach(name, screenshot: app.screenshot())
    }

    private func attach(_ name: String, screenshot: XCUIScreenshot) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
