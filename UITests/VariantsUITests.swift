import HanziKit
import XCTest

@MainActor
final class VariantsUITests: XCTestCase {
    func testWordBacksAndStandardPlayback() throws {
        let deck = try bundledDeck()
        let rubbish = try item("垃圾", kind: .word, in: deck)
        let download = try item("下载", kind: .word, in: deck)
        let piece = try item("一块", kind: .word, in: deck)
        let friend = try item("朋友", kind: .word, in: deck)
        let rubbishStandard = try XCTUnwrap(rubbish.standardPronunciations.first)
        let rubbishTaiwan = try XCTUnwrap(rubbish.variants(.taiwan).first)
        XCTAssertEqual(joinSyllables(rubbishStandard.pinyinMarks), "lājī")
        XCTAssertEqual(joinSyllables(rubbishTaiwan.pinyinMarks), "lèsè")

        let app = launch()
        openBack(rubbish, in: app)
        assertVariants([], in: app)
        try assertMainPlayback(of: rubbish, afterPlayingSentence: true, in: app)
        closeBack(in: app)

        for word in [download, piece] {
            openBack(word, in: app)
            assertVariants([], in: app)
            closeBack(in: app)
        }

        enable([.erhua, .fullTone, .taiwan], in: app)
        openBack(rubbish, in: app)
        assertVariants([], in: app)
        XCTAssertFalse(app.staticTexts[rubbishTaiwan.pinyinMarks].exists)
        XCTAssertFalse(app.staticTexts["Audio unavailable"].exists)
        try assertMainPlayback(of: rubbish, afterPlayingSentence: true, in: app)
        closeBack(in: app)

        for (word, variety, label) in [(download, Variety.taiwan, "台"), (piece, .erhua, "儿"), (friend, .fullTone, "全")] {
            let reading = try XCTUnwrap(word.variants(variety).first)
            openBack(word, in: app)
            assertVariants([variety], in: app)
            waitForPlayback(try XCTUnwrap(word.standardPronunciations.first?.audioKey), in: app)
            let pinyin = variety == .erhua ? "yī kuàir" : reading.pinyinMarks
            let plays = app.playCount
            assertVariant(reading, label: label, pinyin: pinyin, in: app).tap()
            waitForPlayback(try XCTUnwrap(reading.audioKey), in: app)
            app.assertPlayCount(plays + 1)
            try assertMainPlayback(of: word, in: app)
            closeBack(in: app)
        }
    }

    private func assertMainPlayback(of item: Item, afterPlayingSentence: Bool = false, in app: XCUIApplication) throws {
        let key = try XCTUnwrap(item.standardPronunciations.first?.audioKey)
        // The word or character itself plays its standard reading as it opens its details.
        let main = element("session-ruby", in: app).buttons["\(item.text), show details"]
        if afterPlayingSentence {
            waitForPlayback(key, in: app)
            let sentence = app.buttons["Play sentence"]
            reveal(sentence, in: app.scrollViews.firstMatch)
            sentence.tap()
            waitForPlayback("sent/\(item.text)", in: app)
            reveal(main, in: app.scrollViews.firstMatch, movingUp: false)
        }
        let plays = app.playCount
        main.tap()
        let panel = element("word-details", in: app)
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        waitForPlayback(key, in: app)
        app.assertPlayCount(plays + 1)
        panel.buttons["Close details"].tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        app.assertPlayCount(plays + 1)
    }

    func testCharacterBackAndIntroduction() throws {
        let deck = try bundledDeck()
        let period = try item("期", kind: .character, in: deck)
        let yes = try item("是", kind: .character, in: deck)
        let taiwan = try XCTUnwrap(period.variants(.taiwan).first)
        let southern = try XCTUnwrap(yes.variants(.southern).first)
        let standardYes = try XCTUnwrap(yes.standardPronunciations.first?.audioKey)

        let app = launch()
        openBack(period, in: app)
        assertVariants([], in: app)
        attach("period-off", in: app)
        closeBack(in: app)

        enable([.taiwan, .southern], in: app)
        openBack(period, in: app)
        assertVariants([.taiwan], in: app)
        let secondary = assertVariant(taiwan, label: "台", in: app)
        attach("period-on", in: app)
        secondary.tap()
        waitForPlayback(try XCTUnwrap(taiwan.audioKey), in: app)
        closeBack(in: app)

        openIntroduction(of: yes, in: app)
        assertVariants([.southern], in: app)
        assertVariant(southern, label: "南", in: app)
        waitForPlayback(standardYes, in: app)
        attach("intro-on", in: app)

        app.terminate()
        let fresh = launch()
        openIntroduction(of: yes, in: fresh)
        assertVariants([], in: fresh)
        attach("intro-off", in: fresh)
    }

    func testTaiwanSwitchOnPolyphones() throws {
        let deck = try bundledDeck()
        let polyphones = try ["行", "和"].map { try item($0, kind: .character, in: deck) }
        let app = launch()
        for item in polyphones {
            openBack(item, in: app)
            assertVariants([], in: app)
            closeBack(in: app)
        }
        enable([.taiwan], in: app)
        for item in polyphones {
            openBack(item, in: app)
            assertVariants([.taiwan], in: app)
            assertVariant(try XCTUnwrap(item.variants(.taiwan).first), label: "台", in: app)
            closeBack(in: app)
        }
    }

