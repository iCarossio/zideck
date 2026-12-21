import HanziKit
import XCTest

@MainActor
final class DetailsUITests: XCTestCase {
    func testCardDetailsAndSavedLanguageOrder() {
        let app = launchGallery()
        let student = app.buttons["学生"]
        XCTAssertTrue(student.waitForExistence(timeout: 5))
        let anchor = student.frame
        let heading = open(student, in: app)
        XCTAssertEqual(heading.label, "学生")
        XCTAssertEqual(heading.value as? String, "xué sheng")
        XCTAssertTrue(app.staticTexts["noun"].exists)
        assertMeaningOrder("élève", "student", in: app)

        for part in ["⺍", "冖", "子", "一", "土"] {
            XCTAssertTrue(app.staticTexts[part].exists, part)
        }
        XCTAssertTrue(app.staticTexts["small"].exists, "⺍ shows its radical name")
        for character in ["学", "生"] {
            XCTAssertEqual(app.descendants(matching: .any)["word-details-status-\(character)"].label, "New")
        }
        let close = app.buttons["Close details"]
        let play = app.buttons["Play word"]
        reveal(app.staticTexts["土"], in: app)
        XCTAssertTrue(close.isHittable)
        XCTAssertTrue(play.isHittable)
        let panel = heading.frame.union(close.frame).union(app.scrollViews["word-details-scroll"].frame)
        XCTAssertTrue(panel.minY >= anchor.maxY || panel.maxY <= anchor.minY,
                      "Details must leave the entire tapped word visible")
        attach("student-popover", app: app)
        play.tap()
        close.tap()

        let order = app.buttons["details-gallery-language-order"]
        order.tap()
        XCTAssertTrue(order.wait(for: \.label, toEqual: "English first", timeout: 5))
        _ = open(student, in: app)
        assertMeaningOrder("student", "élève", in: app)
    }

