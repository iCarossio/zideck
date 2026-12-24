import HanziKit
import XCTest

@MainActor
final class TodayUITests: XCTestCase {
    func testDueCountAgreesWithReviewLabel() async throws {
        continueAfterFailure = false
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "content", withExtension: "sqlite"))
        let content = try ContentStore(path: url.path)
        let app = XCUIApplication()
        let progress = try await resetPersistentStore(app, newCharacters: 5, newWords: 0)

        let words = content.words(range: 1...100).prefix(3)
        XCTAssertEqual(words.count, 3)
        let learningWord = try XCTUnwrap(words.last?.id)
        let dueCharacters = Set(content.characters(range: 1...9).map(\.id))
        XCTAssertEqual(dueCharacters.count, 9)
        let learnedCharacter = try XCTUnwrap(content.characters(range: 10...10).first?.id)
        let characters = dueCharacters.union(words.flatMap { content.characterIDs(ofWord: $0.id) })
        let reviewed = Self.now.addingTimeInterval(-86_400)
        for id in words.map(\.id) + Array(characters) where id != learnedCharacter {
            try await progress.save(state: CardState(
                item: id, status: id == learningWord ? .learning : .review, stability: 3, difficulty: 5,
                due: (id.kind == .word && id != learningWord) || dueCharacters.contains(id) ? reviewed : .distantFuture,
                lastReview: reviewed, reps: 1
            ))
        }
        // One learned character reviewed on each of the last 400 local days: a long streak and
        // a nonzero learned segment.
        let streak = 400
        let learned = CardState(
            item: learnedCharacter, status: .learned, stability: 400, difficulty: 5,
            due: .distantFuture, lastReview: reviewed, reps: streak
        )
        let calendar = Calendar.current
        for day in 1...streak {
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: -day, to: calendar.startOfDay(for: Self.now)))
            try await progress.save(state: learned, log: ReviewLog(
                reviewedAt: date.addingTimeInterval(12 * 3_600), rating: .easy, pinyinInput: "", meaningInput: "",
                pinyinVerdict: .correct, meaningVerdict: .correct, overridden: false, elapsedMS: 1_000,
                stateBefore: learned, stateAfter: learned
            ))
        }

        app.launch()
        XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
        for (deck, count, label) in [("characters", 9, "reviews due"), ("words", 2, "reviews due")] {
            let id = "\(deck)-due"
            assertMetric(id, count, in: app)
            XCTAssertEqual(app.staticTexts["today-\(id)"].label, label)
        }
        assertMetric("streak", streak, in: app)
        try await assertProgress("characters", kind: .character, store: progress, content: content, in: app)
        // Study counts due and new cards. Review only excludes new cards and future-dated passes.
        for (deck, new, study, review) in [("characters", 5, 14, 9), ("words", 0, 2, 2)] {
            assertMetric("\(deck)-new", new, in: app)
            XCTAssertEqual(app.buttons["today-start-\(deck)"].value as? String, study.formatted(), deck)
            XCTAssertEqual(app.buttons["today-review-only-\(deck)"].value as? String, review.formatted(), deck)
            XCTAssertTrue(app.buttons["today-start-\(deck)"].isEnabled, deck)
            XCTAssertTrue(app.buttons["today-review-only-\(deck)"].isEnabled, deck)
        }
        // Both decks and all four enabled actions fit without scrolling.
        assertHeader(in: app)
        assertDecks(in: app)
        attach("today-review-only", in: app)

        // Study queues the reviews and the new characters; closing it before any answer keeps
        // the reviews for Review only.
        app.buttons["today-start-characters"].tap()
        assertSessionSize(14, in: app)
        app.buttons["Close session"].tap()
        var reviewedWords = Set<String>()
        for (deck, count) in [("characters", 9), ("words", 2)] {
            let review = app.buttons["today-review-only-\(deck)"]
            XCTAssertTrue(review.waitForExistence(timeout: 10))
            XCTAssertTrue(review.isHittable)
            XCTAssertTrue(review.isEnabled)
            XCTAssertEqual(review.label, "Review only")
            XCTAssertEqual(review.value as? String, count.formatted())
            review.tap()

            let skip = app.buttons["session-skip"]
            XCTAssertTrue(skip.waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["Got it"].exists)
            assertSessionSize(count, in: app)
            if deck == "characters" { attach("review-only-front", in: app) }
            for _ in 0..<count {
                XCTAssertTrue(skip.waitForExistence(timeout: 5))
                XCTAssertFalse(app.buttons["Got it"].exists)
                if deck == "words" {
                    reviewedWords.insert(app.buttons["session-prompt"].label)
                }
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
        XCTAssertEqual(reviewedWords, Set(words.dropLast().map(\.text)))
    }

    // Keep the legacy screenshot selector. An Again retry is now due immediately.
    func testResumesWordRetryBeforeItIsDue() async throws {
        continueAfterFailure = false
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "content", withExtension: "sqlite"))
        let content = try ContentStore(path: url.path)
        let app = XCUIApplication()
        // One new word: with no word reviews yet, only Study is available.
        let progress = try await resetPersistentStore(app, newCharacters: 3, newWords: 1)
        app.launch()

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
        let backup = try await progress.backupCounts()
        XCTAssertEqual(backup.reviews, 3)
        try await assertProgress("characters", kind: .character, store: progress, content: content, in: app)
        assertMetric("words-due", 0, in: app)
        let wordsNew = metric("words-new", in: app)
        XCTAssertEqual(wordsNew, 1)
        XCTAssertEqual(startWords.value as? String, wordsNew.formatted())
        XCTAssertTrue(startWords.isEnabled, "New words need no studied characters")
        XCTAssertFalse(app.buttons["today-review-only-words"].isEnabled, "No word reviews yet")
        if !startWords.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(startWords.isHittable)
        attach("today-after-short-session", in: app)
        startWords.tap()
        XCTAssertTrue(gotIt.waitForExistence(timeout: 10))
        gotIt.tap()

        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        let word = try XCTUnwrap(content.item(ItemID(kind: .word, key: prompt.label)))
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        skip.tap()
        grade("Again", in: app)
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertEqual(prompt.label, word.text)
        app.buttons["Close session"].tap()

        XCTAssertTrue(startWords.waitForExistence(timeout: 10))
        let newCount = app.staticTexts["today-words-new"]
        let refreshed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", (wordsNew - 1).formatted()), object: newCount
        )
        XCTAssertEqual(XCTWaiter.wait(for: [refreshed], timeout: 10), .completed)
        try await assertProgress("words", kind: .word, store: progress, content: content, in: app)
        assertMetric("words-due", 1, in: app)
        XCTAssertEqual(app.staticTexts["today-words-resume"].label, "Session in progress")
        XCTAssertFalse(app.staticTexts["today-words-next-review"].exists)
        XCTAssertEqual(startWords.label, "Resume")
        XCTAssertEqual(startWords.value as? String ?? "", "", "A resumed session has no fresh count")
        XCTAssertTrue(startWords.isEnabled)
        let reviewWords = app.buttons["today-review-only-words"]
        XCTAssertTrue(reviewWords.isEnabled)
        XCTAssertEqual(reviewWords.value as? String, "1")
        if !startWords.isHittable { app.scrollViews.firstMatch.swipeUp() }
        attach("today-word-retry", in: app)
        startWords.tap()
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertEqual(prompt.label, word.text)
        XCTAssertTrue(app.staticTexts["session-previous-mistake"].exists)
        try typeAnswer(for: word, in: app)
        grade("Good", in: app)

        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
        let nextReview = app.staticTexts["today-words-next-review"]
        XCTAssertTrue(nextReview.waitForExistence(timeout: 5))
        XCTAssertEqual(nextReview.label, "Nothing due · next review in 3 days")
        assertMetric("words-due", 0, in: app)
        XCTAssertFalse(reviewWords.isEnabled)
    }

    func testFreshCountsAndFinishingToday() async throws {
        continueAfterFailure = false
        let bundle = Bundle(for: TodayUITests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "content", withExtension: "sqlite"))
        let content = try ContentStore(path: url.path)
        let app = XCUIApplication()
        let progress = try await resetPersistentStore(app)
        app.launch()

        let startCharacters = app.buttons["today-start-characters"]
        let startWords = app.buttons["today-start-words"]
        XCTAssertTrue(startCharacters.waitForExistence(timeout: 10))
        assertMetric("characters-due", 0, in: app)
        assertMetric("characters-new", 10, in: app)
        assertMetric("words-due", 0, in: app)
        assertMetric("words-new", UserSettings().newWordsPerDay, in: app)
        assertMetric("streak", 0, in: app)
        XCTAssertFalse(app.staticTexts["Locked until you learn more characters"].exists)
        XCTAssertEqual(startCharacters.label, "Study characters")
        XCTAssertEqual(startWords.label, "Study words")
        assertHeader(in: app)
        assertDecks(in: app)
        for deck in ["characters", "words"] {
            assertProgressLabel(deck, "0 learned · 0 learning", content: content, in: app)
            XCTAssertTrue(app.buttons["today-start-\(deck)"].isEnabled, deck)
            let review = app.buttons["today-review-only-\(deck)"]
            XCTAssertEqual(review.label, "Review only")
            XCTAssertEqual(review.value as? String, "0")
            XCTAssertFalse(review.isEnabled)
            XCTAssertFalse(app.staticTexts["today-\(deck)-next-review"].exists, "New cards are work for today")
        }
        attach("today-fresh", in: app)

        startCharacters.tap()
        let card = app.descendants(matching: .any)["session-ruby"]
        let first = try XCTUnwrap(content.characters(range: 1...1).first)
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertEqual(card.label, first.text)
        finish(10, in: app)

        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(startWords.waitForExistence(timeout: 5))
        // With no word allowance and no word reviews, the words deck has nothing due today.
        try await relaunch(app, newWords: 0, store: progress)
        assertNextReview("characters", in: app)
        assertNextReview("words", scheduled: false, in: app)
        XCTAssertFalse(startWords.isEnabled)
        XCTAssertFalse(app.buttons["today-review-only-words"].isEnabled)
        assertDecks(in: app)
        attach("today-words-zero", in: app)

        try await relaunch(app, newWords: 1, store: progress)
        XCTAssertEqual(startCharacters.label, "Learn 10 more characters")
        XCTAssertTrue(startCharacters.isEnabled)
        XCTAssertEqual(startWords.label, "Study words")
        assertNextReview("characters", in: app)
        let wordsNew = metric("words-new", in: app)
        XCTAssertEqual(wordsNew, 1)
        assertMetric("streak", 1, in: app)
        assertProgressLabel("characters", "0 learned · 10 learning", content: content, in: app)
        assertHeader(in: app)
        assertDecks(in: app)
        if !startWords.isHittable { scroll.swipeUp() }
        XCTAssertTrue(startWords.isHittable)
        attach("today-after-characters", in: app)

        startWords.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        finish(wordsNew, in: app)

        let nextReview = app.staticTexts["today-words-next-review"]
        XCTAssertTrue(nextReview.waitForExistence(timeout: 5))
        for deck in ["characters", "words"] {
            assertNextReview(deck, in: app)
        }
        assertMetric("streak", 1, in: app)
        XCTAssertEqual(startCharacters.label, "Learn 10 more characters")
        XCTAssertEqual(startWords.label, "Learn 1 more word")
        assertHeader(in: app)
        assertDecks(in: app)
        XCTAssertLessThan(startWords.frame.maxY, app.tabBars.firstMatch.frame.minY, "Both study buttons clear the tab bar")
        attach("today-done", in: app)

        // Going past the daily limit starts a session of its own.
        startCharacters.tap()
        assertSessionSize(10, in: app)
        XCTAssertTrue(app.buttons["Got it"].exists)
    }

    /// The UI testing clock, which Today counts local days from.
    private static let now = Date(timeIntervalSince1970: 1_765_800_000)

    /// Starts from an empty persistent store with the given daily new card limits, leaving the app
    /// stopped so the test can seed progress before it launches.
    private func resetPersistentStore(
        _ app: XCUIApplication, newCharacters: Int? = nil, newWords: Int? = nil
    ) async throws -> ProgressStore {
        app.launchArguments = ["-uiTestingPersistent", "-resetStore", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
        app.terminate()
        app.launchArguments.removeAll { $0 == "-resetStore" }
        let progress = try persistentProgressStore()
        try await setDailyLimits(newCharacters: newCharacters, newWords: newWords, store: progress)
        return progress
    }

    /// Changes the daily new word limit in the store and reopens Today with it.
    private func relaunch(_ app: XCUIApplication, newWords: Int, store: ProgressStore) async throws {
        app.terminate()
        try await setDailyLimits(newCharacters: nil, newWords: newWords, store: store)
        app.launch()
        XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
        assertMetric("words-new", newWords, in: app)
    }

    private func setDailyLimits(newCharacters: Int?, newWords: Int?, store: ProgressStore) async throws {
        var settings = try await store.loadSettings()
        if let newCharacters { settings.newCharactersPerDay = newCharacters }
        if let newWords { settings.newWordsPerDay = newWords }
        try await store.save(settings: settings)
    }

    /// Waits for a new session and checks how many cards it queued.
    private func assertSessionSize(_ count: Int, in app: XCUIApplication) {
        let size = app.staticTexts["session-progress"]
        XCTAssertTrue(size.waitForExistence(timeout: 10))
        XCTAssertEqual(size.label, "1 of \(count.formatted())")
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
        _ deck: String, kind: ItemKind, store: ProgressStore, content: ContentStore, in app: XCUIApplication
    ) async throws {
        let counts = try await store.counts(kind: kind)
        let learned = counts[.learned, default: 0]
        let inProgress = counts[.learning, default: 0] + counts[.review, default: 0] + counts[.lapsed, default: 0]
        XCTAssertGreaterThan(inProgress, 0)
        let locale = Locale(identifier: "en_US")
        let learnedText = learned.formatted(.number.locale(locale))
        let inProgressText = inProgress.formatted(.number.locale(locale))
        assertProgressLabel(deck, "\(learnedText) learned · \(inProgressText) learning", content: content, in: app)
    }

    /// Checks a deck's progress counts and that its bar measures them against that deck's bundled total.
    private func assertProgressLabel(_ deck: String, _ label: String, content: ContentStore, in app: XCUIApplication) {
        let progress = app.descendants(matching: .any)["today-\(deck)-learned"]
        let total = deck == "characters" ? content.counts.characters : content.counts.wordCards
        XCTAssertEqual(progress.label, label, deck)
        XCTAssertEqual(progress.value as? String, "of \(total.formatted(.number.locale(Locale(identifier: "en_US"))))", deck)
    }

    /// Today is the only heading. One streak badge sits beside it and no calendar date appears.
    private func assertHeader(in app: XCUIApplication) {
        let title = app.staticTexts["today-study"]
        let streak = app.staticTexts["today-streak"]
        XCTAssertEqual(title.label, "Today")
        XCTAssertEqual(app.staticTexts.matching(identifier: "today-streak").count, 1)
        XCTAssertLessThan(streak.frame.minY, title.frame.maxY, "The streak sits beside Today")
        let locale = Locale(identifier: "en_US")
        for part in [Self.now.formatted(.dateTime.weekday(.wide).locale(locale)),
                     Self.now.formatted(.dateTime.month(.wide).locale(locale))] {
            let dated = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part))
            XCTAssertEqual(dated.count, 0, part)
        }
    }

    /// Each deck holds its own counts, progress bar and actions; both fit above the tab bar
    /// and the two actions in a deck are equal targets at least 44 pt high.
    private func assertDecks(in app: XCUIApplication) {
        let tabBar = app.tabBars.firstMatch.frame
        var previous = app.staticTexts["today-study"].frame
        for (deck, other) in [("characters", "words"), ("words", "characters")] {
            let container = app.descendants(matching: .any)["today-deck-\(deck)"]
            XCTAssertTrue(container.exists, deck)
            XCTAssertGreaterThanOrEqual(container.frame.minY, previous.maxY, deck)
            XCTAssertLessThanOrEqual(container.frame.maxY, tabBar.minY, "\(deck) fits above the tab bar")
            previous = container.frame
            for id in ["learned", "due", "new"] {
                let element = container.descendants(matching: .any)["today-\(deck)-\(id)"]
                XCTAssertTrue(element.exists, "\(deck)-\(id)")
                XCTAssertTrue(container.frame.contains(element.frame), "\(deck)-\(id)")
                XCTAssertFalse(container.descendants(matching: .any)["today-\(other)-\(id)"].exists, "\(other)-\(id)")
            }
            let study = container.buttons["today-start-\(deck)"].frame
            let review = container.buttons["today-review-only-\(deck)"].frame
            XCTAssertEqual(study.width, review.width, accuracy: 1, deck)
            XCTAssertEqual(study.height, review.height, accuracy: 1, deck)
            XCTAssertEqual(study.minY, review.minY, accuracy: 1, deck)
            XCTAssertGreaterThanOrEqual(study.height, 44, deck)
            XCTAssertTrue(container.frame.contains(study) && container.frame.contains(review), deck)
        }
    }

    /// An idle deck shows why in place of its counts, which stay available to VoiceOver at zero.
    private func assertNextReview(_ deck: String, scheduled: Bool = true, in app: XCUIApplication) {
        let label = app.staticTexts["today-\(deck)-next-review"].label
        if scheduled {
            XCTAssertTrue(label == "Nothing due · next review tomorrow"
                || label.hasPrefix("Nothing due · next review in "), label)
        } else {
            XCTAssertEqual(label, "Nothing due today")
        }
        assertMetric("\(deck)-due", 0, in: app)
        assertMetric("\(deck)-new", 0, in: app)
    }

    private func metric(_ id: String, in app: XCUIApplication) -> Int {
        Int(app.staticTexts["today-\(id)"].value as? String ?? "") ?? -1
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