    func testCaptureReviewBacks() async throws {
        guard let path = ProcessInfo.processInfo.environment["HANZI_VARIANTS_CAPTURE_STORE"] else {
            throw XCTSkip("Requires a simulator capture store")
        }
        let deck = try bundledDeck()
        let words = try ["下载", "一块", "朋友", "垃圾"].map { try item($0, kind: .word, in: deck) }
        let period = try item("期", kind: .character, in: deck)
        let yes = try item("是", kind: .character, in: deck)
        let samples: [(Item, Variety, String?)] = [
            (words[0], .taiwan, "台"), (words[1], .erhua, "儿"), (words[2], .fullTone, "全"),
            (words[3], .taiwan, nil), (period, .taiwan, "台")
        ]
        let now = Date(timeIntervalSince1970: 1_765_800_000)
        let clock = TestClock(now: now.addingTimeInterval(-3 * 86_400))
        let state = ProcessInfo.processInfo.environment["HANZI_VARIANTS_CAPTURE_STATE"] ?? "off"
        let enabled = state == "on"
        let settings = UserSettings(displayLangs: [.fr, .en, .es], enabledVarieties: enabled
            ? [.erhua, .fullTone, .taiwan, .southern] : [])
        let fixture = try ProgressStore(clock: clock)
        try await fixture.save(settings: settings)
        for character in Set(words.flatMap { $0.text.map(String.init) }).subtracting([period.text]) {
            try await fixture.save(state: reviewState(ItemID(kind: .character, key: character), due: .distantFuture))
        }
        for (index, sample) in samples.enumerated() {
            let due = now.addingTimeInterval(Double(index - samples.count))
            try await fixture.save(state: reviewState(sample.0.id, due: due))
        }
        try await ProgressStore(path: path, clock: clock).replaceProgress(with: fixture.exportJSON())
        let app = launch(persistent: true)
        openTab("Words", in: app)
        app.buttons["Study words"].tap()
        for (item, variety, label) in samples {
            if item.id.kind == .character {
                app.buttons["Close session"].tap()
                openTab("Characters", in: app)
                app.buttons["Study characters"].tap()
            }
            try revealReview(for: item, in: app)
            if enabled, let label {
                assertVariants([variety], in: app)
                let reading = try XCTUnwrap(item.variants(variety).first)
                let pinyin = variety == .erhua ? "yī kuàir" : reading.pinyinMarks
                assertVariant(reading, label: label, pinyin: pinyin, in: app)
            } else {
                assertVariants([], in: app)
            }
            attach("review-\(item.text)-\(state)", in: app)
            let scroll = app.scrollViews.firstMatch
            let verdict = element("session-meaning-verdict", in: app)
            if !scroll.frame.contains(verdict.frame) {
                reveal(verdict, in: scroll)
                attach("verdict-\(item.text)-\(state)", in: app)
            }
            app.buttons["Easy"].tap()
            app.buttons["Continue"].tap()
        }
        let gotIt = app.buttons["Got it"]
        for _ in 1..<yes.rank {
            XCTAssertTrue(gotIt.waitForExistence(timeout: 5))
            gotIt.tap()
        }
        assertStandard(for: yes, in: app)
        if enabled {
            assertVariant(try XCTUnwrap(yes.variants(.southern).first), label: "南", in: app)
        } else {
            assertVariants([], in: app)
        }
        attach("introduction-\(yes.text)-\(state)", in: app)
        app.terminate()
    }

    private func reviewState(_ id: ItemID, due: Date) -> CardState {
        CardState(item: id, status: .review, stability: 3, difficulty: 5, due: due,
                  lastReview: Date(timeIntervalSince1970: 1_765_540_800), reps: 1)
    }

