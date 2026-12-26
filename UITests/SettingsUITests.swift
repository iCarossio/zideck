import HanziKit
import SQLite3
import XCTest

@MainActor
final class SettingsUITests: XCTestCase {
    func testDefaultsAndDailyLimitRefreshToday() throws {
        let app = launch()
        let newCharacters = app.staticTexts["today-characters-new"]
        let newWords = app.staticTexts["today-words-new"]
        waitForValue("10", in: newCharacters)
        waitForValue("20", in: newWords)
        openSettings(app)

        assertFirstSettingsViewport(in: app, languages: [.fr, .en])
        for identifier in Self.displayToggles {
            XCTAssertEqual(app.switches[identifier].value as? String, "1", identifier)
        }

        // Every control, top to bottom, offers at least a 44 by 44 pt target.
        let steppers = ["characters", "words"].flatMap { deck in
            ["Decrease", "Increase"].map { app.buttons["\($0) new \(deck) per day"] }
        }
        let switches = (Self.displayToggles + ["settings-daily-reminder"] + Self.variantToggles).map { app.switches[$0] }
        let rows = ["settings-display-languages", "settings-attributions"].map {
            app.descendants(matching: .any)[$0].firstMatch
        }
        let targets = steppers + switches.prefix(4) + [rows[0]] + switches.dropFirst(4)
            + [app.buttons["Export progress"], app.buttons["Import progress"], rows[1]]
        for target in targets {
            reveal(target, in: app)
            // Frames come back in fractional points, such as 43.99999999999997 for 44.
            XCTAssertGreaterThanOrEqual(target.frame.height.rounded(), 44, target.debugDescription)
            XCTAssertGreaterThanOrEqual(target.frame.width.rounded(), 44, target.debugDescription)
        }
        // A tap near the top of the 44 pt area, above the drawn switch, still flips it once.
        let typeAnswers = app.switches["settings-type-answers"]
        for expected in ["0", "1"] {
            reveal(typeAnswers, in: app, movingDown: false)
            typeAnswers.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
            waitForValue(expected, in: typeAnswers)
        }

        // Each daily limit stops at its own bounds, 0–50 characters and 0–100 words, without
        // changing the other one.
        let limits = [("characters", "settings-character-limit", 10, 50), ("words", "settings-word-limit", 20, 100)]
        for (deck, identifier, start, maximum) in limits {
            let decrease = app.buttons["Decrease new \(deck) per day"]
            let increase = app.buttons["Increase new \(deck) per day"]
            let limit = app.staticTexts[identifier]
            reveal(decrease, in: app, movingDown: false)
            for _ in 0..<start { decrease.tap() }
            waitForValue("0", in: limit)
            XCTAssertFalse(decrease.isEnabled, deck)
            for _ in 0..<maximum { increase.tap() }
            waitForValue(String(maximum), in: limit)
            XCTAssertFalse(increase.isEnabled, deck)
        }
        for _ in 0..<45 { app.buttons["Decrease new characters per day"].tap() }
        waitForValue("5", in: app.staticTexts["settings-character-limit"])
        waitForValue("100", in: app.staticTexts["settings-word-limit"])

        try walkLanguages(in: app)

        for identifier in Self.variantToggles {
            let toggle = app.switches[identifier]
            reveal(toggle, in: app)
            XCTAssertEqual(toggle.value as? String, "0", identifier)
        }

        // Examples stay hidden until their title is tapped; every control keeps a 44 pt target.
        let examples = Self.exampleRows
        for identifier in examples {
            let disclosure = app.buttons["\(identifier)-example"]
            reveal(disclosure, in: app, movingDown: identifier != examples[0])
            XCTAssertGreaterThanOrEqual(disclosure.frame.height.rounded(), 44, identifier)
            XCTAssertGreaterThanOrEqual(disclosure.frame.width.rounded(), 44, identifier)
            let text = app.staticTexts["\(identifier)-example-text"]
            XCTAssertFalse(text.exists, identifier)
            disclosure.tap()
            XCTAssertTrue(text.waitForExistence(timeout: 5), identifier)
            if identifier == "settings-variant-default" {
                XCTAssertEqual(text.label, "Plays automatically and when you tap a character.")
            }
            disclosure.tap()
            XCTAssertTrue(text.waitForNonExistence(timeout: 5), identifier)
        }
        let attributions = app.descendants(matching: .any)["settings-attributions"].firstMatch
        reveal(attributions, in: app)
        XCTAssertTrue(app.staticTexts["Cards offline"].exists)
        attributions.tap()
        assertAttributionLinks(in: app)
        app.navigationBars["Attributions"].buttons.firstMatch.tap()
        app.tabBars.firstMatch.buttons["Today"].tap()
        waitForValue("5", in: newCharacters)
        waitForValue("100", in: newWords)
    }

