import HanziKit
import XCTest

final class SessionUITests: XCTestCase {
    @MainActor
    func testFlipSessionStoresAllFourGradesWithoutKeyboard() async throws {
        continueAfterFailure = false
        let initial = launch(reset: true)
        let store = try persistentProgressStore()
        var settings = try await store.loadSettings()
        settings.typeAnswers = false
        settings.newCharactersPerDay = 5
        try await store.save(settings: settings)
        initial.terminate()

        let app = launch(reset: false)
        app.buttons["today-start-characters"].tap()
        let gotIt = app.buttons["Got it"]
        XCTAssertTrue(gotIt.waitForExistence(timeout: 5))

        let show = app.buttons["Show answer"]
        let done = app.buttons["Done"]
        let prompt = app.staticTexts["session-prompt"]
        let progress = app.staticTexts["session-progress"]
        let playback = app.descendants(matching: .any)["debug-audio-state"]
        let firstGrades: [Rating] = [.again, .hard, .good, .easy, .easy]
        let gradeLabels: [Rating: String] = [.again: "Didn't know", .hard: "Hard", .good: "Knew it", .easy: "Easy"]
        var introductions = 0
        var passed: Set<String> = []
        var presentations: [(item: String, rating: Rating)] = []
        for index in 0..<10 {
            while gotIt.exists {
                XCTAssertLessThan(introductions, 5)
                XCTAssertEqual(app.keyboards.count, 0)
                gotIt.tap()
                introductions += 1
            }
            if done.exists { break }
            XCTAssertTrue(show.exists || show.waitForExistence(timeout: 5))
            XCTAssertEqual(progress.label, "\(passed.count) of 5")
            XCTAssertEqual(app.keyboards.count, 0)
            XCTAssertFalse(app.textFields["session-pinyin"].exists)
            XCTAssertFalse(app.textFields["session-meaning"].exists)
            let item = prompt.label
            if index == 0 {
                XCTAssertTrue((playback.value as? String ?? "").isEmpty)
                XCTAssertFalse(app.buttons["Play pronunciation"].exists)
                attach("flip-front", app: app)
            }

            try tapWithoutQuiescence(show, app: app)
            try await sampleKeyboard(in: app, expectedVisible: false)
            let rating = index < firstGrades.count ? firstGrades[index] : .easy
            let grade = app.buttons[try XCTUnwrap(gradeLabels[rating])]
            XCTAssertTrue(grade.exists || grade.waitForExistence(timeout: 5))
            if index == 0 {
                for label in gradeLabels.values {
                    let button = app.buttons[label]
                    XCTAssertTrue(button.isHittable)
                    XCTAssertFalse((button.value as? String ?? "").isEmpty)
                }
                let played = XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "value ENDSWITH '|file' OR value ENDSWITH '|synthesis'"),
                    object: playback
                )
                XCTAssertEqual(XCTWaiter.wait(for: [played], timeout: 5), .completed)
                XCTAssertTrue(app.buttons["Play pronunciation"].exists)
                attach("flip-back", app: app)
            }
            presentations.append((item, rating))
            if rating != .again { passed.insert(item) }
            grade.tap()
            XCTAssertEqual(app.keyboards.count, 0)
        }
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertEqual(introductions, 5)
        XCTAssertEqual(passed.count, 5)
        XCTAssertGreaterThan(presentations.count, 5)
        XCTAssertEqual(progress.label, "5 of 5")

        struct Export: Decodable {
            struct Review: Decodable { let log: ReviewLog }
            let reviewLog: [Review]
        }
        let logs = try JSONDecoder().decode(Export.self, from: await store.exportJSON()).reviewLog.map(\.log)
        XCTAssertEqual(logs.map(\.item.key), presentations.map(\.item))
        XCTAssertEqual(logs.map(\.rating), presentations.map(\.rating))
        for log in logs {
            XCTAssertEqual(log.pinyinInput, "")
            XCTAssertEqual(log.meaningInput, "")
            XCTAssertEqual(log.pinyinVerdict, .selfRated)
            XCTAssertEqual(log.meaningVerdict, .selfRated)
        }
    }

    @MainActor
    func testCardBackShowsMeaningBeforeCommonWords() async throws {
        try await assertCharacterCardBack("的", opensWordPanel: true)
    }

    @MainActor
    func testWrappedCardBackKeepsFirstCommonWordVisible() async throws {
        for size in ["L", "XL"] {
            try await assertCharacterCardBack("了", mistonedPinyin: "liao1", contentSize: size)
        }
    }

    @MainActor
    private func assertCharacterCardBack(
        _ character: String, opensWordPanel: Bool = false, mistonedPinyin: String? = nil, contentSize: String? = nil
    ) async throws {
        continueAfterFailure = false
        let (app, card, glosses) = try await launchCardBack(
            for: ItemID(kind: .character, key: character), contentSize: contentSize
        )
        let study = app.buttons["today-start-characters"]
        for typeAnswers in [false, true] {
            XCTAssertTrue(study.waitForExistence(timeout: 10))
            study.tap()
            if typeAnswers {
                let useTyping = app.buttons["Type the answer instead"]
                XCTAssertTrue(useTyping.waitForExistence(timeout: 10))
                useTyping.tap()
            }
            if typeAnswers, let mistonedPinyin {
                answer(mistonedPinyin, glosses[1], app: app)
                let correction = app.descendants(matching: .any)["session-corrected-ruby"]
                XCTAssertTrue(correction.waitForExistence(timeout: 5))
                XCTAssertEqual(correction.value as? String, "liǎo")
            } else {
                let reveal = app.buttons[typeAnswers ? "session-skip" : "Show answer"]
                XCTAssertTrue(reveal.waitForExistence(timeout: 10))
                reveal.tap()
            }

            let audio = app.buttons["Play pronunciation"]
            let hanzi = app.descendants(matching: .any)["session-ruby"]
            let reading = app.staticTexts["session-reading"]
            let primary = app.staticTexts[glosses[0]]
            let secondary = app.staticTexts.matching(identifier: glosses[1]).firstMatch
            let examples = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Common words")).firstMatch
            XCTAssertTrue(primary.waitForExistence(timeout: 5))
            XCTAssertTrue(audio.isHittable)
            XCTAssertGreaterThanOrEqual(audio.frame.width, 44)
            XCTAssertGreaterThanOrEqual(audio.frame.height, 44)
            XCTAssertTrue(reading.isHittable)
            XCTAssertLessThanOrEqual(hanzi.frame.maxX, reading.frame.minX)
            XCTAssertLessThanOrEqual(reading.frame.maxX, audio.frame.minX)
            XCTAssertTrue(hanzi.frame.minY...hanzi.frame.maxY ~= reading.frame.midY)
            XCTAssertEqual(reading.frame.midY, audio.frame.midY, accuracy: 1)
            XCTAssertTrue(secondary.isHittable)
            XCTAssertTrue(examples.exists)
            XCTAssertLessThan(hanzi.frame.maxY, primary.frame.minY)
            XCTAssertLessThan(primary.frame.minY, secondary.frame.minY)
            XCTAssertLessThan(secondary.frame.minY, examples.frame.minY)
            let example = try XCTUnwrap(card.examples.first)
            let word = app.buttons["\(example.word), show details"]
            XCTAssertTrue(word.isHittable)
            let grading = typeAnswers ? app.buttons["Again"] : app.staticTexts["How well did you know it?"]
            let scroll = app.scrollViews.firstMatch
            let row = app.descendants(matching: .any)["session-example-row-\(example.word)"]
            XCTAssertTrue(row.exists)
            XCTAssertTrue(scroll.frame.contains(row.frame), "\(row.frame) must fit within \(scroll.frame)")
            XCTAssertLessThanOrEqual(row.frame.maxY, grading.frame.minY)
            if typeAnswers { XCTAssertTrue(row.buttons["Play \(example.word)"].isHittable) }
            if !typeAnswers {
                XCTAssertTrue(app.buttons["session-ruby"].isHittable)
            }
            let filename = typeAnswers ? "typed-card-back" : "flip-card-back"
            let suffix = contentSize == "XL" ? "-wrapped-xl" : "-wrapped"
            attach(opensWordPanel ? filename : filename + suffix, app: app)

            if !typeAnswers && opensWordPanel {
                word.tap()
                XCTAssertTrue(app.descendants(matching: .any)["word-details-heading"].waitForExistence(timeout: 5))
                attach("word-panel", app: app)
                app.descendants(matching: .any)["word-details"].buttons["Close details"].tap()
            }
            if !opensWordPanel {
                let last = try XCTUnwrap(card.examples.last)
                scroll.swipeUp()
                let lastWord = app.buttons["\(last.word), show details"]
                XCTAssertTrue(lastWord.isHittable)
                XCTAssertTrue(scroll.frame.contains(lastWord.frame))
                XCTAssertTrue(grading.isHittable)
            }
            if !typeAnswers { app.buttons["Close session"].tap() }
        }
    }

    @MainActor
    func testWordCardBackShowsMeaningBeforeToneCorrection() async throws {
        continueAfterFailure = false
        let (app, card, glosses) = try await launchCardBack(for: ItemID(kind: .word, key: "一点"))
        let study = app.buttons["today-start-words"]
        for typeAnswers in [false, true] {
            XCTAssertTrue(study.waitForExistence(timeout: 10))
            study.tap()
            let reveal = app.buttons[typeAnswers ? "Type the answer instead" : "Show answer"]
            XCTAssertTrue(reveal.waitForExistence(timeout: 10))
            reveal.tap()
            if typeAnswers { answer("yi1dianr5", "a bit", app: app) }

            let ruby = app.descendants(matching: .any)["session-ruby"]
            let primary = app.staticTexts[glosses[0]]
            let secondary = app.staticTexts[glosses[1]]
            XCTAssertTrue(primary.waitForExistence(timeout: 5))
            XCTAssertEqual(ruby.label, card.text)
            XCTAssertLessThan(ruby.frame.maxY, primary.frame.minY)
            XCTAssertLessThan(primary.frame.maxY, secondary.frame.minY)
            if typeAnswers {
                let correction = app.descendants(matching: .any)["session-corrected-ruby"]
                XCTAssertTrue(correction.isHittable)
                XCTAssertLessThan(secondary.frame.maxY, correction.frame.minY)
                assertGradesVisible(app)
            }
            attach(typeAnswers ? "typed-word-back" : "flip-word-back", app: app)
            if !typeAnswers { app.buttons["Close session"].tap() }
        }
    }

    @MainActor
    private func launchCardBack(for id: ItemID, contentSize: String? = nil) async throws -> (XCUIApplication, Item, [String]) {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "content", withExtension: "sqlite"))
        let content = try ContentStore(path: url.path)
        let card = try XCTUnwrap(content.item(id))
        let languages: [Lang] = [.fr, .en]
        let glosses = languages.map { language in
            card.glosses.filter { $0.lang == language && $0.isPrimary }.map(\.text).joined(separator: ", ")
        }

        let initial = launch(reset: true)
        let store = try persistentProgressStore()
        var settings = try await store.loadSettings()
        settings.typeAnswers = false
        settings.displayLangs = languages
        settings.newCharactersPerDay = 0
        try await store.save(settings: settings)
        try await store.save(state: CardState(item: id, status: .review, stability: 2, difficulty: 5, reps: 2))
        initial.terminate()

        return (launch(reset: false, contentSize: contentSize), card, glosses)
    }

    @MainActor
    func testFlippedWordKeepsStatusAndHonoursShowPinyin() async throws {
        continueAfterFailure = false
        let initial = launch(reset: true)
        let store = try persistentProgressStore()
        var settings = try await store.loadSettings()
        settings.typeAnswers = false
        settings.showPinyin = false
        try await store.save(settings: settings)
        // Due on the app's test clock.
        let now = Date(timeIntervalSince1970: 1_765_800_000)
        try await store.save(state: CardState(
            item: ItemID(kind: .word, key: "我们"), status: .review, stability: 2, difficulty: 5,
            due: now.addingTimeInterval(-3_600), lastReview: now.addingTimeInterval(-2 * 86_400), reps: 2
        ))
        initial.terminate()

        let app = launch(reset: false)
        app.buttons["today-start-words"].tap()
        let show = app.buttons["Show answer"]
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["session-prompt"].label, "我们")
        let status = app.descendants(matching: .any)["session-status"]
        let frontStatus = status.label
        XCTAssertTrue(frontStatus.contains("In progress"), frontStatus)
        show.tap()

        let reading = app.staticTexts["session-reading"]
        XCTAssertTrue(reading.waitForExistence(timeout: 5))
        XCTAssertEqual(reading.label, "wǒ men")
        XCTAssertEqual(app.descendants(matching: .any)["session-ruby"].value as? String ?? "", "")
        XCTAssertEqual(status.label, frontStatus)
        attach("flip-word-pinyin-off", app: app)
    }

    @MainActor
    func testSessionProgressCountsFirstPassesAndFinalMisses() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        let progress = app.staticTexts["session-progress"]
        let track = app.otherElements["session-progress-track"]
        let fill = app.otherElements["session-progress-fill"]
        let prompt = app.buttons["session-prompt"]
        let start = app.buttons["today-start-characters"]
        let mistake = app.staticTexts["session-previous-mistake"]

        for passes in [true, false] {
            let total = passes ? 2 : 1
            app.launch()
            app.tabBars.firstMatch.buttons["Settings"].tap()
            let decrease = app.buttons["Decrease new characters per day"]
            XCTAssertTrue(decrease.waitForExistence(timeout: 10))
            for _ in total..<UserSettings().newCharactersPerDay { decrease.tap() }
            app.tabBars.firstMatch.buttons["Today"].tap()
            XCTAssertTrue(start.waitForExistence(timeout: 10))
            start.tap()

            XCTAssertTrue(app.buttons["Got it"].waitForExistence(timeout: 10))
            XCTAssertEqual(progress.label, "0 of \(total)")
            XCTAssertEqual(progress.value as? String, "0% complete")
            advanceIntroductions(app)
            XCTAssertGreaterThan(track.frame.width, 0)
            let openingFillWidth = fill.frame.width
            XCTAssertEqual(openingFillWidth, 0)

            for (index, rating) in (passes ? ["Again", "Easy", "Easy"] : ["Again", "Again"]).enumerated() {
                XCTAssertTrue(prompt.waitForExistence(timeout: 5))
                if passes && index == 0 { attach("before-miss", app: app) }
                // The single card missed at its first sight comes back with the label above the bar.
                if index == 0 {
                    XCTAssertFalse(mistake.exists)
                } else if !passes {
                    XCTAssertTrue(mistake.waitForExistence(timeout: 5))
                    XCTAssertEqual(mistake.label, "Previous mistake")
                    XCTAssertLessThanOrEqual(mistake.frame.maxY, track.frame.minY)
                    XCTAssertEqual(mistake.frame.minX, track.frame.minX, accuracy: 1)
                    attach("previous-mistake", app: app)
                }
                app.buttons["session-skip"].tap()
                let grade = app.buttons[rating]
                XCTAssertTrue(grade.waitForExistence(timeout: 5))
                grade.tap()
                app.buttons["Continue"].tap()

                let done = index
                XCTAssertEqual(progress.label, "\(done) of \(total)")
                XCTAssertEqual(progress.value as? String, "\(100 * done / total)% complete")
                if done == 0 {
                    XCTAssertEqual(fill.frame.width, openingFillWidth)
                } else {
                    XCTAssertEqual(fill.frame.width, track.frame.width * CGFloat(done) / CGFloat(total), accuracy: 2)
                }
                if passes && index < 2 {
                    XCTAssertTrue(prompt.waitForExistence(timeout: 5))
                    attach(index == 0 ? "after-miss" : "after-pass", app: app)
                }
            }
            XCTAssertTrue(app.staticTexts["Session complete"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["Nothing due"].exists)
            if !passes { attach("all-miss-summary", app: app) }
            app.terminate()
        }
    }

    @MainActor
    func testAnswerFieldsUseSameKeyboardAndFocusPinyin() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // A default text field uses Cyrillic with this input source.
        app.launchArguments = [
            "-uiTesting", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-AppleKeyboards", "(\"ru_RU@sw=Russian;hw=Automatic\")", "-AppleKeyboardsExpanded", "1"
        ]
        app.launch()

        app.tabBars.firstMatch.buttons["Settings"].tap()
        let decrease = app.buttons["Decrease new characters per day"]
        XCTAssertTrue(decrease.waitForExistence(timeout: 10))
        for _ in 3..<UserSettings().newCharactersPerDay { decrease.tap() }
        app.tabBars.firstMatch.buttons["Today"].tap()
        app.buttons["today-start-characters"].tap()

        let prompt = app.buttons["session-prompt"]
        let pinyin = app.textFields["session-pinyin"]
        let meaning = app.textFields["session-meaning"]
        let keyboard = app.keyboards.firstMatch
        let screenBottom = app.frame.maxY
        let asciiLetters = Set("abcdefghijklmnopqrstuvwxyz".map(String.init))
        let predictions = app.cells.matching(NSPredicate(format: "identifier CONTAINS[c] 'prediction'"))
        let gotIt = app.buttons["Got it"]
        let next = app.buttons["Continue"]
        XCTAssertTrue(gotIt.waitForExistence(timeout: 5))
        for _ in 0..<2 {
            XCTAssertTrue(gotIt.exists)
            XCTAssertFalse(keyboard.exists)
            gotIt.tap()
        }
        XCTAssertFalse(keyboard.exists)
        var cards: [String] = []
        for index in 0..<4 {
            // Start timing before the transition so the first prompt observation cannot hide a focus delay.
            let frontDeadline = ContinuousClock.now + .seconds(1)
            (index == 0 ? gotIt : next).tap()
            assertKeyboardFocus(pinyin, keyboard: keyboard, screenBottom: screenBottom,
                                prompt: prompt, deadline: frontDeadline)
            for element in [prompt, pinyin, meaning, app.buttons["Check"], app.buttons["session-skip"]] {
                XCTAssertLessThanOrEqual(element.frame.maxY, keyboard.frame.minY)
            }
            cards.append(prompt.label)
            XCTAssertEqual(pinyin.value as? String, pinyin.placeholderValue)
            XCTAssertEqual(meaning.value as? String, meaning.placeholderValue)
            if index == 0 {
                let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                screenshot.name = "front-keyboard"
                screenshot.lifetime = .keepAlways
                add(screenshot)
            }

            let pinyinKeys = keyboardLayout(keyboard)
            XCTAssertTrue(asciiLetters.isSubset(of: pinyinKeys), "Pinyin must use an ASCII layout")
            XCTAssertFalse(predictions.firstMatch.exists)
            typeOnKeyboard("ni", keyboard: keyboard)
            XCTAssertEqual(pinyin.value as? String, "ni")
            XCTAssertFalse(predictions.firstMatch.exists)

            keyboard.buttons["Next:"].tap()
            assertKeyboardFocus(meaning, keyboard: keyboard, screenBottom: screenBottom,
                                deadline: ContinuousClock.now + .seconds(1))
            let meaningKeys = keyboardLayout(keyboard)
            XCTAssertTrue(asciiLetters.isSubset(of: meaningKeys), "Meaning must use an ASCII layout")
            XCTAssertEqual(meaningKeys, pinyinKeys)
            XCTAssertFalse(predictions.firstMatch.exists)
            typeOnKeyboard("wo hen hao", keyboard: keyboard)
            XCTAssertEqual(meaning.value as? String, "wo hen hao")
            XCTAssertEqual(pinyin.value as? String, "ni")
            XCTAssertFalse(predictions.firstMatch.exists)

            keyboard.buttons["Go"].tap()
            let grade = app.buttons[index == 0 ? "Again" : "Easy"]
            XCTAssertTrue(grade.waitForExistence(timeout: 5))
            XCTAssertFalse(keyboard.exists)
            grade.tap()
        }
        next.tap()
        XCTAssertEqual(Set(cards).count, 3)
        XCTAssertEqual(cards.last, cards.first)
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testNextKeepsKeyboardVisible() async throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let start = app.buttons["today-start-characters"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        XCTAssertTrue(app.buttons["Got it"].waitForExistence(timeout: 5))
        advanceIntroductions(app)

        let pinyin = app.textFields["session-pinyin"]
        let meaning = app.textFields["session-meaning"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertEqual(pinyin.value(forKey: "hasKeyboardFocus") as? Bool, true)
        typeOnKeyboard("ni", keyboard: keyboard)

        let next = keyboard.buttons["Next:"]
        let nextKey = next.exists ? next : keyboard.buttons["next"]
        try tapWithoutQuiescence(nextKey, app: app)
        try await sampleKeyboard(in: app, expectedVisible: true, maxGap: .milliseconds(150))
        XCTAssertEqual(meaning.value(forKey: "hasKeyboardFocus") as? Bool, true)
        XCTAssertEqual(pinyin.value as? String, "ni")
        attach("front-keyboard-up", app: app)

        let frame = keyboard.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let aboveKeyboard = origin.withOffset(CGVector(dx: frame.midX, dy: frame.minY - 40))
        let keyboardBottom = origin.withOffset(CGVector(dx: frame.midX, dy: frame.maxY - 10))
        aboveKeyboard.press(forDuration: 0.05, thenDragTo: keyboardBottom)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        attach("front-keyboard-down", app: app)
    }

    @MainActor
    private func tapWithoutQuiescence(_ element: XCUIElement, app: XCUIApplication) throws {
        let center = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // XCTest also waits for quiescence after coordinate taps by default.
        let selector = NSSelectorFromString("_performWithInteractionOptions:block:")
        let implementation = try XCTUnwrap(app.method(for: selector))
        typealias PerformInteraction = @convention(c) (XCUIApplication, Selector, UInt32, @convention(block) () -> Void) -> Void
        let skipPostEventQuiescence: UInt32 = 1 << 1
        unsafeBitCast(implementation, to: PerformInteraction.self)(app, selector, skipPostEventQuiescence) {
            center.tap()
        }
    }

    @MainActor
    private func sampleKeyboard(in app: XCUIApplication, expectedVisible: Bool, maxGap: Duration? = nil) async throws {
        let keyboard = app.keyboards.firstMatch
        let clock = ContinuousClock()
        let startSampling = clock.now
        var previousSample = startSampling
        for sample in 0...30 {
            try await clock.sleep(until: startSampling + .milliseconds(50 * sample))
            let isVisible = keyboard.exists
            let sampledAt = clock.now
            if let maxGap {
                let gap = previousSample.duration(to: sampledAt)
                XCTAssertLessThanOrEqual(gap, maxGap, "Keyboard sample \(sample) took \(gap) since the previous sample")
            }
            XCTAssertEqual(isVisible, expectedVisible, "Unexpected keyboard state at sample \(sample)")
            previousSample = sampledAt
        }
    }

    @MainActor
    private func assertKeyboardFocus(
        _ field: XCUIElement, keyboard: XCUIElement, screenBottom: CGFloat, prompt: XCUIElement? = nil,
        deadline: ContinuousClock.Instant, file: StaticString = #filePath, line: UInt = #line
    ) {
        // XCUIElement.hasFocus is UI focus. Text input uses the keyboard focus attribute.
        while ContinuousClock.now < deadline {
            if prompt?.exists != false, field.value(forKey: "hasKeyboardFocus") as? Bool == true,
               keyboard.exists, keyboard.frame.maxY <= screenBottom, ContinuousClock.now <= deadline {
                return
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        XCTFail("Expected keyboard focus and a visible software keyboard for \(field.identifier) before the deadline",
                file: file, line: line)
    }

    @MainActor
    private func keyboardLayout(_ keyboard: XCUIElement) -> Set<String> {
        // The layout also exposes padding as keys.
        Set(keyboard.keys.allElementsBoundByAccessibilityElement.map(\.label).filter {
            !$0.isEmpty && !$0.hasPrefix("Padding-")
        })
    }

    @MainActor
    private func typeOnKeyboard(_ text: String, keyboard: XCUIElement) {
        for character in text {
            keyboard.keys[character == " " ? "space" : String(character)].tap()
        }
    }

    @MainActor
    func testKeyboardOnlySession() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()

        let start = app.buttons["today-start-characters"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        pressReturn(in: app)
        let gotIt = app.buttons["Got it"]
        XCTAssertTrue(gotIt.waitForExistence(timeout: 5), "Return did not start the session")
        let prompt = app.buttons["session-prompt"]
        let pinyin = app.textFields["session-pinyin"]
        let meaning = app.textFields["session-meaning"]
        let done = app.buttons["Done"]
        for index in 0..<10 {
            for _ in 0..<10 {
                guard gotIt.exists else { break }
                pressReturn(in: app)
            }
            XCTAssertTrue(prompt.waitForExistence(timeout: 5), "Return did not advance to the card front")
            pinyin.typeText("de")
            pressReturn(in: pinyin)
            meaning.typeText("of")
            pressReturn(in: meaning)
            let easy = app.buttons["Easy"]
            XCTAssertTrue(easy.waitForExistence(timeout: 5))
            if index == 0 {
                for (key, title) in [("1", "Again"), ("2", "Hard"), ("3", "Good"), ("4", "Easy")] {
                    app.typeKey(key, modifierFlags: [])
                    XCTAssertTrue(app.buttons[title].isSelected, "Key \(key) did not select \(title)")
                }
            } else {
                app.typeKey("4", modifierFlags: [])
                XCTAssertTrue(easy.isSelected)
            }
            pressReturn(in: app)
        }
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["session-summary-reviewed"].value as? String, "10")
        pressReturn(in: app)
        XCTAssertTrue(app.buttons["today-start-words"].waitForExistence(timeout: 5))
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "isEnabled == false"), evaluatedWith: start)
        waitForExpectations(timeout: 5)
    }

    @MainActor
    private func pressReturn(in element: XCUIElement) {
        // On iOS Simulator, typeKey("\n") delivers Return. XCUIKeyboardKey.return
        // ("\r") does not reach the responder.
        element.typeKey("\n", modifierFlags: [])
    }

    @MainActor
    func testCharacterSession() throws {
        continueAfterFailure = false
        let app = launch(reset: true)
        app.buttons["today-start-characters"].tap()

        let ruby = app.descendants(matching: .any)["session-ruby"]
        let gotIt = app.buttons["Got it"]
        XCTAssertTrue(gotIt.waitForExistence(timeout: 10))
        XCTAssertEqual(ruby.label, "的")
        attach("introduction", app: app)

        let prompt = app.buttons["session-prompt"]
        advanceIntroductions(app)
        XCTAssertEqual(prompt.label, "的")
        XCTAssertFalse(app.buttons["Check"].isEnabled)
        attach("front-empty", app: app)

        let pinyin = app.textFields["session-pinyin"]
        pinyin.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.frame.minY >= prompt.frame.maxY)
        attach("front-keyboard", app: app)
        pinyin.typeText("de")
        pressReturn(in: pinyin)
        let meaning = app.textFields["session-meaning"]
        waitForKeyboardFocus(meaning)
        meaning.typeText("of")
        pressReturn(in: meaning)

        let pinyinVerdict = verdict("pinyin", app: app)
        let meaningVerdict = verdict("meaning", app: app)
        XCTAssertTrue(pinyinVerdict.waitForExistence(timeout: 10))
        XCTAssertTrue(pinyinVerdict.label.contains("Correct"))
        XCTAssertTrue(meaningVerdict.label.contains("Correct"))
        XCTAssertTrue(app.buttons["Good"].isSelected)
        XCTAssertEqual(app.buttons["Again"].value as? String, "1 min")
        XCTAssertEqual(app.buttons["Good"].value as? String, "10 min")
        XCTAssertFalse(keyboard.exists)
        assertGradesVisible(app)
        attach("back-correct", app: app)

        let playback = app.descendants(matching: .any)["debug-audio-state"]
        let firstSource = waitForAudio("syl/de5", element: playback)
        if firstSource == "syl/de5|synthesis" {
            XCTAssertTrue(app.staticTexts["Synthetic voice"].exists)
            attach("missing-audio", app: app)
        }
        app.buttons["Easy"].tap()
        app.buttons["Continue"].tap()

        advanceIntroductions(app)
        XCTAssertEqual(prompt.label, "我")
        answer("wo", "volcano", app: app)
        XCTAssertTrue(pinyinVerdict.waitForExistence(timeout: 10))
        XCTAssertTrue(pinyinVerdict.label.contains("Correct"))
        XCTAssertTrue(meaningVerdict.label.contains("Incorrect"))
        XCTAssertTrue(app.buttons["Again"].isSelected)
        XCTAssertTrue(app.buttons["I was right"].isHittable)
        assertGradesVisible(app)
        let secondSource = waitForAudio("syl/wo3", element: playback)
        attach("back-wrong-meaning", app: app)
        app.buttons["Flag this card"].tap()
        XCTAssertTrue(app.buttons["Flagged"].waitForExistence(timeout: 5))

        let example = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play '")).element(boundBy: 1)
        let scroll = app.scrollViews.firstMatch
        if !example.isHittable { scroll.swipeUp() }
        XCTAssertTrue(example.isHittable)
        example.tap()
        let audioChanged = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@ AND value != ''", secondSource), object: playback
        )
        XCTAssertEqual(XCTWaiter.wait(for: [audioChanged], timeout: 5), .completed)
        app.buttons["Play pronunciation"].tap()
        waitForValue(secondSource, element: playback)
        app.buttons["Continue"].tap()

        var checkedAlternateTone = false
        for _ in 0..<20 {
            advanceIntroductions(app)
            if app.buttons["Done"].exists || prompt.label == "我" { break }
            if prompt.label == "一" {
                answer("yao4", "one", app: app)
                let correctedRuby = app.descendants(matching: .any)["session-corrected-ruby"]
                XCTAssertTrue(correctedRuby.waitForExistence(timeout: 5))
                XCTAssertEqual(correctedRuby.label, "一")
                XCTAssertEqual(correctedRuby.value as? String, "yāo")
                XCTAssertEqual(ruby.value as? String, "yī")
                XCTAssertTrue(pinyinVerdict.label.contains("Tone: yāo"))
                _ = waitForAudio("syl/yi1", element: playback)
                // The details of the tone correction show the reading it displays.
                correctedRuby.buttons["一, show details"].tap()
                let heading = app.descendants(matching: .any)["word-details-heading"]
                XCTAssertTrue(heading.waitForExistence(timeout: 5))
                XCTAssertEqual(heading.value as? String, "yāo")
                app.descendants(matching: .any)["word-details"].buttons["Close details"].tap()
                XCTAssertTrue(heading.waitForNonExistence(timeout: 5))
                checkedAlternateTone = true
            } else {
                app.buttons["session-skip"].tap()
                XCTAssertTrue(app.buttons["Again"].isSelected)
            }
            app.buttons["Easy"].tap()
            app.buttons["Continue"].tap()
        }
        XCTAssertTrue(checkedAlternateTone)
        XCTAssertEqual(prompt.label, "我")
        answer("wo1", "volcano", app: app)
        XCTAssertTrue(meaningVerdict.waitForExistence(timeout: 10))
        XCTAssertTrue(meaningVerdict.label.contains("Incorrect"))
        app.buttons["I was right"].tap()
        XCTAssertTrue(meaningVerdict.label.contains("Correct"))
        XCTAssertTrue(pinyinVerdict.label.contains("Tone: wǒ"))
        XCTAssertTrue(app.buttons["Good"].isSelected)
        attach("back-wrong-tone", app: app)
        app.buttons["Easy"].tap()
        app.buttons["Continue"].tap()

        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Session complete"].exists)
        for (label, count) in [("reviewed", "11"), ("new", "10"), ("again", "1")] {
            let tally = app.staticTexts["session-summary-\(label)"]
            XCTAssertEqual(tally.value as? String, count, label)
        }
        attach("end", app: app)
        done.tap()
        XCTAssertTrue(app.buttons["today-start-words"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["today-start-characters"].isEnabled)
        app.terminate()

        let reopened = launch(reset: false)
        let progress = reopened.descendants(matching: .any)["debug-progress-summary"]
        waitForValue("introduced=10;flags=1;overrides=1", element: progress)
    }

    @MainActor
    func testStatusChipsMatchStoredStates() async throws {
        continueAfterFailure = false
        let app = launch(reset: true)
        let store = try persistentProgressStore()
        // The app's test clock; the due Learned card comes first, then the due review card, then new cards.
        let now = Date(timeIntervalSince1970: 1_765_800_000)
        let learned = ItemID(kind: .character, key: "的")
        try await store.save(state: CardState(
            item: learned, status: .learned, stability: 30, difficulty: 5,
            due: now.addingTimeInterval(-7_200), lastReview: now.addingTimeInterval(-30 * 86_400), reps: 4
        ))
        try await store.save(state: CardState(
            item: ItemID(kind: .character, key: "我"), status: .review, stability: 2, difficulty: 5,
            due: now.addingTimeInterval(-3_600), lastReview: now.addingTimeInterval(-2 * 86_400), reps: 2
        ))
        app.buttons["today-start-characters"].tap()
        let prompt = app.buttons["session-prompt"]
        let chip = app.descendants(matching: .any)["session-status"]
        let keyboard = app.keyboards.firstMatch

        // A miss on the Learned card, then two passes; each chip is compared on the front and on the back.
        var studied: [String] = []
        for (rating, expected) in [("Again", "Learned"), ("Good", "In progress"), ("Easy", "In progress"), (nil, nil)] {
            advanceIntroductions(app)
            XCTAssertTrue(prompt.waitForExistence(timeout: 10))
            let character = prompt.label
            let stored = try await statusTitle(store.state(for: ItemID(kind: .character, key: character))?.status)
            if let expected { XCTAssertEqual(stored, expected, character) }
            XCTAssertTrue(chip.waitForExistence(timeout: 5))
            XCTAssertEqual(chip.label, stored, character)
            XCTAssertEqual(chip.value as? String, "character")
            XCTAssertLessThanOrEqual(chip.frame.maxY, prompt.frame.minY)
            guard let rating else { break }
            if studied.isEmpty {
                XCTAssertEqual(character, learned.key)
                XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
                for element in [chip, prompt, app.buttons["Check"], app.buttons["session-skip"]] {
                    XCTAssertLessThanOrEqual(element.frame.maxY, keyboard.frame.minY)
                }
                attach("status-front", app: app)
            } else if studied.count == 1 {
                attach("status-front-in-progress", app: app)
            }
            studied.append(character)
            app.buttons["session-skip"].tap()
            let grade = app.buttons[rating]
            XCTAssertTrue(grade.waitForExistence(timeout: 5))
            XCTAssertEqual(chip.label, stored, character)
            XCTAssertLessThanOrEqual(chip.frame.maxY, app.descendants(matching: .any)["session-ruby"].frame.minY)
            assertGradesVisible(app)
            XCTAssertTrue(app.buttons["I was right"].isHittable)
            XCTAssertTrue(app.buttons["Flag this card"].isHittable)
            if rating == "Again" { attach("status-back", app: app) }
            grade.tap()
            app.buttons["Continue"].tap()
        }
        let missed = try await statusTitle(store.state(for: learned)?.status)
        XCTAssertEqual(missed, "In progress")
        app.buttons["Close session"].tap()

        app.tabBars.firstMatch.buttons["Characters"].tap()
        for character in studied {
            let cell = app.buttons["character-\(character)"]
            XCTAssertTrue(cell.waitForExistence(timeout: 10))
            let stored = try await statusTitle(store.state(for: ItemID(kind: .character, key: character))?.status)
            XCTAssertTrue((cell.value as? String)?.hasSuffix(", \(stored)") == true, character)
        }
    }

    @MainActor
    func testEmptyWordSession() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let words = app.tabBars.firstMatch.buttons["Words"]
        XCTAssertTrue(words.waitForExistence(timeout: 10))
        words.tap()
        app.buttons["Study words"].tap()
        XCTAssertTrue(app.staticTexts["Nothing due"].waitForExistence(timeout: 10))
        attach("empty", app: app)
        app.buttons["Done"].tap()
        XCTAssertTrue(words.waitForExistence(timeout: 5))
    }

    @MainActor
    func testCharacterSessionLaunchesFromCharactersOnly() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()

        let tab = app.tabBars.firstMatch.buttons["Characters"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        tab.tap()
        app.buttons["Study characters"].tap()
        XCTAssertTrue(app.buttons["Got it"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.tabBars.firstMatch.isHittable)
        app.buttons["Close session"].tap()
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        XCTAssertTrue(tab.isSelected)

        // Settings has no study button (owner feedback 3).
        app.tabBars.firstMatch.buttons["Settings"].tap()
        XCTAssertTrue(app.switches["settings-type-answers"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Study characters"].exists)
    }

    @MainActor
    func testCaptureSeededDeck() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["HANZI_CAPTURE_SEEDED_DECK"] == "1",
            "The screenshot fixture requires a simulator with the seeded progress and content."
        )
        continueAfterFailure = false
        let app = launch(reset: false)
        let ruby = app.descendants(matching: .any)["session-ruby"]

        app.buttons["today-start-characters"].tap()
        answer("xing2", "to walk", app: app)
        XCTAssertTrue(ruby.waitForExistence(timeout: 5))
        XCTAssertEqual(ruby.label, "行")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Also '")).firstMatch.exists)
        assertGradesVisible(app)
        attach("polyphone", app: app)
        app.buttons["Easy"].tap()
        app.buttons["Continue"].tap()

        answer("hao3", "good", app: app)
        XCTAssertEqual(ruby.label, "好")
        app.buttons["Accepted synonyms"].tap()
        XCTAssertTrue(app.staticTexts["bon, bien, facile à"].exists)
        XCTAssertTrue(app.staticTexts["bueno, bien, fácil de"].exists)
        XCTAssertTrue(app.staticTexts["fine, all right, okay, be fond of"].exists)
        assertGradesVisible(app)
        attach("three-languages", app: app)
        app.buttons["Close session"].tap()

        app.tabBars.firstMatch.buttons["Words"].tap()
        app.buttons["Study words"].tap()
        answer("peng2 you", "friend", app: app)
        XCTAssertEqual(ruby.label, "朋友")
        let sentence = app.descendants(matching: .any)["session-sentence"]
        let translations = ["C’est mon ami.", "He is my friend.", "Es mi amigo."].map { app.staticTexts[$0] }
        let scroll = app.scrollViews.firstMatch
        if app.buttons["Flag this card"].frame.maxY <= app.buttons["Continue"].frame.minY {
            scroll.swipeUp()
        }
        let visibleContent = scroll.frame
        for element in [sentence] + translations {
            XCTAssertTrue(element.isHittable, element.label)
            XCTAssertGreaterThanOrEqual(element.frame.minY, visibleContent.minY, element.label)
            XCTAssertLessThanOrEqual(element.frame.maxY, visibleContent.maxY, element.label)
        }
        assertGradesVisible(app)
        attach("word-sentence", app: app)

        let playback = app.descendants(matching: .any)["debug-audio-state"]
        let standardAudio = waitForAudio("word/朋友", element: playback)
        let variant = app.buttons["Play regional variant"]
        if !variant.isHittable { scroll.swipeDown() }
        variant.tap()
        waitForValue("var/full_tone/朋友|missing", element: playback)
        XCTAssertTrue(app.staticTexts["Audio unavailable"].exists)
        app.buttons["Play pronunciation"].tap()
        waitForValue(standardAudio, element: playback)

        let shortWordHeight = ruby.frame.height
        app.buttons["Easy"].tap()
        app.buttons["Continue"].tap()

        answer("zhong1 hua2 ren2 min2 gong4 he2 guo2", "People's Republic of China", app: app)
        XCTAssertEqual(ruby.label, "中华人民共和国")
        XCTAssertGreaterThan(ruby.frame.height, shortWordHeight * 1.5)
        XCTAssertLessThanOrEqual(ruby.frame.maxX, app.frame.maxX)
        assertGradesVisible(app)
        attach("long-word", app: app)
    }

    @MainActor
    private func launch(reset: Bool, contentSize: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-uiTesting", "-uiTestingPersistent", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        if reset { app.launchArguments.append("-resetStore") }
        if let contentSize {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(contentSize)"]
        }
        app.launch()
        XCTAssertTrue(app.staticTexts["today-characters-due"].waitForExistence(timeout: 10))
        return app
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

    /// The status title a mark shows for a stored state: In progress covers learning, review and lapsed.
    private func statusTitle(_ status: CardStatus?) -> String {
        switch status {
        case nil, .new: "New"
        case .learning, .review, .lapsed: "In progress"
        case .learned: "Learned"
        }
    }

    @MainActor
    private func advanceIntroductions(_ app: XCUIApplication) {
        let gotIt = app.buttons["Got it"]
        for _ in 0..<10 {
            guard gotIt.exists else { return }
            gotIt.tap()
        }
    }

    @MainActor
    private func answer(_ pinyin: String, _ meaning: String, app: XCUIApplication) {
        let pinyinField = app.textFields["session-pinyin"]
        XCTAssertTrue(pinyinField.waitForExistence(timeout: 5))
        pinyinField.tap()
        pinyinField.typeText(pinyin)
        pressReturn(in: pinyinField)
        let meaningField = app.textFields["session-meaning"]
        waitForKeyboardFocus(meaningField)
        meaningField.typeText(meaning)
        pressReturn(in: meaningField)
    }

    /// Return on pinyin hands the keyboard to the meaning field; typing before the handoff lands fails.
    @MainActor
    private func waitForKeyboardFocus(_ field: XCUIElement) {
        let focused = NSPredicate { element, _ in
            (element as? XCUIElement)?.value(forKey: "hasKeyboardFocus") as? Bool == true
        }
        let expectation = XCTNSPredicateExpectation(predicate: focused, object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, "\(field.identifier) has no keyboard focus")
    }

    @MainActor
    private func verdict(_ field: String, app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["session-\(field)-verdict"]
    }

    @MainActor
    private func assertGradesVisible(_ app: XCUIApplication) {
        for title in ["Again", "Hard", "Good", "Easy", "Continue"] {
            let button = app.buttons[title]
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.height + 0.000_001, 44)
            XCTAssertGreaterThanOrEqual(button.frame.width + 0.000_001, 44)
            XCTAssertLessThanOrEqual(button.frame.maxY, app.frame.maxY)
        }
    }

    @MainActor
    private func waitForValue(_ value: String, element: XCUIElement) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed)
    }

    @MainActor
    private func waitForAudio(_ key: String, element: XCUIElement) -> String {
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value IN %@", ["\(key)|file", "\(key)|synthesis"]), object: element
        )
        let result = XCTWaiter.wait(for: [expectation], timeout: 10)
        XCTAssertEqual(result, .completed, "Playback state: \(element.value ?? "<none>")")
        return element.value as? String ?? ""
    }

    @MainActor
    private func attach(_ name: String, app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