    private func revealReview(for item: Item, in app: XCUIApplication) throws {
        let prompt = app.buttons["session-prompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertEqual(prompt.label, item.text)
        let reading = try XCTUnwrap(item.standardPronunciations.first)
        let gloss = try XCTUnwrap(item.glosses.first { $0.lang == .en && $0.isPrimary })
        let pinyin = app.textFields["session-pinyin"]
        reveal(pinyin, in: app.scrollViews.firstMatch)
        pinyin.tap()
        pinyin.typeText(reading.pinyin + "\n")
        app.textFields["session-meaning"].typeText(gloss.text + "\n")
        assertStandard(for: item, in: app)
        XCTAssertTrue(app.buttons["Continue"].isHittable)
        for rating in ["Again", "Hard", "Good", "Easy"] {
            XCTAssertTrue(app.buttons[rating].isHittable, rating)
        }
    }

    private func bundledDeck() throws -> ContentStore {
        let bundle = Bundle(for: VariantsUITests.self)
        let database = try XCTUnwrap(bundle.url(forResource: "content", withExtension: "sqlite"))
        return try ContentStore(path: database.path)
    }

    private func item(_ text: String, kind: ItemKind, in deck: ContentStore) throws -> Item {
        try XCTUnwrap(deck.item(ItemID(kind: kind, key: text)))
    }

    private func launch(persistent: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [persistent ? "-uiTestingPersistent" : "-uiTesting", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    private func openBack(_ item: Item, in app: XCUIApplication) {
        let character = item.id.kind == .character
        openTab(character ? "Characters" : "Words", in: app)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        let clear = search.buttons["Clear text"]
        if clear.exists { clear.tap() }
        search.typeText(item.text)
        search.typeKey("\n", modifierFlags: [])
        let cell = app.buttons["\(character ? "character" : "word")-\(item.text)"]
        XCTAssertTrue(cell.waitForExistence(timeout: 5))
        cell.tap()
        assertStandard(for: item, in: app)
    }

    private func closeBack(in app: XCUIApplication) {
        app.buttons["Close details"].tap()
    }

    private func openIntroduction(of item: Item, in app: XCUIApplication) {
        openTab("Today", in: app)
        let start = app.buttons["today-start-characters"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        let gotIt = app.buttons["Got it"]
        for _ in 1..<item.rank {
            XCTAssertTrue(gotIt.waitForExistence(timeout: 5))
            gotIt.tap()
        }
        assertStandard(for: item, in: app)
        XCTAssertTrue(gotIt.isHittable)
    }

    private func assertStandard(for item: Item, in app: XCUIApplication) {
        let ruby = element("session-ruby", in: app)
        let current = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", item.text), object: ruby)
        XCTAssertEqual(XCTWaiter.wait(for: [current], timeout: 5), .completed)
        XCTAssertEqual(joinSyllables(ruby.value as? String ?? ""),
                       joinSyllables(item.standardPronunciations.first?.pinyinMarks ?? ""))
    }

    private func joinSyllables(_ pinyin: String) -> String {
        pinyin.filter { !$0.isWhitespace }
    }

    private func openTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.firstMatch.buttons[name]
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        if !tab.isSelected { tab.tap() }
    }

    private func enable(_ varieties: Set<Variety>, in app: XCUIApplication) {
        openTab("Settings", in: app)
        let form = app.collectionViews.firstMatch
        XCTAssertTrue(form.waitForExistence(timeout: 5))
        let tabBar = app.tabBars.firstMatch
        for variety in Variety.allCases where varieties.contains(variety) {
            let toggle = app.switches["settings-variant-\(variety.rawValue)"]
            reveal(toggle, in: form, above: tabBar.frame.minY)
            XCTAssertEqual(toggle.value as? String, "0")
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: toggle)
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        }
    }

    private func assertVariants(_ expected: Set<Variety>, in app: XCUIApplication) {
        for variety in Variety.allCases where variety != .standard {
            XCTAssertEqual(button(for: variety, in: app).exists, expected.contains(variety), variety.rawValue)
        }
    }

    @discardableResult
    private func assertVariant(
        _ reading: Pronunciation, label: String, pinyin: String? = nil, in app: XCUIApplication
    ) -> XCUIElement {
        let play = button(for: reading.variety, in: app)
        XCTAssertTrue(play.isHittable)
        XCTAssertEqual(play.value as? String, label)
        // Accessibility coordinates are transformed through the sheet and can differ by roundoff.
        XCTAssertGreaterThanOrEqual(play.frame.width, 44 - 0.0001)
        XCTAssertGreaterThanOrEqual(play.frame.height, 44 - 0.0001)
        let pinyinText = app.staticTexts[pinyin ?? reading.pinyinMarks]
        XCTAssertTrue(pinyinText.isHittable)
        if let pinyin, pinyin != reading.pinyinMarks {
            XCTAssertFalse(app.staticTexts[reading.pinyinMarks].exists)
        }
        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(scroll.frame.contains(play.frame.union(pinyinText.frame)))
        return play
    }

    private func button(for variety: Variety, in app: XCUIApplication) -> XCUIElement {
        app.buttons["variant-play-\(variety.rawValue)"]
    }

    private func reveal(
        _ target: XCUIElement, in scroll: XCUIElement, movingUp: Bool = true, above bottom: CGFloat? = nil
    ) {
        let lower = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.75))
        let upper = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.32))
        var viewport = scroll.frame
        if let bottom {
            viewport.size.height = bottom - viewport.minY
        }
        for _ in 0..<8 {
            if target.isHittable && viewport.contains(target.frame) { return }
            if movingUp {
                lower.press(forDuration: 0.05, thenDragTo: upper)
            } else {
                upper.press(forDuration: 0.05, thenDragTo: lower)
            }
        }
        XCTAssertTrue(target.isHittable && viewport.contains(target.frame), target.debugDescription)
    }

    private func playback(in app: XCUIApplication) -> XCUIElement {
        element("debug-audio-state", in: app)
    }

    private func waitForPlayback(_ key: String, in app: XCUIApplication) {
        let state = playback(in: app)
        let match = NSPredicate(format: "value == %@", "\(key)|file")
        let played = XCTNSPredicateExpectation(predicate: match, object: state)
        XCTAssertEqual(XCTWaiter.wait(for: [played], timeout: 5), .completed, state.value as? String ?? "")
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
