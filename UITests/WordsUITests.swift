import HanziKit
import XCTest

@MainActor
final class WordsUITests: XCTestCase {
    func testWordsNeedNoCharactersAndDetailActionsSurviveRelaunch() async throws {
        let deck = try bundledDeck()
        let word = try XCTUnwrap(deck.item(ItemID(kind: .word, key: "机会")))
        let app = launch(["-uiTestingPersistent", "-resetStore"])
        openWords(in: app)
        XCTAssertEqual(try count("New", app: app), deck.counts.wordCards)
        assertActivity("introduced=0;flags=0;overrides=0", app: app)

        filter("New", app: app).tap()
        search("jihui", in: app)
        openWord(word.text, in: app)
        assertParts(["机": "New", "会": "New"], app: app)
        app.buttons["I already know this"].tap()
        XCTAssertTrue(app.staticTexts["First quiz queued"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["I already know this"].exists)
        app.buttons["Flag this card"].tap()
        XCTAssertTrue(app.buttons["Flagged"].waitForExistence(timeout: 5))
        attach("new-characters-detail", app: app)
        app.terminate()

        // The queued quiz starts while both component characters are still new.
        let reopened = launch(["-uiTestingPersistent"])
        openWords(in: reopened)
        assertActivity("introduced=0;flags=1;overrides=0", app: reopened)
        XCTAssertEqual(try count("New", app: reopened), deck.counts.wordCards)
        search("jihui", in: reopened)
        openWord(word.text, in: reopened)
        XCTAssertTrue(reopened.staticTexts["First quiz queued"].waitForExistence(timeout: 5))
        XCTAssertFalse(reopened.buttons["I already know this"].exists)
        XCTAssertTrue(reopened.buttons["Flagged"].exists)
        XCTAssertFalse(reopened.buttons["Flagged"].isEnabled)
        reopened.buttons["Close details"].tap()
        reopened.buttons["Study words"].tap()
        let prompt = reopened.buttons["session-prompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        XCTAssertEqual(prompt.label, word.text)
        XCTAssertFalse(reopened.buttons["Got it"].exists)
        answer("jihui", "xylophone", app: reopened)
        let override = reopened.buttons["I was right"]
        XCTAssertTrue(override.waitForExistence(timeout: 5))
        override.tap()
        assertCorrect("meaning", app: reopened)
        reopened.buttons["Easy"].tap()
        reopened.buttons["Continue"].tap()
        // The session moves on to introduce the next new word, which counts as introduced too.
        XCTAssertTrue(reopened.buttons["Got it"].waitForExistence(timeout: 5))
        assertActivity("introduced=2;flags=1;overrides=1", app: reopened)
        reopened.terminate()

        let reviewed = launch(["-uiTestingPersistent"])
        openWords(in: reviewed)
        assertActivity("introduced=2;flags=1;overrides=1", app: reviewed)
        XCTAssertEqual(try count("New", app: reviewed), deck.counts.wordCards - 2)
        filter("Learning", app: reviewed).tap()
        search("jihui", in: reviewed)
        openWord(word.text, in: reviewed)
        XCTAssertEqual(reviewed.staticTexts["next-review"].label, "Mon 22 Dec · in 7 days")
        assertParts(["机": "New", "会": "New"], app: reviewed)
        reviewed.terminate()

        // Restore a backup in which only 机 is learned. Learning a component character changes
        // its marker in the word breakdown, not the word's availability or its known quiz.
        let now = Date(timeIntervalSince1970: 1_765_800_000)
        let source = try ProgressStore(clock: TestClock(now: now))
        try await source.save(state: CardState(
            item: ItemID(kind: .character, key: "机"), status: .learned, stability: 30.75, difficulty: 5,
            due: now, lastReview: now.addingTimeInterval(-30 * 86_400), reps: 2
        ))
        try await persistentProgressStore().replaceProgress(with: source.exportJSON())
        let restored = launch(["-uiTestingPersistent"])
        openWords(in: restored)
        assertActivity("introduced=1;flags=0;overrides=0", app: restored)
        XCTAssertEqual(try count("New", app: restored), deck.counts.wordCards)
        filter("New", app: restored).tap()
        search("jihui", in: restored)
        openWord(word.text, in: restored)
        assertParts(["机": "Learned", "会": "New"], app: restored)
        attach("learned-character-detail", app: restored)
        restored.buttons["I already know this"].tap()
        XCTAssertTrue(restored.staticTexts["First quiz queued"].waitForExistence(timeout: 5))
        restored.buttons["Close details"].tap()
        restored.buttons["Study words"].tap()
        let restoredPrompt = restored.buttons["session-prompt"]
        XCTAssertTrue(restoredPrompt.waitForExistence(timeout: 5))
        XCTAssertEqual(restoredPrompt.label, word.text)
        XCTAssertFalse(restored.buttons["Got it"].exists)
    }

    func testSeededLearningStatus() async throws {
        let deck = try bundledDeck()
        let app = launch(["-uiTestingPersistent", "-resetStore"])
        XCTAssertTrue(app.staticTexts["today-study"].waitForExistence(timeout: 10))
        app.terminate()
        app.launchArguments.removeAll { $0 == "-resetStore" }

        let store = try persistentProgressStore()
        let now = Date(timeIntervalSince1970: 1_765_800_000)
        let words = ["我们", "什么", "一个"].map { ItemID(kind: .word, key: $0) }
        let characters = Set(words.flatMap { deck.characterIDs(ofWord: $0) })
        for id in characters {
            try await store.save(state: CardState(item: id, status: .learning, lastReview: now))
        }
        try await store.save(state: CardState(
            item: words[0], status: .review, stability: 6.9, difficulty: 5,
            due: now.addingTimeInterval(5 * 86_400), lastReview: now, reps: 1
        ))
        try await store.save(state: CardState(
            item: words[1], status: .learned, stability: 30.75, difficulty: 5,
            due: now, lastReview: now.addingTimeInterval(-30 * 86_400), reps: 2
        ))

        app.launch()
        openWords(in: app)
        // Introduced component characters stay In progress: introduction is not learning.
        let cases: [(word: String, stage: String, progress: String, next: String?, capture: String)] = [
            ("我们", "Reviewing", learnedRule(days: 6),
             "Sat 20 Dec · in 5 days", "reviewing"),
            ("什么", "Learned", "Learned. Memory: 30 days.", "now", "learned"),
            ("一个", "New", "Not studied yet.", nil, "new"),
        ]
        for scenario in cases {
            let item = try XCTUnwrap(deck.item(ItemID(kind: .word, key: scenario.word)))
            openWord(scenario.word, in: app)
            assertLearningStatus(scenario.stage, progress: scenario.progress, next: scenario.next, item: item, in: app)
            assertParts(Dictionary(uniqueKeysWithValues: scenario.word.map { (String($0), "In progress") }), app: app)
            attach("word-\(scenario.capture)", app: app)
            app.buttons["Close details"].tap()
        }
    }

    func testSeededWordLayoutsAndSession() throws {
        let deck = try bundledDeck()
        let item = try XCTUnwrap(deck.item(ItemID(kind: .word, key: "我们")))
        let sentence = try XCTUnwrap(item.sentence)
        let app = launch(["-seedProgress"])
        openWords(in: app)
        XCTAssertFalse(filter("All", app: app).exists)
        XCTAssertEqual(try count("New", app: app), deck.counts.wordCards)
        XCTAssertFalse(filter("Locked", app: app).exists)
        XCTAssertTrue(row("我们", app: app).waitForExistence(timeout: 5))
        attach("all", app: app)

        // One filter at a time; tapping the one that is on shows every word again.
        filter("Learned", app: app).tap()
        XCTAssertTrue(filter("Learned", app: app).isSelected)
        XCTAssertTrue(app.staticTexts["No learned words yet"].waitForExistence(timeout: 5))
        filter("New", app: app).tap()
        XCTAssertTrue(filter("New", app: app).isSelected)
        XCTAssertFalse(filter("Learned", app: app).isSelected)
        filter("Learned", app: app).tap()
        filter("Learned", app: app).tap()
        for name in ["New", "Learning", "Learned"] {
            XCTAssertFalse(filter(name, app: app).isSelected, name)
        }
        XCTAssertTrue(row("我们", app: app).waitForExistence(timeout: 5))

        let longWord = try XCTUnwrap(deck.item(ItemID(kind: .word, key: "不好意思")))
        XCTAssertEqual(longWord.text.count, 4)
        search("buhaoyisi", in: app)
        openWord(longWord.text, in: app)
        XCTAssertTrue(app.buttons["I already know this"].isEnabled)
        XCTAssertTrue(app.buttons["Flag this card"].isHittable)
        attach("four-character-word", app: app)
        app.buttons["Close details"].tap()

        search("women", replacing: "buhaoyisi", in: app)
        openWord(item.text, in: app)
        assertSentence(sentence, app: app)
        attach("sentence-detail", app: app)
        app.buttons["Close details"].tap()

        app.buttons["Study words"].tap()
        XCTAssertTrue(app.buttons["Got it"].waitForExistence(timeout: 10))
        XCTAssertEqual(element("session-ruby", app: app).label, item.text)
        assertSentence(sentence, app: app)
        assertSentenceAudio(word: item.text, app: app)
        attach("word-introduction", app: app)

        let prompt = app.buttons["session-prompt"]
        for _ in 0..<4 where !prompt.exists {
            app.buttons["Got it"].tap()
        }
        XCTAssertEqual(prompt.label, item.text)
        answer("women", "we", app: app)
        assertCorrect("pinyin", app: app)
        assertCorrect("meaning", app: app)
        assertSentence(sentence, app: app)
        assertSentenceAudio(word: item.text, app: app)
        XCTAssertTrue(app.buttons["Continue"].isHittable)
        attach("word-back", app: app)
        app.buttons["Easy"].tap()
        app.buttons["Continue"].tap()
        app.buttons["Close session"].tap()
        filter("Learning", app: app).tap()
        XCTAssertGreaterThan(try count("Learning", app: app), 0)
        XCTAssertTrue(row(item.text, app: app).waitForExistence(timeout: 5))
    }

    func testSeededEnglishOnlyWord() throws {
        let item = try XCTUnwrap(bundledDeck().item(ItemID(kind: .word, key: "自信")))
        XCTAssertGreaterThan(item.rank, 3_000)
        XCTAssertFalse(item.hasTranslations)
        let app = launch(["-seedProgress"])
        openWords(in: app)
        filter("Learned", app: app).tap()
        XCTAssertTrue(app.staticTexts["No learned words yet"].waitForExistence(timeout: 5))
        attach("empty-learned", app: app)

        filter("New", app: app).tap()
        search("zxzxzx", in: app)
        XCTAssertTrue(app.staticTexts["No matches"].waitForExistence(timeout: 5))
        attach("no-matches", app: app)
        search(item.text, replacing: "zxzxzx", in: app)
        let word = row(item.text, app: app)
        let englishOnly = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value ENDSWITH %@", "English only"), object: word
        )
        XCTAssertEqual(XCTWaiter.wait(for: [englishOnly], timeout: 5), .completed)
        attach("english-only-list", app: app)
        openWord(item.text, in: app)
        XCTAssertTrue(app.staticTexts["English only"].exists)
        XCTAssertFalse(element("session-sentence", app: app).exists)
        app.buttons["I already know this"].tap()
        XCTAssertTrue(app.staticTexts["First quiz queued"].waitForExistence(timeout: 5))
        app.buttons["Close details"].tap()

        app.buttons["Study words"].tap()
        let prompt = app.buttons["session-prompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertEqual(prompt.label, item.text)
        XCTAssertTrue(app.staticTexts["English only"].exists)
        XCTAssertEqual(app.textFields["session-meaning"].placeholderValue, "in English")
        attach("english-only-front", app: app)
        let pinyin = app.textFields["session-pinyin"]
        pinyin.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertTrue(pinyin.isHittable)
        XCTAssertGreaterThanOrEqual(keyboard.frame.minY, pinyin.frame.maxY)
        attach("english-only-keyboard", app: app)
        answer("zixin", "to have confidence in oneself", app: app)
        assertCorrect("pinyin", app: app)
        assertCorrect("meaning", app: app)
        XCTAssertTrue(app.staticTexts["English only"].exists)
        XCTAssertFalse(element("session-sentence", app: app).exists)
        XCTAssertFalse(app.buttons["Play sentence"].exists)
        attach("english-only-back", app: app)
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.buttons["Close session"].isHittable)
    }

    func testSevenCharacterWordAndSentenceInThreeLanguages() throws {
        let item = try XCTUnwrap(bundledDeck().item(ItemID(kind: .word, key: "中华人民共和国")))
        let sentence = try XCTUnwrap(item.sentence)
        let reading = try XCTUnwrap(item.standardPronunciations.first)
        XCTAssertEqual(item.text.count, 7)
        XCTAssertEqual(sentence.hanzi.filter { !$0.isPunctuation }.count, 10)

        let missingRecording = ProcessInfo.processInfo.environment["HANZI_WORDS_CAPTURE"] == "missing-audio"
        let app = launch(missingRecording ? ["-seedProgress", "-noSynthesis"] : ["-seedProgress"])
        app.tabBars.firstMatch.buttons["Settings"].tap()
        let languages = element("settings-display-languages", app: app)
        let form = app.collectionViews.firstMatch
        XCTAssertTrue(form.waitForExistence(timeout: 10))
        for _ in 0..<4 where !languages.isHittable { form.swipeUp() }
        languages.tap()
        let spanish = app.buttons["Add Spanish"]
        XCTAssertTrue(spanish.waitForExistence(timeout: 5))
        if !spanish.isHittable { app.collectionViews.firstMatch.swipeUp() }
        spanish.tap()
        XCTAssertTrue(app.buttons["Remove Spanish"].waitForExistence(timeout: 5))

        openWords(in: app)
        search(Pinyin.normalize(reading.pinyin).base, in: app)
        openWord(item.text, in: app)
        let ruby = element("session-ruby", app: app)
        XCTAssertEqual(ruby.label, item.text)
        XCTAssertEqual(ruby.value as? String, reading.pinyinMarks)
        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(scroll.frame.contains(ruby.frame))
        attach("seven-character-word", app: app)

        let glosses = try [Lang.fr, .en, .es].map { language in
            let gloss = try XCTUnwrap(item.glosses.first { $0.lang == language && $0.isPrimary })
            return scroll.staticTexts[gloss.text]
        }
        reveal(glosses, in: scroll)
        attach("three-gloss-languages", app: app)

        let translations = try [Lang.fr, .en, .es].map { language in
            scroll.staticTexts[try XCTUnwrap(sentence.translations[language])]
        }
        let sentenceRuby = element("session-sentence", app: app)
        let play = scroll.buttons["Play sentence"]
        reveal([play, sentenceRuby] + translations, in: scroll)
        XCTAssertEqual(sentenceRuby.label, sentence.hanzi)
        XCTAssertEqual(sentenceRuby.value as? String, sentence.pinyinMarks)
        attach("ten-character-sentence", app: app)

        if missingRecording {
            play.tap()
            let unavailable = scroll.staticTexts["Audio unavailable"]
            XCTAssertTrue(unavailable.waitForExistence(timeout: 5))
            reveal([sentenceRuby, unavailable], in: scroll)
            attach("sentence-audio-error", app: app)
        }
    }

    private func bundledDeck() throws -> ContentStore {
        let bundle = Bundle(for: WordsUITests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "content", withExtension: "sqlite"))
        return try ContentStore(path: url.path)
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

    private func launch(_ arguments: [String]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    private func openWords(in app: XCUIApplication) {
        let tab = app.tabBars.firstMatch.buttons["Words"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        XCTAssertTrue(filter("New", app: app).waitForExistence(timeout: 10))
    }

    private func openWord(_ word: String, in app: XCUIApplication) {
        let cell = row(word, app: app)
        XCTAssertTrue(cell.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(cell.frame.height, 44)
        cell.tap()
        XCTAssertTrue(app.staticTexts["Word details"].waitForExistence(timeout: 5))
    }

    private func assertParts(_ expected: [String: String], app: XCUIApplication) {
        for (character, status) in expected {
            let mark = element("word-details-status-\(character)", app: app)
            XCTAssertTrue(mark.waitForExistence(timeout: 5), character)
            XCTAssertEqual(mark.label, status, character)
        }
    }

    private func filter(_ name: String, app: XCUIApplication) -> XCUIElement {
        app.buttons["words-filter-\(name.lowercased())"]
    }

    private func count(_ name: String, app: XCUIApplication) throws -> Int {
        let value = try XCTUnwrap(filter(name, app: app).value as? String)
        return try XCTUnwrap(Int(value.filter(\.isNumber)))
    }

    private func row(_ word: String, app: XCUIApplication) -> XCUIElement {
        app.buttons["word-\(word)"]
    }

    private func search(_ term: String, replacing previous: String = "", in app: XCUIApplication) {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        if !previous.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
        }
        field.typeText(term)
        field.typeKey("\n", modifierFlags: [])
    }

    private func answer(_ pinyin: String, _ meaning: String, app: XCUIApplication) {
        let field = app.textFields["session-pinyin"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(pinyin + "\n")
        app.textFields["session-meaning"].typeText(meaning + "\n")
    }

    private func assertCorrect(_ field: String, app: XCUIApplication) {
        let verdict = element("session-\(field)-verdict", app: app)
        XCTAssertTrue(verdict.waitForExistence(timeout: 5))
        XCTAssertTrue(verdict.label.contains("Correct"), verdict.label)
    }

    private func assertSentence(_ sentence: Sentence, app: XCUIApplication) {
        let ruby = element("session-sentence", app: app)
        let french = app.staticTexts[sentence.translations[.fr] ?? ""]
        let english = app.staticTexts[sentence.translations[.en] ?? ""]
        reveal(english, in: app)
        let visibleContent = app.scrollViews.firstMatch.frame
        for element in [ruby, french, english] {
            XCTAssertTrue(visibleContent.contains(element.frame), element.label)
        }
        XCTAssertEqual(ruby.label, sentence.hanzi)
        XCTAssertFalse((ruby.value as? String ?? "").isEmpty)
    }

    private func assertSentenceAudio(word: String, app: XCUIApplication) {
        let play = app.buttons["Play sentence"]
        reveal(play, in: app)
        play.tap()
        let state = element("debug-audio-state", app: app)
        let key = "sent/\(word)"
        let played = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value IN %@", ["\(key)|file", "\(key)|synthesis"]),
            object: state
        )
        XCTAssertEqual(XCTWaiter.wait(for: [played], timeout: 5), .completed, state.value as? String ?? "")
    }

    private func assertActivity(_ value: String, app: XCUIApplication) {
        let summary = element("debug-progress-summary", app: app)
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: summary)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 5), .completed, summary.value as? String ?? "")
    }

    private func reveal(_ target: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<3 where !scroll.frame.contains(target.frame) { scroll.swipeUp() }
        XCTAssertTrue(target.isHittable)
        XCTAssertTrue(scroll.frame.contains(target.frame), target.label)
    }

    private func reveal(_ targets: [XCUIElement], in scroll: XCUIElement) {
        let viewport = scroll.frame
        let center = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // Drag until the targets fit or the content stops moving: the word parts above the
        // examples make the distance depend on the word, so no fixed number of drags fits all.
        var previous = CGRect.null
        for _ in 0..<12 {
            let bounds = targets.reduce(CGRect.null) { $0.union($1.frame) }
            if viewport.contains(bounds) || bounds == previous { break }
            previous = bounds
            let top = bounds.minY - viewport.minY
            let bottom = viewport.maxY - bounds.maxY
            let distance = top < 0 ? max(35, 12 - top) : min(-35, bottom - 12)
            let limit = viewport.height / 3
            let end = center.withOffset(CGVector(dx: 0, dy: max(-limit, min(limit, distance))))
            center.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        for target in targets {
            XCTAssertTrue(viewport.contains(target.frame), target.label)
        }
    }

    private func element(_ identifier: String, app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier]
    }

    private func attach(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
