import HanziKit
import XCTest

final class SessionUITests: XCTestCase {
    @MainActor
    func testSessionProgressCountsFirstPasses() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        let progress = app.staticTexts["session-progress"]
        let track = app.otherElements["session-progress-track"]
        let fill = app.otherElements["session-progress-fill"]
        let prompt = app.buttons["session-prompt"]
        let start = app.buttons["Start session"]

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
                app.buttons["session-skip"].tap()
                let grade = app.buttons[rating]
                XCTAssertTrue(grade.waitForExistence(timeout: 5))
                grade.tap()
                app.buttons["Continue"].tap()

                let done = passes ? index : 0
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
        app.buttons["Start session"].tap()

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

        let start = app.buttons["Start session"]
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
        let nextCenter = nextKey.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // XCTest also waits for quiescence after coordinate taps by default.
        let selector = NSSelectorFromString("_performWithInteractionOptions:block:")
        let implementation = try XCTUnwrap(app.method(for: selector))
        typealias PerformInteraction = @convention(c) (XCUIApplication, Selector, UInt32, @convention(block) () -> Void) -> Void
        let skipPostEventQuiescence: UInt32 = 1 << 1
        unsafeBitCast(implementation, to: PerformInteraction.self)(app, selector, skipPostEventQuiescence) {
            nextCenter.tap()
        }
        let clock = ContinuousClock()
        let startSampling = clock.now
        var previousSample = startSampling
        for sample in 0...30 {
            try await clock.sleep(until: startSampling + .milliseconds(50 * sample))
            let keyboardCount = app.keyboards.count
            let sampledAt = clock.now
            let gap = previousSample.duration(to: sampledAt)
            XCTAssertLessThanOrEqual(gap, .milliseconds(150), "Keyboard sample \(sample) took \(gap) since the previous sample")
            XCTAssertGreaterThan(keyboardCount, 0, "Keyboard missing at sample \(sample)")
            previousSample = sampledAt
        }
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

        let start = app.buttons["Start session"]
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
        XCTAssertTrue(app.buttons["Start word session"].waitForExistence(timeout: 5))
        XCTAssertFalse(start.exists)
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
        app.buttons["Start session"].tap()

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
        pinyin.typeText("de\n")
        let meaning = app.textFields["session-meaning"]
        meaning.typeText("of\n")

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
        XCTAssertTrue(app.buttons["Start word session"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Start session"].exists)
        app.terminate()

        let reopened = launch(reset: false)
        let progress = reopened.descendants(matching: .any)["debug-progress-summary"]
        waitForValue("introduced=10;flags=1;overrides=1", element: progress)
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
    func testCharacterSessionLaunchesFromCharactersAndSettings() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()

        for title in ["Characters", "Settings"] {
            let tab = app.tabBars.firstMatch.buttons[title]
            XCTAssertTrue(tab.waitForExistence(timeout: 5))
            tab.tap()
            app.buttons["Study characters"].tap()
            XCTAssertTrue(app.buttons["Got it"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.tabBars.firstMatch.isHittable)
            app.buttons["Close session"].tap()
            XCTAssertTrue(tab.waitForExistence(timeout: 5))
            XCTAssertTrue(tab.isSelected)
        }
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

        app.buttons["Start session"].tap()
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
    private func launch(reset: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-uiTesting", "-uiTestingPersistent", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        if reset { app.launchArguments.append("-resetStore") }
        app.launch()
        XCTAssertTrue(app.staticTexts["today-characters-due"].waitForExistence(timeout: 10))
        return app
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
        pinyinField.typeText(pinyin + "\n")
        app.textFields["session-meaning"].typeText(meaning + "\n")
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
