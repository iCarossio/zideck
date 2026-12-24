import HanziKit
import XCTest

final class SessionUITests: XCTestCase {
    @MainActor
    func testFlipSessionStoresAllFourGradesWithoutKeyboard() async throws {
        continueAfterFailure = false
        let content = try bundledContent()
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
        let gradeLabels: [Rating: String] = [.again: "Again", .hard: "Hard", .good: "Good", .easy: "Easy"]
        let typeInstead = app.buttons["Type the answer instead"]
        let answerGlyph = app.buttons["session-ruby"]
        let card = app.scrollViews.containing(.any, identifier: "session-status").firstMatch
        var introductions = 0
        var passed: Set<String> = []
        var presentations: [(item: String, rating: Rating)] = []
        // Where the grades sit on a back, so later fronts, retries included, are tapped right there.
        var gradeCentres: [CGPoint] = []
        for index in 0..<10 {
            while gotIt.exists {
                XCTAssertLessThan(introductions, 5)
                XCTAssertEqual(app.keyboards.count, 0)
                gotIt.tap()
                introductions += 1
            }
            if done.exists { break }
            XCTAssertTrue(show.exists || show.waitForExistence(timeout: 5))
            XCTAssertEqual(progress.label, "\(passed.count + 1) of 5")
            XCTAssertEqual(app.keyboards.count, 0)
            XCTAssertFalse(app.textFields["session-pinyin"].exists)
            XCTAssertFalse(app.textFields["session-meaning"].exists)
            let item = prompt.label
            let count = progress.label
            // The grades show only with the answer; the header offers typing on the front only.
            for label in gradeLabels.values { XCTAssertFalse(app.buttons[label].exists) }
            XCTAssertTrue(typeInstead.isHittable)
            let frontGlyph = prompt.frame
            let frontCard = card.frame
            if index == 0 {
                XCTAssertTrue((playback.value as? String ?? "").isEmpty)
                XCTAssertFalse(app.buttons["Play pronunciation"].exists)
                attach("flip-front", app: app)
                attachTree("flip-front-tree", app: app)
            }

            // The first front is tapped beside the home indicator, under the content, the next four where
            // each grade will appear, and the retry beside the home indicator again.
            let plays = app.playCount
            let cardItem = try XCTUnwrap(content.item(ItemID(kind: .character, key: item)))
            if index == 0 || app.staticTexts["session-previous-mistake"].exists {
                tap(CGPoint(x: app.frame.midX, y: app.frame.maxY - 20), in: app)
            } else if index <= gradeCentres.count {
                tap(gradeCentres[index - 1], in: app)
            } else {
                try tapWithoutQuiescence(show, app: app)
            }
            try await sampleKeyboard(in: app, expectedVisible: false)
            let rating = index < firstGrades.count ? firstGrades[index] : .easy
            let grade = app.buttons[try XCTUnwrap(gradeLabels[rating])]
            XCTAssertTrue(grade.exists || grade.waitForExistence(timeout: 5))
            // Good is highlighted, or Hard once the card was missed.
            let missed = presentations.contains { $0.item == item }
            XCTAssertEqual(gradeLabels.values.filter { app.buttons[$0].isSelected }, [missed ? "Hard" : "Good"])
            assertFlipAutoplay(of: cardItem, after: plays, in: app)
            let logs = try await reviewLogs(in: store)
            XCTAssertEqual(logs.count, presentations.count)
            XCTAssertEqual(progress.label, count)
            XCTAssertFalse(typeInstead.exists)
            // The character and the card keep their frames when the card flips, on retries too.
            XCTAssertEqual(answerGlyph.label, "\(item), show details")
            assertSameFrame(answerGlyph.frame, frontGlyph, item)
            assertSameFrame(card.frame, frontCard, item)
            if index == 0 {
                gradeCentres = ["Again", "Hard", "Good", "Easy"].map { app.buttons[$0].frame }
                    .map { CGPoint(x: $0.midX, y: $0.midY) }
                // After the answer shows, the margin beside the card and the bottom edge do nothing.
                tap(CGPoint(x: frontCard.minX / 2, y: frontCard.midY), in: app)
                tap(CGPoint(x: app.frame.midX, y: app.frame.maxY - 20), in: app)
                XCTAssertTrue(grade.isHittable)
                XCTAssertEqual(answerGlyph.label, "\(item), show details")
                XCTAssertEqual(progress.label, count)
            }
            if index == 0 {
                // Only the four ratings, without interval previews or duplicate prefixes.
                for label in gradeLabels.values {
                    let button = app.buttons[label]
                    XCTAssertTrue(button.isHittable)
                    XCTAssertEqual(button.value as? String ?? "", "", label)
                }
                for retired in ["Didn't know", "Knew it", "How well did you know it?"] {
                    XCTAssertFalse(app.descendants(matching: .any)[retired].exists, retired)
                }
                // No speaker on the answer: the character plays and opens its details.
                XCTAssertFalse(app.buttons["Play pronunciation"].exists)
                attach("flip-back", app: app)
                attachTree("flip-back-tree", app: app)
                try assertCharacterDetailsCloseOverGrades(cardItem, count: count, app: app)
            }
            // The next card and every retry start with the common words collapsed, even after they were opened.
            try openCommonWords(of: item, content: content, app: app)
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

        let logs = try await reviewLogs(in: store)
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

        // A character without common words shows no empty disclosure, flipped or typed.
        let (app, _, glosses) = try await launchCardBack(for: ItemID(kind: .character, key: "您"))
        let study = app.buttons["today-start-characters"]
        for typeAnswers in [false, true] {
            XCTAssertTrue(study.waitForExistence(timeout: 10))
            study.tap()
            if typeAnswers {
                app.buttons["Type the answer instead"].tap()
                app.buttons["session-skip"].tap()
            } else {
                app.buttons["Show answer"].tap()
            }
            XCTAssertTrue(app.staticTexts[glosses[0]].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["session-common-words"].exists)
            for title in ["Again", "Hard", "Good", "Easy"] {
                XCTAssertTrue(app.buttons[title].isHittable, title)
            }
            attach(typeAnswers ? "typed-card-back-no-common-words" : "flip-card-back-no-common-words", app: app)
            if typeAnswers {
                // Typing chosen for one card ends with it: the retry of the missed card opens flipped again.
                app.buttons["Continue"].tap()
                XCTAssertTrue(app.buttons["Show answer"].waitForExistence(timeout: 5))
                XCTAssertFalse(app.textFields["session-pinyin"].exists)
                XCTAssertTrue(app.buttons["Type the answer instead"].exists)
            }
            app.buttons["Close session"].tap()
        }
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
            let frontGlyph = app.staticTexts["session-prompt"]
            XCTAssertTrue(frontGlyph.waitForExistence(timeout: 10))
            let glyphFrame = frontGlyph.frame
            if typeAnswers {
                // The header switches this card to typing without showing the answer.
                let useTyping = app.buttons["Type the answer instead"]
                XCTAssertTrue(useTyping.isHittable)
                XCTAssertGreaterThanOrEqual(useTyping.frame.width, 44)
                XCTAssertGreaterThanOrEqual(useTyping.frame.height, 44)
                useTyping.tap()
                XCTAssertTrue(app.buttons["session-skip"].waitForExistence(timeout: 5))
                XCTAssertFalse(app.buttons["Again"].exists)
                XCTAssertFalse(useTyping.exists)
            }
            if typeAnswers, let mistonedPinyin {
                answer(mistonedPinyin, glosses[1], app: app)
                let correction = app.descendants(matching: .any)["session-corrected-ruby"]
                XCTAssertTrue(correction.waitForExistence(timeout: 5))
                XCTAssertEqual(correction.value as? String, "liǎo")
            } else {
                let reveal = app.buttons[typeAnswers ? "session-skip" : "Show answer"]
                XCTAssertTrue(reveal.waitForExistence(timeout: 10))
                // VoiceOver reads the reveal button by its label; activating it shows the answer.
                XCTAssertEqual(reveal.label, typeAnswers ? "I don't know yet, show me" : "Show answer")
                XCTAssertTrue(reveal.isEnabled)
                XCTAssertTrue(reveal.isHittable)
                attachTree(typeAnswers ? "typed-card-front-tree" : "flip-card-front-tree", app: app)
                reveal.tap()
            }

            let hanzi = app.descendants(matching: .any)["session-ruby"]
            let reading = app.staticTexts["session-reading"]
            let primary = app.staticTexts[glosses[0]]
            let secondary = app.staticTexts.matching(identifier: glosses[1]).firstMatch
            let examples = app.buttons["session-common-words"]
            let progress = app.staticTexts["session-progress"]
            let playback = app.descendants(matching: .any)["debug-audio-state"]
            XCTAssertTrue(primary.waitForExistence(timeout: 5))
            // Both answers keep the rank in context: in the flip status line, and beside the typed status chip.
            let rank = typeAnswers
                ? app.staticTexts["session-rank"].label
                : app.descendants(matching: .any)["session-status"].label
            XCTAssertTrue(rank.localizedCaseInsensitiveContains("rank \(card.rank)"), rank)
            // The answer has no speaker of its own: the character plays and opens its details.
            XCTAssertFalse(app.buttons["Play pronunciation"].exists)
            XCTAssertGreaterThanOrEqual(hanzi.frame.width, 44)
            XCTAssertGreaterThanOrEqual(hanzi.frame.height, 44)
            if !typeAnswers {
                XCTAssertEqual(hanzi.frame.minY, glyphFrame.minY, accuracy: 0.5)
                XCTAssertEqual(hanzi.frame.midX, glyphFrame.midX, accuracy: 0.5)
            }
            XCTAssertTrue(reading.isHittable)
            // One centred composition: the character, then its reading, then the translations in the user's order.
            XCTAssertLessThanOrEqual(hanzi.frame.maxY, reading.frame.minY)
            XCTAssertEqual(reading.frame.midX, app.frame.midX, accuracy: 1)
            XCTAssertEqual(hanzi.frame.midX, app.frame.midX, accuracy: 1)
            XCTAssertEqual(reading.frame.midX, hanzi.frame.midX, accuracy: 1)
            XCTAssertEqual(primary.frame.midX, app.frame.midX, accuracy: 1)
            XCTAssertEqual(secondary.frame.midX, app.frame.midX, accuracy: 1)
            XCTAssertTrue(secondary.isHittable)
            XCTAssertLessThan(hanzi.frame.maxY, primary.frame.minY)
            XCTAssertLessThan(primary.frame.minY, secondary.frame.minY)
            XCTAssertLessThan(secondary.frame.minY, examples.frame.minY)
            XCTAssertGreaterThanOrEqual(examples.frame.height + 0.000_001, 44)

            // Common words start collapsed on every card and open in place.
            let example = try XCTUnwrap(card.examples.first)
            let word = app.buttons["\(example.word), show details"]
            let row = app.descendants(matching: .any)["session-example-row-\(example.word)"]
            XCTAssertEqual(examples.value as? String, "Collapsed")
            XCTAssertFalse(row.exists)
            attach(typeAnswers ? "typed-card-back-collapsed" : "flip-card-back-collapsed", app: app)
            attachTree(typeAnswers ? "typed-card-back-collapsed-tree" : "flip-card-back-collapsed-tree", app: app)
            let count = progress.label
            if opensWordPanel { try assertCharacterDetailsCloseOverGrades(card, count: count, app: app) }
            examples.tap()
            XCTAssertEqual(examples.value as? String, "Expanded")
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            attachTree(typeAnswers ? "typed-card-back-expanded-tree" : "flip-card-back-expanded-tree", app: app)
            for listed in card.examples {
                XCTAssertTrue(app.descendants(matching: .any)["session-example-row-\(listed.word)"].exists, listed.word)
            }
            XCTAssertTrue(word.isHittable)
            let grading = app.buttons["Again"]
            let scroll = app.scrollViews.firstMatch
            // Opening the list never leaves a row cut at the top of the card.
            XCTAssertTrue(
                scroll.frame.insetBy(dx: 0, dy: -1).contains(examples.frame), "\(examples.frame) must fit within \(scroll.frame)"
            )
            // The card rests at the top of a row, so the headword, reading and translations are never cut there.
            let assertNoRowCutAtTop = {
                for above in [hanzi, reading, primary, secondary] where above.exists {
                    XCTAssertTrue(
                        above.frame.maxY <= scroll.frame.minY + 1 || above.frame.minY >= scroll.frame.minY - 1,
                        "\(above.frame) is cut by \(scroll.frame)"
                    )
                }
            }
            assertNoRowCutAtTop()
            XCTAssertTrue(scroll.frame.contains(row.frame), "\(row.frame) must fit within \(scroll.frame)")
            XCTAssertLessThanOrEqual(row.frame.maxY, grading.frame.minY)
            if typeAnswers { XCTAssertTrue(row.buttons["Play \(example.word)"].isHittable) }
            if !typeAnswers {
                XCTAssertTrue(app.buttons["session-ruby"].isHittable)
            }
            let filename = typeAnswers ? "typed-card-back" : "flip-card-back"
            let suffix = contentSize == "XL" ? "-wrapped-xl" : "-wrapped"
            attach(opensWordPanel ? filename : filename + suffix, app: app)

            if opensWordPanel {
                word.tap()
                XCTAssertTrue(app.descendants(matching: .any)["word-details-heading"].waitForExistence(timeout: 5))
                if !typeAnswers { attach("word-panel", app: app) }
                app.descendants(matching: .any)["word-details"].buttons["Close details"].tap()
                // Returning from the word keeps the list open.
                XCTAssertTrue(row.waitForExistence(timeout: 5))
                XCTAssertEqual(examples.value as? String, "Expanded")
                // Scrolled to its end, the card still starts at a whole row and shows its last common word.
                scroll.swipeUp()
                scroll.swipeUp()
                assertNoRowCutAtTop()
                let last = try XCTUnwrap(card.examples.last)
                XCTAssertTrue(scroll.frame.contains(app.buttons["\(last.word), show details"].frame), last.word)
                attach(typeAnswers ? "typed-card-back-scrolled-end" : "flip-card-back-scrolled-end", app: app)
                scroll.swipeDown()
                scroll.swipeDown()
            }
            // The last sound played (the headword, or the word from its panel); a headword replay would replace it.
            let settled = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value != ''"), object: playback
            )
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
            let played = playback.value as? String ?? ""
            let last = try XCTUnwrap(card.examples.last)
            scroll.swipeUp()
            scroll.swipeUp()
            assertNoRowCutAtTop()
            let lastWord = app.buttons["\(last.word), show details"]
            XCTAssertTrue(lastWord.isHittable)
            XCTAssertTrue(scroll.frame.contains(lastWord.frame))
            XCTAssertTrue(grading.isHittable)
            attach(typeAnswers ? "typed-card-back-scrolled-end" : "flip-card-back-scrolled-end", app: app)
            scroll.swipeDown()
            scroll.swipeDown()
            examples.tap()
            XCTAssertEqual(examples.value as? String, "Collapsed")
            XCTAssertFalse(row.exists)
            examples.tap()
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            // Opening and closing the list neither grades, advances nor replays the headword.
            XCTAssertEqual(progress.label, count)
            XCTAssertTrue(grading.isHittable)
            XCTAssertEqual(playback.value as? String ?? "", played)
            if !typeAnswers { app.buttons["Close session"].tap() }
        }
    }

    @MainActor
    func testWordCardBackShowsMeaningBeforeToneCorrection() async throws {
        continueAfterFailure = false
        let (app, card, glosses) = try await launchCardBack(for: ItemID(kind: .word, key: "一点"))
        let store = try persistentProgressStore()
        let study = app.buttons["today-review-only-words"]
        for typeAnswers in [false, true] {
            XCTAssertTrue(study.waitForExistence(timeout: 10))
            study.tap()
            let reveal = app.buttons[typeAnswers ? "Type the answer instead" : "Show answer"]
            XCTAssertTrue(reveal.waitForExistence(timeout: 10))
            if typeAnswers {
                reveal.tap()
                answer("yi1dianr5", "a bit", app: app)
            } else {
                let labels = ["Again", "Hard", "Good", "Easy"]
                let grades = labels.map { app.buttons[$0] }
                let scroll = app.scrollViews.containing(.any, identifier: "session-status").firstMatch
                let prompt = app.staticTexts["session-prompt"]
                let ruby = app.descendants(matching: .any)["session-ruby"]
                let progress = app.staticTexts["session-progress"]
                let bottom = CGPoint(x: app.frame.midX, y: app.frame.maxY - 20)
                var targets = [bottom]
                for index in 0...labels.count + 1 {
                    XCTAssertTrue(reveal.waitForExistence(timeout: 5))
                    XCTAssertTrue(grades.allSatisfy { !$0.exists })
                    let front = scroll.frame
                    XCTAssertEqual(prompt.label, card.text)
                    XCTAssertEqual(prompt.value as? String ?? "", "")
                    let rubyFrame = prompt.frame
                    let glyphs = glyphFrames(of: card.text, in: prompt)
                    if index == 0 || index == labels.count + 1 {
                        let name = index == 0 ? "flip-word-front" : "flip-word-retry-front"
                        attach(name, app: app)
                        attachTree("\(name)-tree", app: app)
                    }
                    let count = progress.label
                    let plays = app.playCount
                    tap(index < targets.count ? targets[index] : bottom, in: app)
                    XCTAssertTrue(grades[0].waitForExistence(timeout: 5))
                    assertSameFrame(scroll.frame, front, card.text)
                    assertSameFrame(ruby.frame, rubyFrame, card.text)
                    for (actual, expected) in zip(glyphFrames(of: card.text, in: ruby), glyphs) {
                        assertSameFrame(actual, expected, card.text)
                    }
                    assertFlipAutoplay(of: card, after: plays, in: app)
                    XCTAssertEqual(progress.label, count)
                    let logs = try await reviewLogs(in: store)
                    XCTAssertEqual(logs.map(\.rating), Array(repeating: .again, count: index))
                    if index == 0 {
                        attach("flip-word-first-back", app: app)
                        attachTree("flip-word-first-back-tree", app: app)
                        targets += grades.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
                        tap(CGPoint(x: front.minX / 2, y: front.midY), in: app)
                        tap(bottom, in: app)
                        XCTAssertEqual(progress.label, count)
                        XCTAssertEqual(ruby.label, card.text)
                        XCTAssertTrue(grades.allSatisfy(\.isHittable))
                        app.assertPlayCount(plays + 1)
                    }
                    if index <= labels.count { grades[0].tap() }
                }
            }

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
            if !typeAnswers { attachTree("flip-word-back-tree", app: app) }
            // The revealed word plays from its details; the answer has no speaker of its own.
            XCTAssertFalse(app.buttons["Play pronunciation"].exists)
            let playback = app.descendants(matching: .any)["debug-audio-state"]
            let key = try XCTUnwrap(card.standardPronunciations.first?.audioKey)
            let sentence = app.buttons["Play sentence"]
            if sentence.isHittable {
                sentence.tap()
                _ = waitForAudio("sent/\(card.text)", element: playback)
            }
            let plays = app.playCount
            ruby.buttons["\(card.text), show details"].tap()
            let panel = app.descendants(matching: .any)["word-details"]
            XCTAssertTrue(panel.waitForExistence(timeout: 5))
            _ = waitForAudio(key, element: playback)
            app.assertPlayCount(plays + 1)
            if !typeAnswers && !panel.frame.intersects(ruby.frame) {
                let grade = try XCTUnwrap(["Again", "Hard", "Good", "Easy"].map { app.buttons[$0].frame }
                    .first { !panel.frame.contains(CGPoint(x: $0.midX, y: $0.midY)) })
                let progress = app.staticTexts["session-progress"].label
                let logs = try await reviewLogs(in: store)
                tap(CGPoint(x: grade.midX, y: grade.midY), in: app)
                XCTAssertEqual(app.staticTexts["session-progress"].label, progress)
                let after = try await reviewLogs(in: store)
                XCTAssertEqual(after.map(\.rating), logs.map(\.rating))
                XCTAssertEqual(ruby.label, card.text)
            } else {
                panel.buttons["Close details"].tap()
            }
            XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
            app.assertPlayCount(plays + 1)
            if !typeAnswers { app.buttons["Close session"].tap() }
        }
    }

    @MainActor
    func testLongGlossTallerThanCardStaysReadableToItsEnd() async throws {
        continueAfterFailure = false
        let (app, _, glosses) = try await launchCardBack(for: ItemID(kind: .word, key: "加以"), contentSize: "XXL")
        app.buttons["today-start-words"].tap()
        let show = app.buttons["Show answer"]
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        show.tap()

        // Match the full gloss by predicate because XCTest cannot subscript this long a label.
        let gloss = app.staticTexts.matching(NSPredicate(format: "label == %@", glosses[1])).firstMatch
        let scroll = app.scrollViews.containing(.any, identifier: "session-status").firstMatch
        XCTAssertTrue(gloss.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(gloss.frame.height, scroll.frame.height)
        XCTAssertGreaterThan(gloss.frame.maxY, scroll.frame.maxY)
        for _ in 0..<4 { scroll.swipeUp() }
        XCTAssertGreaterThan(gloss.frame.maxY, scroll.frame.minY)
        XCTAssertLessThanOrEqual(gloss.frame.maxY, scroll.frame.maxY + 1)
        for title in ["Again", "Hard", "Good", "Easy"] { XCTAssertTrue(app.buttons[title].isHittable, title) }
        attach("flip-long-gloss-end-xxl", app: app)
    }

    @MainActor
    func testTypingOverrideResetsForNextCardAndRetry() async throws {
        continueAfterFailure = false
        let retry = ItemID(kind: .character, key: "会")
        let arrive = ItemID(kind: .character, key: "到")
        let (initial, card, _) = try await launchCardBack(for: arrive)
        let store = try persistentProgressStore()
        try await store.save(state: CardState(item: retry, status: .review, stability: 2, difficulty: 5,
                                             due: .distantPast, reps: 2))
        initial.terminate()
        let app = launch(reset: false)
        app.buttons["today-start-characters"].tap()
        let typeInstead = app.buttons["Type the answer instead"]
        XCTAssertTrue(typeInstead.waitForExistence(timeout: 5))
        typeInstead.tap()
        XCTAssertEqual(app.buttons["session-prompt"].label, retry.key)
        app.buttons["session-skip"].tap()
        app.buttons["Again"].tap()
        app.buttons["Continue"].tap()

        let prompt = app.staticTexts["session-prompt"]
        let reveal = app.buttons["Show answer"]
        let glyph = app.buttons["session-ruby"]
        let scroll = app.scrollViews.containing(.any, identifier: "session-status").firstMatch
        let progress = app.staticTexts["session-progress"]
        let content = try bundledContent()
        for item in [card, try XCTUnwrap(content.item(retry))] {
            let isRetry = item.id == retry
            let name = isRetry ? "hui-retry" : "dao"
            XCTAssertTrue(reveal.waitForExistence(timeout: 5))
            XCTAssertTrue(typeInstead.isHittable)
            XCTAssertFalse(app.textFields["session-pinyin"].exists)
            XCTAssertEqual(prompt.label, item.text)
            XCTAssertEqual(app.staticTexts["session-previous-mistake"].exists, isRetry)
            let cardFrame = scroll.frame
            let glyphFrame = prompt.frame
            let plays = app.playCount
            attach("\(name)-front", app: app)
            tap(CGPoint(x: app.frame.midX, y: app.frame.maxY - 20), in: app)
            XCTAssertTrue(glyph.waitForExistence(timeout: 5))
            assertSameFrame(glyph.frame, glyphFrame, item.text)
            assertSameFrame(scroll.frame, cardFrame, item.text)
            assertFlipAutoplay(of: item, after: plays, in: app)
            XCTAssertEqual(app.buttons["session-common-words"].value as? String, "Collapsed")
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Also '")).firstMatch.exists)
            attach("\(name)-back", app: app)
            attachTree("\(name)-back-tree", app: app)
            let count = progress.label
            if !isRetry {
                try assertCharacterDetailsCloseOverGrades(item, count: count, app: app)
            }
            let logs = try await reviewLogs(in: store)
            XCTAssertEqual(logs.map(\.rating), isRetry ? [.again, .good] : [.again])
            XCTAssertEqual(progress.label, count)
            app.buttons["Good"].tap()
        }
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func reviewLogs(in store: ProgressStore) async throws -> [ReviewLog] {
        struct Export: Decodable {
            struct Review: Decodable { let log: ReviewLog }
            let reviewLog: [Review]
        }
        return try JSONDecoder().decode(Export.self, from: await store.exportJSON()).reviewLog.map(\.log)
    }

    @MainActor
    private func assertFlipAutoplay(of item: Item, after count: Int, in app: XCUIApplication) {
        let key = item.standardPronunciations.first?.audioKey
        XCTAssertNotNil(key)
        app.assertPlayCount(count + 1)
        if let key {
            _ = waitForAudio(key, element: app.descendants(matching: .any)["debug-audio-state"])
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
        let prompt = app.staticTexts["session-prompt"]
        XCTAssertEqual(prompt.label, "我们")
        XCTAssertEqual(prompt.value as? String ?? "", "")
        let rubyFrame = prompt.frame
        let glyphs = glyphFrames(of: prompt.label, in: prompt)
        let scroll = app.scrollViews.containing(.any, identifier: "session-status").firstMatch
        let cardFrame = scroll.frame
        attach("flip-word-front-pinyin-off", app: app)
        let status = app.descendants(matching: .any)["session-status"]
        let frontStatus = status.label
        XCTAssertTrue(frontStatus.contains("In progress"), frontStatus)
        show.tap()

        let reading = app.staticTexts["session-reading"]
        XCTAssertTrue(reading.waitForExistence(timeout: 5))
        XCTAssertEqual(reading.label, "wǒ men")
        let ruby = app.descendants(matching: .any)["session-ruby"]
        XCTAssertEqual(ruby.value as? String ?? "", "")
        assertSameFrame(ruby.frame, rubyFrame, "我们")
        for (actual, expected) in zip(glyphFrames(of: ruby.label, in: ruby), glyphs) {
            assertSameFrame(actual, expected, ruby.label)
        }
        assertSameFrame(scroll.frame, cardFrame, "我们")
        XCTAssertEqual(status.label, frontStatus)
        attach("flip-word-pinyin-off", app: app)
    }

    @MainActor
    func testSessionProgressCountsFirstPassesAndFinalMisses() throws {
        continueAfterFailure = false
        let content = try bundledContent()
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
            XCTAssertEqual(progress.label, "1 of \(total)")
            XCTAssertEqual(progress.value as? String, "0% complete")
            advanceIntroductions(app)
            XCTAssertGreaterThan(track.frame.width, 0)
            let openingFillWidth = fill.frame.width
            XCTAssertEqual(openingFillWidth, 0)

            for (index, rating) in (passes ? ["Again", "Easy", "Easy"] : ["Again", "Again", "Easy"]).enumerated() {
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
                let character = prompt.label
                app.buttons["session-skip"].tap()
                let grade = app.buttons[rating]
                XCTAssertTrue(grade.waitForExistence(timeout: 5))
                // Every showing, retries included, starts with the common words collapsed; opening them never grades.
                try openCommonWords(of: character, content: content, app: app)
                if !passes && index == 1 { attach("retry-back-expanded", app: app) }
                if !passes && index == 1 { assertGradesVisible(app) }
                grade.tap()
                app.buttons["Continue"].tap()

                let done = passes ? index : index == 2 ? 1 : 0
                XCTAssertEqual(progress.label, "\(min(done + 1, total)) of \(total)")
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
        expectation(for: NSPredicate(format: "label == 'Learn 10 more characters'"), evaluatedWith: start)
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
        for title in ["Again", "Hard", "Good", "Easy"] {
            XCTAssertEqual(app.buttons[title].value as? String ?? "", "", "\(title) shows no interval preview")
        }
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

        let commonWords = app.buttons["session-common-words"]
        XCTAssertEqual(commonWords.value as? String, "Collapsed")
        commonWords.tap()
        let example = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play '")).element(boundBy: 1)
        let scroll = app.scrollViews.firstMatch
        if !example.isHittable { scroll.swipeUp() }
        XCTAssertTrue(example.isHittable)
        example.tap()
        let audioChanged = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@ AND value != ''", secondSource), object: playback
        )
        XCTAssertEqual(XCTWaiter.wait(for: [audioChanged], timeout: 5), .completed)
        // The character replays from its details, once.
        let plays = app.playCount
        app.buttons["我, show details"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["word-details-heading"].waitForExistence(timeout: 5))
        waitForValue(secondSource, element: playback)
        app.assertPlayCount(plays + 1)
        let panel = app.descendants(matching: .any)["word-details"]
        panel.buttons["Close details"].tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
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
        XCTAssertEqual(app.buttons["today-start-characters"].label, "Learn 10 more characters")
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
    func testEmptyWordSession() async throws {
        continueAfterFailure = false
        let app = launch(reset: true)
        app.terminate()
        app.launchArguments.removeLast()
        let store = try persistentProgressStore()
        try await store.save(settings: UserSettings(newWordsPerDay: 0))
        app.launch()

        let words = app.tabBars.firstMatch.buttons["Words"]
        XCTAssertTrue(words.waitForExistence(timeout: 10))
        words.tap()
        app.buttons["Study words"].tap()
        XCTAssertTrue(app.staticTexts["Nothing due"].waitForExistence(timeout: 10))
        attach("empty", app: app)
        app.buttons["Done"].tap()
        XCTAssertTrue(words.waitForExistence(timeout: 5))
        XCTAssertTrue(words.isSelected)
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

    /// A character with common words shows the control collapsed on every showing; opening it lists them in place.
    @MainActor
    private func openCommonWords(of character: String, content: ContentStore, app: XCUIApplication) throws {
        let item = try XCTUnwrap(content.item(ItemID(kind: .character, key: character)), character)
        let commonWords = app.buttons["session-common-words"]
        guard let first = item.examples.first else {
            XCTAssertFalse(commonWords.exists, character)
            return
        }
        XCTAssertTrue(commonWords.waitForExistence(timeout: 5), character)
        XCTAssertEqual(commonWords.value as? String, "Collapsed", character)
        let row = app.descendants(matching: .any)["session-example-row-\(first.word)"]
        XCTAssertFalse(row.exists, character)
        commonWords.tap()
        XCTAssertEqual(commonWords.value as? String, "Expanded", character)
        XCTAssertTrue(row.waitForExistence(timeout: 5), character)
    }

    /// Opens the character's details from the answer, checks what they play and show, then closes them
    /// with a tap over a grade (or the sheet's close button at large text sizes), which reaches neither the
    /// grade nor the card.
    @MainActor
    private func assertCharacterDetailsCloseOverGrades(_ item: Item, count: String, app: XCUIApplication) throws {
        let character = item.text
        let key = try XCTUnwrap(item.standardPronunciations.first?.audioKey)
        let playback = app.descendants(matching: .any)["debug-audio-state"]
        let glyph = app.buttons["\(character), show details"]
        let grades = ["Again", "Hard", "Good", "Easy"]
        let selected = grades.filter { app.buttons[$0].isSelected }
        let plays = app.playCount
        let anchor = glyph.frame
        glyph.tap()
        let heading = app.descendants(matching: .any)["word-details-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertEqual(heading.label, character)
        _ = waitForAudio(key, element: playback)
        app.assertPlayCount(plays + 1)
        let panel = app.descendants(matching: .any)["word-details"]
        // Replay plays the same key once more.
        panel.buttons["Play word"].tap()
        app.assertPlayCount(plays + 2)
        _ = waitForAudio(key, element: playback)
        attach("flip-character-details", app: app)
        if panel.frame.intersects(anchor) {
            // Large text sizes use the sheet, which covers the card; its close button sits above the character.
            XCTAssertLessThan(panel.buttons["Close details"].frame.minY, anchor.minY)
            panel.buttons["Close details"].tap()
        } else {
            // The anchored panel leaves the card visible; a tap over a grade outside it only closes it.
            let grade = try XCTUnwrap(grades.map { app.buttons[$0].frame }
                .first { !panel.frame.contains(CGPoint(x: $0.midX, y: $0.midY)) })
            tap(CGPoint(x: grade.midX, y: grade.midY), in: app)
        }
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        app.assertPlayCount(plays + 2)
        XCTAssertTrue(glyph.exists)
        XCTAssertFalse(glyph.isSelected)
        XCTAssertEqual(app.staticTexts["session-progress"].label, count)
        XCTAssertTrue(app.buttons["Again"].isHittable)
        XCTAssertEqual(grades.filter { app.buttons[$0].isSelected }, selected)
    }

    @MainActor
    private func tap(_ point: CGPoint, in app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
    }

    private func assertSameFrame(_ frame: CGRect, _ expected: CGRect, _ message: String) {
        XCTAssertEqual(frame.minX, expected.minX, accuracy: 0.5, message)
        XCTAssertEqual(frame.minY, expected.minY, accuracy: 0.5, message)
        XCTAssertEqual(frame.width, expected.width, accuracy: 0.5, message)
        XCTAssertEqual(frame.height, expected.height, accuracy: 0.5, message)
    }

    @MainActor
    private func glyphFrames(of word: String, in ruby: XCUIElement) -> [CGRect] {
        let glyphs = ruby.staticTexts.matching(NSPredicate(format: "label IN %@", word.map(String.init)))
            .allElementsBoundByIndex
        XCTAssertEqual(glyphs.count, word.count, word)
        return glyphs.map(\.frame)
    }

    private func bundledContent() throws -> ContentStore {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "content", withExtension: "sqlite"))
        return try ContentStore(path: url.path)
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

    /// The accessibility tree as VoiceOver reads it: labels, values, traits and identifiers.
    @MainActor
    private func attachTree(_ name: String, app: XCUIApplication) {
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = name
        tree.lifetime = .keepAlways
        add(tree)
    }

    @MainActor
    private func attach(_ name: String, app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

extension XCUIApplication {
    /// How many play requests the app has received, from the DEBUG `debug-audio-count` state.
    var playCount: Int {
        Int(descendants(matching: .any)["debug-audio-count"].value as? String ?? "") ?? -1
    }

    /// Waits for exactly `expected` play requests, then checks that no further one follows.
    func assertPlayCount(_ expected: Int, file: StaticString = #filePath, line: UInt = #line) {
        let count = descendants(matching: .any)["debug-audio-count"]
        let reached = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "\(expected)"), object: count
        )
        XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: 5), .completed,
                       "Play count: \(count.value ?? "<none>")", file: file, line: line)
        let changed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@", "\(expected)"), object: count
        )
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 1.5), .timedOut,
                       "Play count: \(count.value ?? "<none>")", file: file, line: line)
    }
}