    /// Removes French down to the last language, whose Remove button is then disabled, and adds it
    /// back. VoiceOver reads each language with its place and its Move up and Move down actions.
    private func walkLanguages(in app: XCUIApplication) throws {
        let row = app.descendants(matching: .any)["settings-display-languages"].firstMatch
        reveal(row, in: app, movingDown: false)
        row.tap()
        let english = app.descendants(matching: .any)["settings-language-en"]
        let french = app.descendants(matching: .any)["settings-language-fr"]
        XCTAssertTrue(english.waitForExistence(timeout: 10))
        if #available(iOS 27, *) {
            let voiceOver = XCUIDevice.shared.voiceOverService
            addTeardownBlock { @MainActor in
                if voiceOver.isEnabled { _ = try? voiceOver.disable() }
            }
            try voiceOver.enable()
            var spoken: [String] = []
            for _ in 0..<16 {
                let utterance = try voiceOver.moveForward().utterance
                spoken.append(utterance)
                if utterance.hasPrefix("Add Spanish") { break }
            }
            try voiceOver.disable()
            let attachment = XCTAttachment(string: spoken.joined(separator: "\n"))
            attachment.name = "meaning-languages-voiceover"
            attachment.lifetime = .keepAlways
            add(attachment)
            let rows = spoken.drop { !$0.hasPrefix("French") }.prefix(4)
            XCTAssertEqual(Array(rows), ["French 1 of 2 Actions available", "Remove French Button",
                                         "English 2 of 2 Actions available", "Remove English Button"], spoken.description)
        }
        let removeFrench = app.buttons["Remove French"]
        let removeEnglish = app.buttons["Remove English"]
        for target in [removeFrench, removeEnglish, app.buttons["Add Spanish"]] {
            XCTAssertGreaterThanOrEqual(target.frame.height.rounded(), 44, target.debugDescription)
            XCTAssertGreaterThanOrEqual(target.frame.width.rounded(), 44, target.debugDescription)
        }
        removeFrench.tap()
        waitForValue("1 of 1", in: english)
        XCTAssertFalse(french.exists)
        XCTAssertFalse(removeEnglish.isEnabled)
        app.buttons["Add French"].tap()
        waitForValue("2 of 2", in: french)
        XCTAssertTrue(removeEnglish.isEnabled)
        app.navigationBars["Meaning languages"].buttons.firstMatch.tap()
        assertLanguagesRow([.en, .fr], in: app)
    }

    /// Opens each link of one source, as listed in `Content/sources/makemeahanzi.json`, and reads the
    /// address Safari shows. Every link offers a 44 by 44 pt target.
    private func assertAttributionLinks(in app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["audio-cmn"].waitForExistence(timeout: 10))
        let source = app.cells.containing(.staticText, identifier: "Make Me a Hanzi").firstMatch
        let links = [
            ("Source", "github.com/skishore/makemeahanzi"),
            ("Licence", "gnu.org/licenses/lgpl-3.0.html"),
            ("Extraction script", "github.com/iCarossio/zideck/blob/main/tools/hanzi_tools/parts.py"),
        ]
        // Measure before opening Safari: returning to the app animates its window for a moment.
        for (title, _) in links {
            let link = source.links[title]
            reveal(link, in: app)
            XCTAssertGreaterThanOrEqual(link.frame.height.rounded(), 44, link.debugDescription)
            XCTAssertGreaterThanOrEqual(link.frame.width.rounded(), 44, link.debugDescription)
        }
        for (title, address) in links {
            let link = source.links[title]
            reveal(link, in: app)
            assertLinkOpens(link, title: title, expectedAddress: address, exact: false, in: app)
        }
    }

    func testAboutShowsFreeForeverLinksAndVersion() {
        let app = launch()
        openSettings(app)

        let paragraph = app.staticTexts["settings-about-free"]
        let privacy = app.links["settings-privacy-policy"]
        let support = app.links["settings-support"]
        let version = app.descendants(matching: .any)["settings-version"].firstMatch
        let attributions = app.descendants(matching: .any)["settings-attributions"].firstMatch

        reveal(paragraph, in: app)
        XCTAssertEqual(paragraph.label, "Free forever. No ads, no tracking, no account, no in-app purchases.")

        let links: [(element: XCUIElement, title: String, url: String)] = [
            (privacy, "Privacy Policy", "https://icarossio.github.io/zideck/privacy/"),
            (support, "Support", "https://icarossio.github.io/zideck/support/"),
        ]
        for (element, title, _) in links {
            reveal(element, in: app)
            XCTAssertEqual(element.label, title, element.debugDescription)
            XCTAssertGreaterThanOrEqual(element.frame.height.rounded(), 44, element.debugDescription)
            XCTAssertGreaterThanOrEqual(element.frame.width.rounded(), 44, element.debugDescription)
        }

        reveal(version, in: app)
        let versionShown = NSPredicate(
            format: "value == '1.0.1' OR value BEGINSWITH '1.0.1 (' OR label CONTAINS '1.0.1 (' OR label ENDSWITH ' 1.0.1'"
        )
        // This text never changes, so check it once. On a busy Mac each lookup takes seconds and a timed wait fails.
        XCTAssertTrue(versionShown.evaluate(with: version), version.debugDescription)

        XCTAssertLessThan(paragraph.frame.minY, privacy.frame.minY)
        XCTAssertLessThan(privacy.frame.minY, support.frame.minY)
        XCTAssertLessThan(support.frame.minY, version.frame.minY)
        attach("about-section", app)

        reveal(attributions, in: app)
        XCTAssertTrue(attributions.isHittable)

        for (element, title, url) in links {
            reveal(element, in: app, movingDown: false)
            assertLinkOpens(element, title: title, expectedAddress: url, exact: true, in: app)
        }
    }

    private func assertLinkOpens(
        _ link: XCUIElement, title: String, expectedAddress: String, exact: Bool, in app: XCUIApplication
    ) {
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        link.tap()
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15), title)
        // The address bar shows the host; editing it shows the whole address.
        let bar = safari.textFields["TabBarItemTitle"]
        XCTAssertTrue(bar.waitForExistence(timeout: 15), safari.debugDescription)
        let host = URL(string: expectedAddress)?.host ?? String(expectedAddress.prefix { $0 != "/" })
        let shown = NSPredicate(format: "value CONTAINS %@", host)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: shown, object: bar)], timeout: 15),
                       .completed, bar.debugDescription)
        bar.tap()
        let predicate = exact
            ? NSPredicate(format: "value == %@", expectedAddress)
            : NSPredicate(format: "value CONTAINS %@", expectedAddress)
        let field = safari.textFields.matching(predicate).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), safari.debugDescription)
        safari.terminate()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    }

    func testExportProgressProducesJSONFile() throws {
        let app = launch()
        openSettings(app)
        // The current state differs from the backup below: Erhua on, a limit of 10, no reviews or flags.
        let erhua = app.switches["settings-variant-erhua"]
        reveal(erhua, in: app)
        erhua.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        waitForValue("1", in: erhua)
        let export = app.buttons["Export progress"]
        reveal(export, in: app)
        export.tap()
        _ = saveExport(in: app)

        // A backup exported by the pre-rename build, under the name that build suggested:
        // a limit of 7, no variants, one review, one flag and three characters due.
        let folder = try placeLocalFixture("Hanzi Progress.json")
        chooseBackup("Hanzi Progress", in: app, folder: folder).buttons["Cancel"].tap()
        assertProgress(limit: "10", erhua: "1", reviews: "0", flags: "0", in: app)

        restoreExport("Hanzi Progress", in: app, folder: folder)
        assertProgress(limit: "7", erhua: "0", reviews: "1", flags: "1", in: app)
        app.tabBars.firstMatch.buttons["Today"].tap()
        waitForValue("3", in: app.staticTexts["today-characters-due"])
    }

    private func assertProgress(limit: String, erhua: String, reviews: String, flags: String, in app: XCUIApplication) {
        let counts = [("settings-review-count", reviews), ("settings-flag-count", flags)]
        for (identifier, value) in counts {
            let row = app.descendants(matching: .any)[identifier].firstMatch
            reveal(row, in: app)
            let shown = NSPredicate(format: "value == %@ OR label ENDSWITH %@", value, " \(value)")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: shown, object: row)], timeout: 10),
                           .completed, row.debugDescription)
        }
        let variant = app.switches["settings-variant-erhua"]
        reveal(variant, in: app, movingDown: false)
        waitForValue(erhua, in: variant)
        let characters = app.staticTexts["settings-character-limit"]
        reveal(characters, in: app, movingDown: false)
        waitForValue(limit, in: characters)
    }

    func testReplaceProgressRestoresReviewsFlagsAndSettings() async throws {
        let bundle = Bundle(for: SettingsUITests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "content", withExtension: "sqlite"))
        let content = try ContentStore(path: url.path)
        let row = try XCTUnwrap(content.characters(range: 1...1).first)
        let item = row.id
        let clock = TestClock(now: Date(timeIntervalSinceReferenceDate: 700_000_000))
        let store = try ProgressStore(clock: clock)
        let settings = UserSettings(newCharactersPerDay: 5, displayLangs: [.es, .en], enabledVarieties: [.erhua])
        let state = CardState(item: item, status: .learning, due: clock.now, lastReview: clock.now, reps: 1)
        let log = ReviewLog(
            reviewedAt: clock.now, rating: .good, pinyinInput: row.primaryPinyinMarks,
            meaningInput: try XCTUnwrap(row.primaryGloss[.en]),
            pinyinVerdict: .correct, meaningVerdict: .correct, overridden: true,
            elapsedMS: 500, stateBefore: nil, stateAfter: state
        )
        try await store.save(settings: settings)
        try await store.save(state: state, log: log)
        try await store.flag(item, reason: "Meaning")
        let backup = try await store.exportJSON()

        let otherItem = try XCTUnwrap(content.characters(range: 2...2).first?.id)
        try await store.save(state: CardState(item: otherItem, status: .learning, due: clock.now, reps: 1))
        try await store.flag(otherItem, reason: "Reading")
        try await store.save(settings: UserSettings())

        let before = try await store.exportJSON()
        var invalidBackup = try XCTUnwrap(JSONSerialization.jsonObject(with: backup) as? [String: Any])
        let flags = try XCTUnwrap(invalidBackup["flags"] as? [[String: Any]])
        invalidBackup["flags"] = flags + flags
        let duplicateFlags = try JSONSerialization.data(withJSONObject: invalidBackup)
        do {
            try await store.replaceProgress(with: duplicateFlags)
            XCTFail("Expected duplicate flag IDs to roll back replacement")
        } catch {
            let after = try await store.exportJSON()
            XCTAssertEqual(after, before)
        }

        let restored = try await store.replaceProgress(with: backup)
        XCTAssertEqual(restored, settings)
        let counts = try await store.backupCounts()
        XCTAssertEqual(counts.reviews, 1)
        XCTAssertEqual(counts.flags, 1)
        let activity = try await store.activityCounts()
        XCTAssertEqual(activity.overrides, 1)
        XCTAssertEqual(activity.introduced, 1)

        try await store.replaceProgress(with: backup)
        let reexport = try await store.exportJSON()
        XCTAssertEqual(reexport, backup)
    }

    func testCaptureSettingsAndAttributions() throws {
        try requireCaptureConfiguration()
        let app = launch()
        openSettings(app)
        XCTAssertTrue(app.switches["settings-type-answers"].waitForExistence(timeout: 10))
        attach("settings-1", app)

        let attributions = app.descendants(matching: .any)["settings-attributions"].firstMatch
        captureScroll(to: attributions, section: "settings", firstPage: 2, in: app)
        attributions.tap()
        XCTAssertTrue(app.staticTexts["audio-cmn"].waitForExistence(timeout: 10))
        attach("attributions-1", app)
        let credit = NSPredicate(format: "label BEGINSWITH 'Robyn Speer (2022), wordfreq'")
        captureScroll(to: app.staticTexts.containing(credit).firstMatch, section: "attributions", firstPage: 2, in: app)
        app.navigationBars["Attributions"].buttons.firstMatch.tap()

        let export = app.buttons["Export progress"]
        reveal(export, in: app, movingDown: false)
        export.tap()
        XCTAssertTrue(app.buttons["Share backup"].waitForExistence(timeout: 10))
        attach("export", app)
        let backup = saveExport(in: app, capture: true)
        restoreExport(backup, in: app, capture: true)

        let languages = app.descendants(matching: .any)["settings-display-languages"].firstMatch
        reveal(languages, in: app, movingDown: false)
        languages.tap()
        XCTAssertTrue(app.buttons["Add Spanish"].waitForExistence(timeout: 10))
        attach("card-languages", app)
    }

    /// K3, K4, K6: the new switches start on and persist, and dragging English above French reorders the
    /// meanings on the card back and in the list details, across a relaunch.
    func testLanguageOrderAndSwitchesPersistAcrossRelaunch() throws {
        let bundle = Bundle(for: SettingsUITests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "content", withExtension: "sqlite"))
        let item = try XCTUnwrap(ContentStore(path: url.path).characters(range: 1...1).first)
        let meanings = try [Lang.en, .fr].map { language in
            try XCTUnwrap(item.primaryGloss[language])
        }
        XCTAssertNotEqual(meanings[0], meanings[1])

        let app = launch(["-uiTestingPersistent", "-resetStore"])
        openSettings(app)
        XCTAssertTrue(app.switches["settings-type-answers"].waitForExistence(timeout: 10))
        attach("settings", app)

        // The order changes only on the languages screen; the main screen shows it in the row's value.
        let manageLanguages = app.descendants(matching: .any)["settings-display-languages"].firstMatch
        reveal(manageLanguages, in: app)
        manageLanguages.tap()
        app.buttons["Add Spanish"].tap()
        let english = app.descendants(matching: .any)["settings-language-en"]
        let french = app.descendants(matching: .any)["settings-language-fr"]
        XCTAssertEqual(french.value as? String, "1 of 3")
        english.press(
            forDuration: 1, thenDragTo: french, withVelocity: .slow, thenHoldForDuration: 0.5
        )
        waitForValue("1 of 3", in: english)
        waitForValue("2 of 3", in: french)
        attach("meaning-languages", app)
        app.navigationBars["Meaning languages"].buttons.firstMatch.tap()
        app.collectionViews.firstMatch.swipeDown()
        assertFirstSettingsViewport(in: app, languages: [.en, .fr, .es])

        revealStudyCard(item.text, in: app)
        assertMeaningOrder(meanings, in: app)
        attach("card-back-english-first", app)
        app.buttons["Close session"].tap()

        openDetail(item.text, in: app)
        assertMeaningOrder(meanings, in: app)
        app.buttons["Close details"].tap()

        openSettings(app)
        for identifier in Self.displayToggles {
            let toggle = app.switches[identifier]
            reveal(toggle, in: app, movingDown: false)
            XCTAssertEqual(toggle.value as? String, "1", identifier)
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            waitForValue("0", in: toggle)
        }
        for identifier in Self.variantToggles {
            let toggle = app.switches[identifier]
            reveal(toggle, in: app)
            XCTAssertEqual(toggle.value as? String, "0", identifier)
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            waitForValue("1", in: toggle)
        }
        app.terminate()

        let reopened = launch(["-uiTestingPersistent"])
        openSettings(reopened)
        for identifier in Self.displayToggles {
            let toggle = reopened.switches[identifier]
            reveal(toggle, in: reopened)
            XCTAssertEqual(toggle.value as? String, "0", identifier)
        }
        for identifier in Self.variantToggles {
            let toggle = reopened.switches[identifier]
            reveal(toggle, in: reopened)
            XCTAssertEqual(toggle.value as? String, "1", identifier)
        }
        let reopenedLanguages = reopened.descendants(matching: .any)["settings-display-languages"].firstMatch
        reveal(reopenedLanguages, in: reopened, movingDown: false)
        assertLanguagesRow([.en, .fr, .es], in: reopened)

        let typeAnswers = reopened.switches["settings-type-answers"]
        reveal(typeAnswers, in: reopened, movingDown: false)
        typeAnswers.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        waitForValue("1", in: typeAnswers)
        revealStudyCard(item.text, in: reopened)
        assertMeaningOrder(meanings, in: reopened)
        reopened.buttons["Close session"].tap()
        openDetail(item.text, in: reopened)
        assertMeaningOrder(meanings, in: reopened)
        // R2-17: the details popover follows the saved order too.
        reopened.buttons["\(item.text), show details"].tap()
        let popover = reopened.descendants(matching: .any)["word-details"]
        XCTAssertTrue(popover.waitForExistence(timeout: 10))
        assertMeaningOrder(meanings, in: popover)
    }

    private static let displayToggles = [
        "settings-type-answers", "settings-show-pinyin", "settings-group-words", "settings-tone-colours"
    ]

    private static let variantToggles = [Variety.erhua, .fullTone, .taiwan, .southern]
        .map { "settings-variant-\($0.rawValue)" }

    private static let exampleRows = ["settings-type-answers", "settings-group-words", "settings-tone-colours",
                                      "settings-variant-default"] + variantToggles

    /// The display switches and the Languages row fit the first screen. The main screen has no study
    /// button and no draggable language rows: the order is set on the languages screen only.
    private func assertFirstSettingsViewport(in app: XCUIApplication, languages: [Lang]) {
        let rows = Self.displayToggles.map { app.switches[$0] }
            + [app.descendants(matching: .any)["settings-display-languages"].firstMatch]
        XCTAssertTrue(rows[0].waitForExistence(timeout: 10))
        let top = app.navigationBars["Settings"].frame.maxY
        let bottom = app.tabBars.firstMatch.frame.minY
        for row in rows {
            XCTAssertTrue(row.exists, row.debugDescription)
            XCTAssertGreaterThanOrEqual(row.frame.minY, top, row.debugDescription)
            XCTAssertLessThanOrEqual(row.frame.maxY, bottom, row.debugDescription)
        }
        assertLanguagesRow(languages, in: app)
        XCTAssertFalse(app.buttons["Study characters"].exists)
        for language in Lang.allCases {
            XCTAssertFalse(app.descendants(matching: .any)["settings-language-\(language.rawValue)"].exists, language.rawValue)
        }
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Drag to reorder'")).firstMatch.exists)
    }

    private func assertLanguagesRow(_ languages: [Lang], in app: XCUIApplication) {
        let names = languages.map { language in
            switch language {
            case .fr: "French"
            case .en: "English"
            case .es: "Spanish"
            }
        }.joined(separator: ", ")
        let row = app.descendants(matching: .any)["settings-display-languages"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let value = NSPredicate(format: "label CONTAINS %@ OR value == %@", names, names)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: value, object: row)], timeout: 10),
                       .completed, row.debugDescription)
    }

    private func revealStudyCard(_ character: String, in app: XCUIApplication) {
        app.tabBars.firstMatch.buttons["Today"].tap()
        app.buttons["today-start-characters"].tap()
        let gotIt = app.buttons["Got it"]
        let prompt = app.buttons["session-prompt"]
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@ OR identifier == %@", "Got it", "session-prompt"))
            .firstMatch.waitForExistence(timeout: 10))
        while gotIt.exists { gotIt.tap() }
        XCTAssertEqual(prompt.label, character)
        app.buttons["session-skip"].tap()
    }

    private func openDetail(_ character: String, in app: XCUIApplication) {
        app.tabBars.firstMatch.buttons["Characters"].tap()
        let cell = app.buttons["character-\(character)"]
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.tap()
    }

    private func assertMeaningOrder(_ meanings: [String], in app: XCUIElement) {
        let texts = meanings.map { app.staticTexts[$0].firstMatch }
        for text in texts {
            XCTAssertTrue(text.waitForExistence(timeout: 10), app.debugDescription)
        }
        XCTAssertLessThan(texts[0].frame.minY, texts[1].frame.minY)
    }

    /// Captures Settings top to bottom with every example closed, then with every example open.
    func testCaptureSettingsLayout() throws {
        try requireCaptureConfiguration()
        let app = launch()
        openSettings(app)
        XCTAssertTrue(app.switches["settings-type-answers"].waitForExistence(timeout: 10))
        attach("layout-closed-1", app)
        let attributions = app.descendants(matching: .any)["settings-attributions"].firstMatch
        captureScroll(to: attributions, section: "layout-closed", firstPage: 2, in: app)

        for identifier in Self.exampleRows {
            let disclosure = app.buttons["\(identifier)-example"]
            reveal(disclosure, in: app, movingDown: identifier != Self.exampleRows[0])
            disclosure.tap()
            XCTAssertTrue(app.staticTexts["\(identifier)-example-text"].waitForExistence(timeout: 5), identifier)
        }
        reveal(app.buttons["\(Self.exampleRows[0])-example"], in: app, movingDown: false)
        app.collectionViews.firstMatch.swipeDown()
        attach("layout-open-1", app)
        captureScroll(to: attributions, section: "layout-open", firstPage: 2, in: app)

        attributions.tap()
        XCTAssertTrue(app.staticTexts["audio-cmn"].waitForExistence(timeout: 10))
        attach("layout-attributions", app)
        app.navigationBars["Attributions"].buttons.firstMatch.tap()
        let languages = app.descendants(matching: .any)["settings-display-languages"].firstMatch
        reveal(languages, in: app, movingDown: false)
        languages.tap()
        XCTAssertTrue(app.buttons["Add Spanish"].waitForExistence(timeout: 10))
        attach("layout-languages", app)
    }

    func testCaptureCharacterPartsAttributions() throws {
        try requireCaptureConfiguration()
        let app = launch()
        openSettings(app)
        let attributions = app.descendants(matching: .any)["settings-attributions"].firstMatch
        let tabBar = app.tabBars.firstMatch
        for _ in 0..<12 {
            if attributions.exists, attributions.frame.minY < tabBar.frame.minY { break }
            scroll(in: app)
        }
        XCTAssertTrue(attributions.isHittable)
        // The tab bar can cover the lower part of the last Settings row.
        let frame = attributions.frame
        let visibleHeight = min(frame.maxY, tabBar.frame.minY) - frame.minY
        XCTAssertGreaterThan(visibleHeight, 0)
        attributions.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.width / 2, dy: visibleHeight / 2))
            .tap()
        XCTAssertTrue(app.staticTexts["audio-cmn"].waitForExistence(timeout: 10))

        let sources = [
            ("CJKVI IDS (CHISE IDS)", "GPL-2.0 (CHISE IDS terms)"),
            ("Make Me a Hanzi", "LGPL-3.0-or-later"),
        ]
        let details = sources.flatMap { name, licence in
            let row = app.cells.containing(.staticText, identifier: name).firstMatch
            return [row.staticTexts[name], row.staticTexts[licence]]
                + ["Source", "Licence", "Extraction script"].map { row.descendants(matching: .any)[$0].firstMatch }
        }
        let list = app.collectionViews.firstMatch
        let navigationBar = app.navigationBars.firstMatch
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.63))
        let end = list.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.53))
        for _ in 0..<18 {
            let top = navigationBar.frame.maxY
            let bottom = tabBar.frame.minY - 8
            if details.allSatisfy({ $0.exists && $0.frame.minY >= top && $0.frame.maxY <= bottom }) {
                attach("attributions-parts-sources", app)
                return
            }
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTFail("Could not show the character parts sources and their links. \(app.debugDescription)")
    }

    func testCaptureImportConfirmation() throws {
        try requireCaptureConfiguration()
        let app = launch()
        openSettings(app)
        let export = app.buttons["Export progress"]
        reveal(export, in: app)
        export.tap()
        XCTAssertTrue(app.buttons["Share backup"].waitForExistence(timeout: 10))
        attach("export", app)
        let backup = saveExport(in: app)

        let decrement = app.buttons["Decrease new characters per day"]
        reveal(decrement, in: app, movingDown: false)
        decrement.tap()
        waitForValue("9", in: app.staticTexts["settings-character-limit"])

        restoreExport(backup, in: app, capture: true)
        app.tabBars.firstMatch.buttons["Today"].tap()
        waitForValue("10", in: app.staticTexts["today-characters-new"])
    }

    func testCaptureImportError() throws {
        try requireCaptureConfiguration()
        let app = launch()
        openSettings(app)
        let export = app.buttons["Export progress"]
        reveal(export, in: app)
        export.tap()
        let name = saveExport(in: app)
        let confirmation = chooseBackup(name, in: app)

        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.activate()
        waitForBackground(app)
        let browse = files.tabBars.buttons["Browse"]
        if !browse.isSelected { browse.tap() }
        _ = findBackup(name, in: files)
        files.buttons["OverflowBarButtonItem"].tap()
        let select = files.buttons["Select"].firstMatch
        XCTAssertTrue(select.waitForExistence(timeout: 10), files.debugDescription)
        select.tap()
        let backup = findBackup(name, in: files)
        backup.tap()
        let delete = files.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 10), files.debugDescription)
        delete.tap()
        let confirmDelete = files.alerts.buttons["Delete"].firstMatch
        if confirmDelete.exists { confirmDelete.tap() }
        XCTAssertTrue(backup.waitForNonExistence(timeout: 10), files.debugDescription)

        app.activate()
        waitForBackground(files)
        confirmation.buttons["Replace progress"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 10), app.debugDescription)
        let failure = app.alerts["Couldn’t import progress"]
        XCTAssertTrue(failure.waitForExistence(timeout: 10), app.debugDescription)
        attach("import-error", app)
        auditAccessibility("import-error", app)
        failure.buttons["OK"].tap()
        assertProgress(limit: "10", erhua: "0", reviews: "0", flags: "0", in: app)

        // After the error, a valid backup still imports: export at 10, lower the limit, restore.
        reveal(export, in: app)
        export.tap()
        let valid = saveExport(in: app)
        let decrement = app.buttons["Decrease new characters per day"]
        reveal(decrement, in: app, movingDown: false)
        decrement.tap()
        waitForValue("9", in: app.staticTexts["settings-character-limit"])
        restoreExport(valid, in: app)
        attach("import-after-error", app)
        assertProgress(limit: "10", erhua: "0", reviews: "0", flags: "0", in: app)
        app.tabBars.firstMatch.buttons["Today"].tap()
        waitForValue("10", in: app.staticTexts["today-characters-new"])
    }

    /// Turning the reminder on asks iOS once. Allowed, the 44 pt time picker appears and a new time
    /// survives a relaunch; denied, the iOS guidance shows instead. Which one depends on the
    /// simulator's earlier answer for the app.
    func testReminderShowsTimePickerOrDenialGuidance() {
        var app = launch()
        openSettings(app)
        let toggle = app.switches["settings-daily-reminder"]
        reveal(toggle, in: app)
        let flip = toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        if toggle.value as? String == "1" { flip.tap() }
        flip.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }

        let picker = app.descendants(matching: .any)["settings-reminder-time"].firstMatch
        let guidance = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'To allow reminders'")).firstMatch
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in picker.exists || guidance.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 10), .completed, app.debugDescription)
        if picker.exists {
            XCTAssertFalse(guidance.exists)
            reveal(picker, in: app)
            let time = picker.buttons["Time Picker"]
            XCTAssertGreaterThanOrEqual(time.frame.height.rounded(), 44, time.debugDescription)
            XCTAssertGreaterThanOrEqual(time.frame.width.rounded(), 44, time.debugDescription)
            attach("reminder-time", app)
            // The number on the app icon is on by default and can be turned off by itself.
            let badge = app.switches["settings-icon-badge"]
            reveal(badge, in: app)
            let badgeFlip = badge.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
            if badge.value as? String == "0" { badgeFlip.tap() }
            waitForValue("1", in: badge)
            XCTAssertGreaterThanOrEqual(badge.frame.height.rounded(), 44, badge.debugDescription)
            attach("icon-badge-on", app)
            waitForIconBadge(true)
            app.activate()
            // Clearing removes the number once. Opening the app again does not bring it back.
            let clear = app.buttons["settings-clear-notifications"]
            reveal(clear, in: app)
            XCTAssertGreaterThanOrEqual(clear.frame.height.rounded(), 44, clear.debugDescription)
            clear.tap()
            XCTAssertTrue(app.staticTexts["Cleared until your next reminder."].waitForExistence(timeout: 5))
            XCTAssertFalse(clear.isEnabled)
            attach("notifications-cleared", app)
            waitForIconBadge(false)
            app.terminate()
            app = launch()
            openSettings(app)
            reveal(clear, in: app)
            XCTAssertFalse(clear.isEnabled)
            waitForIconBadge(false)
            app.activate()
            // Turning the number off and on again brings it back.
            reveal(badge, in: app)
            badgeFlip.tap()
            waitForValue("0", in: badge)
            badgeFlip.tap()
            waitForValue("1", in: badge)
            XCTAssertTrue(clear.isEnabled)
            waitForIconBadge(true)
            app.activate()
            badgeFlip.tap()
            waitForValue("0", in: badge)
            attach("icon-badge-off", app)
            waitForIconBadge(false)
            app.activate()
            reveal(picker, in: app, movingDown: false)
            // Move the hour by one, close the wheels and check the new time after a relaunch.
            let before = time.value as? String ?? ""
            time.tap()
            let hour = app.pickerWheels.firstMatch
            XCTAssertTrue(hour.waitForExistence(timeout: 10), app.debugDescription)
            let target = (hour.value as? String)?.hasPrefix("7 ") == true ? "8" : "7"
            hour.adjust(toPickerWheelValue: target)
            // Close the wheels outside every row, so the tap cannot reach a control underneath.
            let dismiss = app.otherElements["PopoverDismissRegion"]
            if dismiss.exists { dismiss.tap() } else { app.navigationBars.firstMatch.tap() }
            XCTAssertTrue(hour.waitForNonExistence(timeout: 10), app.debugDescription)
            let after = time.value as? String ?? ""
            XCTAssertTrue(after.hasPrefix("\(target):"), after)
            XCTAssertNotEqual(after, before)
            app.terminate()
            app = launch()
            openSettings(app)
            let reopened = app.descendants(matching: .any)["settings-reminder-time"].firstMatch.buttons["Time Picker"]
            reveal(reopened, in: app)
            waitForValue(after, in: reopened)
            let savedBadge = app.switches["settings-icon-badge"]
            reveal(savedBadge, in: app)
            waitForValue("0", in: savedBadge)
            savedBadge.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            waitForValue("1", in: savedBadge)
        } else {
            XCTAssertEqual(guidance.label, "To allow reminders, open iOS Settings, then go to Apps, Zideck, Notifications.")
        }
        let reminder = app.switches["settings-daily-reminder"]
        reveal(reminder, in: app, movingDown: false)
        reminder.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        waitForValue("0", in: reminder)
        XCTAssertTrue(app.descendants(matching: .any)["settings-reminder-time"].firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertFalse(guidance.exists)
    }

    /// Goes to the Home Screen, where an icon with a badge has the count as its value.
    private func waitForIconBadge(_ shown: Bool) {
        XCUIDevice.shared.press(.home)
        let icon = XCUIApplication(bundleIdentifier: "com.apple.springboard").icons["Zideck"].firstMatch
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            icon.exists && (icon.value as? String ?? "").isEmpty != shown
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 15), .completed, icon.debugDescription)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = shown ? "home-badge-on" : "home-badge-off"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    /// The reviews and flags counts offer a retry when they cannot be read. The test hides the flag
    /// table of the app's test database while the app is closed, then restores it before Retry.
    func testProgressCountsRetryAfterLoadFailure() throws {
        let app = launch(["-uiTestingPersistent", "-resetStore"])
        openSettings(app)
        let reviews = app.descendants(matching: .any)["settings-review-count"].firstMatch
        reveal(reviews, in: app)
        app.terminate()

        let database = try appTestDatabase()
        try execute("ALTER TABLE flag RENAME TO flag_hidden", in: database)
        addTeardownBlock { try? self.execute("ALTER TABLE flag_hidden RENAME TO flag", in: database) }
        let reopened = launch(["-uiTestingPersistent"])
        openSettings(reopened)
        let retry = reopened.buttons["Retry progress counts"]
        reveal(retry, in: reopened)
        XCTAssertFalse(reopened.descendants(matching: .any)["settings-review-count"].exists)
        let size = retry.frame.size
        XCTAssertGreaterThanOrEqual(size.width.rounded(), 44, retry.debugDescription)
        XCTAssertGreaterThanOrEqual(size.height.rounded(), 44, retry.debugDescription)
        let measured = XCTAttachment(string: "Retry progress counts: \(Int(size.width.rounded())) x \(Int(size.height.rounded())) pt")
        measured.name = "retry-hit-area"
        measured.lifetime = .keepAlways
        add(measured)
        attach("progress-counts-retry", reopened)

        try execute("ALTER TABLE flag_hidden RENAME TO flag", in: database)
        retry.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 10))
        reveal(reopened.descendants(matching: .any)["settings-flag-count"].firstMatch, in: reopened)
        attach("progress-counts-recovered", reopened)
        assertProgress(limit: "10", erhua: "0", reviews: "0", flags: "0", in: reopened)
    }

    /// The persistent UI test database inside the app's data container. On the simulator, the
    /// runner's container sits beside the app's.
    private func appTestDatabase() throws -> String {
        let containers = URL(fileURLWithPath: NSHomeDirectory()).deletingLastPathComponent()
        let directories = try FileManager.default.contentsOfDirectory(at: containers, includingPropertiesForKeys: nil)
        let app = try XCTUnwrap(directories.first { directory in
            let metadata = directory.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
            guard let data = try? Data(contentsOf: metadata),
                  let properties = try? PropertyListSerialization.propertyList(from: data, format: nil)
                    as? [String: Any] else { return false }
            return properties["MCMMetadataIdentifier"] as? String == "tech.escape.hanzi"
        }, "app data container")
        let path = app.appendingPathComponent("Library/Application Support/Hanzi/UITesting/progress.sqlite").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), path)
        return path
    }

    private nonisolated func execute(_ sql: String, in path: String) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open(path, &database) == SQLITE_OK,
              sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "SQLite", code: 1, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))])
        }
    }

    /// Captures the Reminders footer shown after notifications are denied. Only a simulator where
    /// the app has never asked for notifications shows the permission alert, so others skip.
    func testCaptureReminderDenied() throws {
        try requireCaptureConfiguration()
        let app = launch()
        openSettings(app)
        let toggle = app.switches["settings-daily-reminder"]
        reveal(toggle, in: app)
        let flip = toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        if toggle.value as? String == "1" { flip.tap() }
        flip.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deny = springboard.alerts.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Don'")).firstMatch
        if deny.waitForExistence(timeout: 10) { deny.tap() }
        let footer = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'To allow reminders'")).firstMatch
        try XCTSkipUnless(footer.waitForExistence(timeout: 10), "Notifications are not denied for the app.")
        reveal(footer, in: app)
        XCTAssertEqual(footer.label, "To allow reminders, open iOS Settings, then go to Apps, Zideck, Notifications.")
        attach("reminder-denied", app)
        auditAccessibility("reminder-denied", app)
        reveal(toggle, in: app, movingDown: false)
        flip.tap()
        waitForValue("0", in: toggle)
    }

    private func waitForBackground(_ app: XCUIApplication) {
        let backgrounded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.state != .runningForeground
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [backgrounded], timeout: 10), .completed)
    }

    private func saveExport(in app: XCUIApplication, capture: Bool = false) -> String {
        let share = app.buttons["Share backup"]
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        share.tap()
        let file = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Zideck Progress.json")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10), app.debugDescription)
        if capture { attach("share", app) }
        let saveToFiles = app.cells.matching(NSPredicate(format: "label == %@", "Save to Files")).firstMatch
        XCTAssertTrue(saveToFiles.waitForExistence(timeout: 10))
        saveToFiles.tap()
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        let name = "Hanzi " + UUID().uuidString.prefix(6)
        let filename = app.textFields["DOCPicker.filenameTextField"]
        XCTAssertTrue(filename.waitForExistence(timeout: 10))
        filename.tap()
        filename.typeKey("a", modifierFlags: .command)
        filename.typeText(name)
        for _ in 1..<3 {
            guard filename.value as? String != name else { break }
            filename.typeKey("a", modifierFlags: .command)
            filename.typeText(XCUIKeyboardKey.delete.rawValue)
            filename.typeText(name)
        }
        XCTAssertEqual(filename.value as? String, name)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 10), app.debugDescription)
        app.buttons["Done"].tap()
        return name
    }

    private func restoreExport(_ name: String, in app: XCUIApplication, folder: String? = nil, capture: Bool = false) {
        let confirm = chooseBackup(name, in: app, folder: folder, capture: capture)
        if capture { attach("import-confirmation", app) }
        confirm.buttons["Replace progress"].tap()

        let restored = app.alerts["Progress restored"]
        XCTAssertTrue(restored.waitForExistence(timeout: 10), app.debugDescription)
        if capture { attach("import-restored", app) }
        restored.buttons["OK"].tap()
    }

    private func chooseBackup(
        _ name: String, in app: XCUIApplication, folder: String? = nil, capture: Bool = false
    ) -> XCUIElement {
        let importer = app.buttons["Import progress"]
        reveal(importer, in: app)
        importer.tap()
        let browse = app.buttons["Browse"].firstMatch
        XCTAssertTrue(browse.waitForExistence(timeout: 10))
        browse.tap()
        // The picker reopens in the folder it last showed, so open the folder only when the file is not listed.
        let listed = app.collectionViews["File View"].firstMatch.cells
            .matching(NSPredicate(format: "label BEGINSWITH[c] %@", name)).firstMatch
        if let folder, !listed.waitForExistence(timeout: 3) {
            let cell = findBackup(folder, in: app)
            cell.tap()
            XCTAssertTrue(cell.waitForNonExistence(timeout: 10), app.debugDescription)
        }
        let backup = findBackup(name, in: app)
        if capture { attach("import", app) }
        backup.tap()
        if !backup.waitForNonExistence(timeout: 3), onScreen(backup, in: app) {
            backup.press(forDuration: 0.1)
        }
        let confirm = app.alerts["Replace progress?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), app.debugDescription)
        return confirm
    }

    private func findBackup(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let files = app.collectionViews["File View"].firstMatch
        let backup = files.cells.matching(NSPredicate(format: "label BEGINSWITH[c] %@", name)).firstMatch
        // The picker can open on its locations list, where there is no file view yet.
        if !files.waitForExistence(timeout: 5) || !onScreen(backup, in: app) {
            let local = app.cells.matching(NSPredicate(format: "label == %@", "On My iPhone")).firstMatch
            if local.waitForExistence(timeout: 3), onScreen(local, in: app) { local.tap() }
        }
        XCTAssertTrue(files.waitForExistence(timeout: 10), app.debugDescription)
        let navigation = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        let tabs = app.tabBars["DOC.browsingModeTabBar"]
        let lower = files.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        let upper = files.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        for _ in 0..<12 {
            if onScreen(backup, in: app) {
                let center = backup.frame.midY
                if center < navigation.frame.maxY + 8 {
                    upper.press(forDuration: 0.05, thenDragTo: lower)
                    continue
                }
                if !tabs.exists || center < tabs.frame.minY - 8 { return backup }
            }
            lower.press(forDuration: 0.05, thenDragTo: upper)
        }
        XCTFail("Could not reveal the backup in Files. \(app.debugDescription)")
        return backup
    }

    /// Copies a test fixture into a new folder in On My iPhone and returns the folder's name.
    /// The folder belongs to this test, so files the learner saved there are never touched.
    private func placeLocalFixture(_ name: String) throws -> String {
        let fixture = try XCTUnwrap(Bundle(for: SettingsUITests.self).url(forResource: name, withExtension: nil))
        // On the simulator, the runner's data container sits beside the shared app group containers.
        let groups = URL(fileURLWithPath: NSHomeDirectory())
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Shared/AppGroup")
        let directories = try FileManager.default.contentsOfDirectory(at: groups, includingPropertiesForKeys: nil)
        let storage = try XCTUnwrap(directories.first { directory in
            let metadata = directory.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
            guard let data = try? Data(contentsOf: metadata),
                  let properties = try? PropertyListSerialization.propertyList(from: data, format: nil)
                    as? [String: Any] else { return false }
            return properties["MCMMetadataIdentifier"] as? String == "group.com.apple.FileProvider.LocalStorage"
        }, "On My iPhone storage")
        let folder = "UI Test " + UUID().uuidString.prefix(8)
        let directory = storage.appendingPathComponent("File Provider Storage").appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.copyItem(at: fixture, to: directory.appendingPathComponent(name))
        return folder
    }

    /// `isHittable` fails the test, instead of returning false, when a Files cell has no valid
    /// activation point yet (the picker is still laying out). Check the frame instead.
    private func onScreen(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists else { return false }
        // Read the frame from one snapshot: the element can vanish between two separate queries.
        guard let frame = try? element.snapshot().frame else { return false }
        guard !frame.isEmpty else { return false }
        return app.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    private func requireCaptureConfiguration() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["HANZI_CAPTURE_SETTINGS"] == "1",
            "Set HANZI_CAPTURE_SETTINGS in the test run configuration to capture screenshots."
        )
    }

    private func launch(_ arguments: [String] = ["-uiTesting"]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    private func openSettings(_ app: XCUIApplication) {
        let tab = app.tabBars.firstMatch.buttons["Settings"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
    }

    private func waitForValue(_ value: String, in element: XCUIElement) {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 10), .completed, element.debugDescription)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, movingDown: Bool = true) {
        var attempts: [String] = []
        for _ in 0..<12 {
            if isClearOfBars(element, in: app) { return }
            // A target above or below the clear bounds overrides the caller's direction.
            var down = movingDown
            let position: String
            if element.exists {
                let midY = element.frame.midY
                let bottom = app.tabBars.firstMatch.frame.minY - 8
                let top = app.navigationBars.firstMatch.frame.maxY + 8
                position = "Target midY=\(midY), clear bounds=\(top) to \(bottom)"
                if midY >= top && midY <= bottom {
                    // Activation can complete before the window is ready for hit testing.
                    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                        self.isClearOfBars(element, in: app)
                    }, object: nil)
                    if XCTWaiter.wait(for: [ready], timeout: 5) == .completed { return }
                    attempts.append("\(position). Target did not become hittable clear of the bars within 5 seconds.")
                    break
                }
                if midY > bottom { down = true }
                if midY < top { down = false }
            } else {
                position = "Target missing from the accessibility tree"
            }
            attempts.append("\(position). Scrolled \(down ? "down" : "up").")
            scroll(in: app, movingDown: down)
        }
        XCTAssertTrue(isClearOfBars(element, in: app), """
            Could not reveal the target clear of the bars. Application state: \(app.state)
            \(attempts.joined(separator: "\n"))
            \(element.debugDescription)
            """)
    }

    private func captureScroll(to lastElement: XCUIElement, section: String, firstPage: Int, in app: XCUIApplication) {
        for page in firstPage..<(firstPage + 12) {
            scroll(in: app)
            attach("\(section)-\(page)", app)
            if lastElement.isHittable && app.frame.contains(lastElement.frame) {
                scroll(in: app)
                attach("\(section)-\(page + 1)", app)
                return
            }
        }
        XCTFail("Could not reach the end of \(section)")
    }

    private func isClearOfBars(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.isHittable else { return false }
        let frame = element.frame
        let navigationBar = app.navigationBars.firstMatch.frame
        let tabBar = app.tabBars.firstMatch.frame
        return frame.midY >= navigationBar.maxY + 8 && frame.midY <= tabBar.minY - 8
    }

    private func scroll(in app: XCUIApplication, movingDown: Bool = true) {
        let list = app.collectionViews.firstMatch
        let lower = list.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.75))
        let upper = list.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.32))
        if movingDown {
            lower.press(forDuration: 0.05, thenDragTo: upper)
        } else {
            upper.press(forDuration: 0.05, thenDragTo: lower)
        }
    }

    /// Attaches the accessibility audit and the order VoiceOver walks the elements on screen.
    /// Issues are recorded for review, not failed, so a capture run always finishes.
    private func auditAccessibility(_ name: String, _ app: XCUIApplication) {
        var issues: [String] = []
        try? app.performAccessibilityAudit(for: [.dynamicType, .textClipped, .hitRegion, .sufficientElementDescription]) { issue in
            let element = issue.element.map { "\($0.elementType.rawValue) '\($0.label)' id '\($0.identifier)' \($0.frame)" } ?? "none"
            issues.append("\(issue.auditType): \(issue.compactDescription) [\(element)]")
            return true
        }
        let elements = app.descendants(matching: .any).allElementsBoundByIndex
            .filter { $0.exists && !$0.label.isEmpty && app.frame.intersects($0.frame) }
            .map { "\($0.elementType.rawValue) \($0.label)\($0.value.map { " = \($0)" } ?? "")" }
        let text = (["Audit issues: \(issues.count)"] + issues + ["", "Elements in order:"] + elements)
            .joined(separator: "\n")
        let attachment = XCTAttachment(string: text)
        attachment.name = "\(name)-accessibility"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func attach(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