    func testExampleWordsOccurrenceAndBasicComponent() {
        let app = launchGallery()
        for (text, pinyin, meaning) in [
            ("吗啡", "mǎ fēi", "morphine (loanword)"),
            ("吗啉", "mǎ lín", "morpholine (chemistry) (loanword)")
        ] {
            let heading = open(app.buttons[text], in: app)
            XCTAssertEqual(heading.value as? String, pinyin)
            XCTAssertTrue(app.staticTexts[meaning].exists)
            XCTAssertTrue(app.buttons["Play word"].isHittable)
            XCTAssertFalse(app.descendants(matching: .any)["word-details-status-吗"].exists)
            if text == "吗啉" {
                XCTAssertTrue(app.staticTexts["stupid; slow"].exists)
                reveal(app.staticTexts["林"], in: app)
                attach("off-deck-word", app: app)
            }
            app.buttons["Close details"].tap()
        }
        XCTAssertEqual(open(app.buttons["谁"], in: app).value as? String, "shuí")
        app.buttons["Close details"].tap()

        _ = open(app.buttons["一"], in: app)
        XCTAssertTrue(app.staticTexts["Basic component: cannot be split further"].exists)
        reveal(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "ideograph:")).firstMatch, in: app)
        attach("basic-component", app: app)
    }

    func testXXLUsesSheet() {
        let app = launchGallery(arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"])
        let student = app.buttons["学生"]
        XCTAssertTrue(student.waitForExistence(timeout: 5))
        let anchor = student.frame
        let heading = open(student, in: app)
        XCTAssertEqual(heading.value as? String, "xué sheng")
        let close = app.buttons["Close details"]
        XCTAssertTrue(close.isHittable)
        XCTAssertTrue(app.buttons["Play word"].isHittable)
        XCTAssertLessThan(close.frame.minY, anchor.minY)
        XCTAssertTrue(app.staticTexts["土"].exists)
        attach("student-xxl-sheet", app: app)
        close.tap()
    }

    /// K2, R2-15: with Show pinyin and Group words off, every word of 谁打破了纪录？ is its own button and
    /// opens its own details with the reading it has in the sentence (谁 is shuí) and its first meaning.
    /// The word page shows the parts tree inline, and 学生 is captured with its popover open.
    func testSentenceWordsOpenTheirOwnDetails() throws {
        let content = try bundledContent()
        let word = try XCTUnwrap(content.item(ItemID(kind: .word, key: "打破")))
        let sentence = try XCTUnwrap(word.sentence)
        XCTAssertEqual(sentence.hanzi, "谁打破了纪录？")
        let app = launchApp()
        openTab("Settings", in: app)
        for identifier in ["settings-show-pinyin", "settings-group-words"] {
            turnOffSwitch(identifier, in: app)
        }

        openWord(word.text, in: app)
        let ruby = element("session-sentence", in: app)
        XCTAssertTrue(ruby.waitForExistence(timeout: 5))
        XCTAssertEqual(ruby.label, sentence.hanzi)
        XCTAssertTrue((ruby.value as? String ?? "").isEmpty)
        let readings = tokenReadings(sentence)
        let words = sentence.tokens.filter { $0.itemID != nil }
        XCTAssertEqual(words.map(\.text), ["谁", "打破", "了", "纪录"])
        XCTAssertEqual(readings[words[0].start], "shuí")
        var previous: CGRect?
        for token in words {
            let button = ruby.buttons["\(token.text), show details"]
            XCTAssertTrue(button.exists, token.text)
            if let previous { XCTAssertFalse(button.frame.intersects(previous), token.text) }
            previous = button.frame
            try assertDetails(for: token, openedFrom: button, reading: readings[token.start], content: content, in: app)
            if token.text == "谁" {
                let item = try XCTUnwrap(token.itemID.flatMap { content.item($0) })
                let reading = try XCTUnwrap(item.standardPronunciations.first { $0.pinyinMarks == readings[token.start] })
                let key = try XCTUnwrap(reading.audioKey)
                let playback = element("debug-audio-state", in: app)
                let expected = "\(key)|file"
                let autoplay = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: playback)
                XCTAssertEqual(XCTWaiter.wait(for: [autoplay], timeout: 5), .completed)
                popover(in: app).buttons["Play word"].tap()
                XCTAssertEqual(playback.value as? String, expected)
            }
            closePopover(in: app)
        }
        XCTAssertFalse(ruby.buttons["？, show details"].exists)
        app.buttons["Close details"].tap()

        openWord("学生", in: app)
        for part in ["⺍", "冖", "子", "一", "土"] {
            XCTAssertTrue(app.staticTexts[part].waitForExistence(timeout: 5), "\(part) in the page's parts tree")
        }
        let student = element("session-sentence", in: app).buttons["学生, show details"]
        XCTAssertEqual(open(student, in: app).value as? String, "xué sheng")
        XCTAssertTrue(student.isSelected)
        XCTAssertFalse(popover(in: app).frame.intersects(student.frame))
        attach("student-sentence-popover-grouping-off", app: app)
        closePopover(in: app)
        app.buttons["Close details"].tap()
        app.buttons["Close"].tap()

        // A common word row opens its details from its top edge beside the word, a 44 pt band even
        // without pinyin, and the details stay anchored to the word.
        let example = try XCTUnwrap(content.item(ItemID(kind: .character, key: "学"))?.examples.first)
        openTab("Characters", in: app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("学")
        app.buttons["character-学"].tap()
        let row = app.buttons["\(example.word), show details"]
        let play = app.buttons["Play \(example.word)"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(play.frame.height, 44)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: row.frame.maxX + 40, dy: play.frame.minY + 2)).tap()
        let heading = app.descendants(matching: .any)["word-details-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertEqual(heading.label, example.word)
        XCTAssertTrue(row.isSelected)
        XCTAssertFalse(popover(in: app).frame.intersects(row.frame))
        closePopover(in: app)
    }

    /// PM-10, PM-19: the card front has no details buttons; the back's character and common words open
    /// theirs, the common words carry their status, the character page shows its parts tree, and each
    /// occurrence of a repeated card word opens its own anchored popover.
    func testCardFrontHasNoDetailsAndRepeatedWordsOpenTheirOwn() throws {
        let content = try bundledContent()
        let character = try XCTUnwrap(content.characters(range: 1...1).first.flatMap { content.item($0.id) })
        let example = try XCTUnwrap(character.examples.first {
            content.item(ItemID(kind: .word, key: $0.word)) != nil
        })
        let app = launchApp()
        openTab("Today", in: app)
        app.buttons["today-start-characters"].tap()
        let prompt = app.buttons["session-prompt"]
        let gotIt = app.buttons["Got it"]
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@ OR identifier == %@", "Got it", "session-prompt"))
            .firstMatch.waitForExistence(timeout: 10))
        while gotIt.exists { gotIt.tap() }
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        XCTAssertEqual(prompt.label, character.text)
        let detailsButtons = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", ", show details"))
        XCTAssertEqual(detailsButtons.count, 0, "The front gives no details before the answer")
        attach("card-front", app: app)

        app.buttons["session-skip"].tap()
        let characterButton = app.buttons["\(character.text), show details"]
        XCTAssertEqual(open(characterButton, in: app).label, character.text)
        // A tap outside the panel, here on Continue, closes it and does not reach the button under it.
        let panel = popover(in: app)
        let continueButton = app.buttons["Continue"].frame
        let outside = CGPoint(x: continueButton.midX, y: continueButton.midY)
        XCTAssertFalse(panel.frame.contains(outside))
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: outside.x, dy: outside.y)).tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(characterButton.exists)
        XCTAssertFalse(characterButton.isSelected)
        // Session answers keep the common words collapsed until asked.
        let commonWords = app.buttons["session-common-words"]
        XCTAssertEqual(commonWords.value as? String, "Collapsed")
        commonWords.tap()
        XCTAssertEqual(commonWords.value as? String, "Expanded")
        XCTAssertEqual(element("session-example-status-\(example.word)", in: app).label, "New")
        XCTAssertEqual(open(app.buttons["\(example.word), show details"], in: app).label, example.word)
        attach("common-word-popover", app: app)
        closePopover(in: app)
        app.buttons["Close session"].tap()

        openTab("Characters", in: app)
        let cell = app.buttons["character-\(character.text)"]
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.tap()
        XCTAssertTrue(element("word-details-status-\(character.text)", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(popover(in: app).exists, "The parts tree is on the page")
        attach("character-page-parts", app: app)
        _ = open(app.buttons["\(example.word), show details"], in: app)
        attach("character-page-popover", app: app)
        closePopover(in: app)
        app.buttons["Close details"].tap()

        let repeated = try XCTUnwrap(content.words(range: 1...content.counts.words).lazy
            .compactMap { content.item($0.id) }
            .first { word in (word.sentence?.tokens.filter { $0.text == word.text }.count ?? 0) >= 2 })
        let sentence = try XCTUnwrap(repeated.sentence)
        openWord(repeated.text, in: app)
        let ruby = element("session-sentence", in: app)
        let tokens = sentence.tokens.filter { $0.itemID != nil }
        let readings = tokenReadings(sentence)
        XCTAssertEqual(ruby.label, sentence.hanzi)
        XCTAssertEqual(ruby.value as? String, tokens.compactMap { readings[$0.start] }.joined(separator: " "))
        XCTAssertEqual(ruby.buttons.count, tokens.count)
        let occurrences = tokens.indices.filter { tokens[$0].text == repeated.text }
        XCTAssertEqual(occurrences.count, 2)
        for (index, token) in tokens.enumerated() {
            let button = ruby.buttons.element(boundBy: index)
            XCTAssertEqual(button.label, "\(token.text), show details")
            try assertDetails(for: token, openedFrom: button, reading: readings[token.start], content: content, in: app)
            if let occurrence = occurrences.firstIndex(of: index) {
                XCTAssertTrue(button.isSelected, "occurrence \(occurrence) is highlighted")
                XCTAssertFalse(ruby.buttons.element(boundBy: occurrences[1 - occurrence]).isSelected)
                XCTAssertFalse(popover(in: app).frame.intersects(button.frame), "occurrence \(occurrence) stays visible")
                attach("repeated-word-\(occurrence + 1)", app: app)
            }
            closePopover(in: app)
        }
    }

    func testToneCorrectionHasFullTouchTargetWithoutPinyin() {
        let app = launchApp()
        openTab("Settings", in: app)
        turnOffSwitch("settings-show-pinyin", in: app)

        openTab("Characters", in: app)
        let character = app.buttons["character-一"]
        XCTAssertTrue(character.waitForExistence(timeout: 10))
        character.tap()
        app.buttons["I already know this"].tap()
        XCTAssertTrue(app.staticTexts["First quiz queued"].waitForExistence(timeout: 5))
        app.buttons["Close details"].tap()

        openTab("Today", in: app)
        app.buttons["today-start-characters"].tap()
        let prompt = app.buttons["session-prompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertEqual(prompt.label, "一")
        let pinyin = app.textFields["session-pinyin"]
        pinyin.tap()
        pinyin.typeText("yao4\n")
        app.textFields["session-meaning"].typeText("one\n")

        let ruby = element("session-corrected-ruby", in: app)
        let button = ruby.buttons["一, show details"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertTrue((ruby.value as? String ?? "").isEmpty)
        XCTAssertGreaterThanOrEqual(button.frame.width, 44)
        XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        let plays = app.playCount
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.1)).tap()

        let heading = element("word-details-heading", in: app)
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertEqual(heading.label, "一")
        XCTAssertEqual(heading.value as? String, "yāo")
        XCTAssertTrue(button.isSelected)
        XCTAssertFalse(popover(in: app).frame.intersects(button.frame))
        let playback = element("debug-audio-state", in: app)
        app.assertPlayCount(plays + 1)
        XCTAssertEqual(playback.value as? String, "syl/yao1|file")
        popover(in: app).buttons["Play word"].tap()
        app.assertPlayCount(plays + 2)
        XCTAssertEqual(playback.value as? String, "syl/yao1|file")
        attach("tone-correction-popover", app: app)
        closePopover(in: app)
    }

    /// The character on a session answer plays once and opens its details next to it, with the other
    /// readings and the parts; at XXL the details open as a sheet instead. Long meanings stay inside them.
    func testSessionCharacterOpensPopoverOrSheetAtXXL() throws {
        let content = try bundledContent()
        let character = try XCTUnwrap(content.characters(range: 1...1).first.flatMap { content.item($0.id) })
        let key = try XCTUnwrap(character.standardPronunciations.first?.audioKey)
        let others = character.standardPronunciations.dropFirst().map(\.pinyinMarks)
        XCTAssertFalse(others.isEmpty)
        for size in ["L", "XXL"] {
            let app = launchApp(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"])
            openTab("Today", in: app)
            app.buttons["today-start-characters"].tap()
            let gotIt = app.buttons["Got it"]
            XCTAssertTrue(gotIt.waitForExistence(timeout: 10))
            while gotIt.exists { gotIt.tap() }
            let skip = app.buttons["session-skip"]
            XCTAssertTrue(skip.waitForExistence(timeout: 5))
            skip.tap()
            let glyph = app.buttons["\(character.text), show details"]
            XCTAssertTrue(glyph.waitForExistence(timeout: 5))
            let anchor = glyph.frame
            let plays = app.playCount
            let heading = open(glyph, in: app)
            XCTAssertEqual(heading.label, character.text)
            let playback = element("debug-audio-state", in: app)
            let played = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "\(key)|file"), object: playback)
            XCTAssertEqual(XCTWaiter.wait(for: [played], timeout: 5), .completed)
            // One play per open, popover or sheet; replay plays the same key once more.
            app.assertPlayCount(plays + 1)
            let panel = popover(in: app)
            let alternates = element("word-details-alternates", in: app)
            XCTAssertTrue(alternates.exists)
            for reading in others { XCTAssertTrue(alternates.label.contains(reading), reading) }
            XCTAssertTrue(element("word-details-status-\(character.text)", in: app).exists)
            XCTAssertTrue(panel.buttons["Play word"].isHittable)
            panel.buttons["Play word"].tap()
            app.assertPlayCount(plays + 2)
            XCTAssertEqual(playback.value as? String, "\(key)|file")
            let scroll = app.scrollViews["word-details-scroll"]
            XCTAssertTrue(app.frame.contains(scroll.frame), "\(scroll.frame) must fit within \(app.frame)")
            if size == "XXL" {
                // The sheet covers the card; its close button sits above where the character was.
                XCTAssertLessThan(panel.buttons["Close details"].frame.minY, anchor.minY)
            } else {
                // The anchored panel leaves the character visible.
                XCTAssertFalse(panel.frame.intersects(anchor))
            }
            attach("session-character-details-\(size.lowercased())", app: app)
            closePopover(in: app)
            app.assertPlayCount(plays + 2)
            XCTAssertTrue(app.buttons["Continue"].isHittable)
            app.terminate()
        }
    }

    func testSentenceWordUsesSheetAtXXL() {
        let app = launchApp(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"])
        openWord("学生", in: app)
        let student = element("session-sentence", in: app).buttons["学生, show details"]
        XCTAssertTrue(student.waitForExistence(timeout: 5))
        XCTAssertEqual(open(student, in: app).value as? String, "xué sheng")
        XCTAssertTrue(app.buttons["Play word"].isHittable)
        attach("student-sentence-xxl-sheet", app: app)
        closePopover(in: app)
    }

    /// Launches at the default text size unless the test passes its own, so a device left at a
    /// larger size by another run still shows the popover.
    private func launchGallery(
        arguments: [String] = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
    ) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-designGallery", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            + arguments
        app.launch()
        let details = app.buttons["Details"]
        XCTAssertTrue(details.wait(for: \.isHittable, toEqual: true, timeout: 10))
        // Match the gallery's segment taps and avoid XCTest's automatic hit-point calculation.
        details.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(details.isSelected)
        return app
    }

    private func launchApp(
        _ arguments: [String] = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
    ) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + arguments
        app.launch()
        return app
    }

    private func bundledContent() throws -> ContentStore {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "content", withExtension: "sqlite"))
        return try ContentStore(path: url.path)
    }

    /// The reading of each sentence word, by its start offset: the sentence pinyin syllables in order.
    private func tokenReadings(_ sentence: Sentence) -> [Int: String] {
        var syllables = sentence.pinyinMarks.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
            .makeIterator()
        var readings: [Int: String] = [:]
        for token in sentence.tokens {
            let count = token.text.filter { !$0.isPunctuation && !$0.isWhitespace }.count
            readings[token.start] = (0..<count).compactMap { _ in syllables.next() }.joined(separator: " ")
        }
        return readings
    }

    /// The first meaning in the default language order, French then English.
    private func firstMeaning(of item: Item) throws -> String {
        let primary = item.glosses.filter(\.isPrimary)
        let language = try XCTUnwrap([Lang.fr, .en].first { language in primary.contains { $0.lang == language } })
        return primary.filter { $0.lang == language }.map(\.text).joined(separator: ", ")
    }

    private func assertDetails(
        for token: SentenceToken, openedFrom button: XCUIElement, reading: String?,
        content: ContentStore, in app: XCUIApplication
    ) throws {
        let heading = open(button, in: app)
        XCTAssertEqual(heading.label, token.text)
        XCTAssertEqual(heading.value as? String, try XCTUnwrap(reading))
        let item = try XCTUnwrap(token.itemID.flatMap { content.item($0) })
        let first = popover(in: app).scrollViews["word-details-scroll"].staticTexts.firstMatch
        XCTAssertEqual(first.label, try firstMeaning(of: item), token.text)
    }

    private func openTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.firstMatch.buttons[name]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
    }

    private func turnOffSwitch(_ identifier: String, in app: XCUIApplication) {
        let toggle = app.switches[identifier]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let off = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [off], timeout: 10), .completed, identifier)
    }

    /// Opens the word's page from the Words search; a search left from a previous word is replaced.
    private func openWord(_ text: String, in app: XCUIApplication) {
        openTab("Words", in: app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        if let current = field.value as? String, !current.isEmpty, current != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        field.typeText(text)
        let row = app.buttons["word-\(text)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), text)
        row.tap()
        XCTAssertTrue(app.staticTexts["Word details"].waitForExistence(timeout: 5))
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier]
    }

    private func popover(in app: XCUIApplication) -> XCUIElement {
        element("word-details", in: app)
    }

    private func closePopover(in app: XCUIApplication) {
        let panel = popover(in: app)
        panel.buttons["Close details"].tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    }

    @discardableResult
    private func open(_ button: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        let heading = app.descendants(matching: .any)["word-details-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        return heading
    }

    private func assertMeaningOrder(_ primary: String, _ secondary: String, in app: XCUIApplication) {
        let first = app.staticTexts[primary]
        let second = app.staticTexts[secondary]
        XCTAssertTrue(first.exists)
        XCTAssertTrue(second.exists)
        XCTAssertLessThan(first.frame.minY, second.frame.minY)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews["word-details-scroll"]
        XCTAssertTrue(element.exists)
        XCTAssertTrue(scroll.isHittable)
        if !element.isHittable || element.frame.maxY > scroll.frame.maxY + 1 {
            let viewport = scroll.frame.intersection(app.frame)
            XCTAssertFalse(viewport.isEmpty)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: viewport.midX, dy: viewport.minY + viewport.height * 0.8))
            let end = origin.withOffset(CGVector(dx: viewport.midX, dy: viewport.minY + viewport.height * 0.2))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        }
        XCTAssertTrue(element.isHittable)
        XCTAssertLessThanOrEqual(element.frame.maxY, scroll.frame.maxY + 1)
    }

    private func attach(_ name: String, app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
