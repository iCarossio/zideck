import HanziKit
import XCTest

@MainActor
final class SettingsUITests: XCTestCase {
    func testDefaultsAndDailyLimitRefreshToday() {
        let app = launch()
        let newCharacters = app.staticTexts["today-characters-new"]
        waitForValue("10", in: newCharacters)
        openSettings(app)

        assertFirstSettingsViewport(in: app, languages: [.fr, .en])
        for identifier in Self.displayToggles {
            XCTAssertEqual(app.switches[identifier].value as? String, "1", identifier)
        }

        let decrement = app.buttons["Decrease new characters per day"]
        let limit = app.staticTexts["settings-character-limit"]
        reveal(decrement, in: app)
        for value in (5...9).reversed() {
            decrement.tap()
            waitForValue(String(value), in: limit)
        }

        for variety in [Variety.erhua, .fullTone, .taiwan, .southern] {
            let toggle = app.switches["settings-variant-\(variety.rawValue)"]
            reveal(toggle, in: app)
            XCTAssertEqual(toggle.value as? String, "0")
        }
        app.tabBars.firstMatch.buttons["Today"].tap()
        waitForValue("5", in: newCharacters)
    }

    func testExportProgressProducesJSONFile() {
        let app = launch()
        openSettings(app)
        let export = app.buttons["Export progress"]
        reveal(export, in: app)
        export.tap()

        let backup = saveExport(in: app)
        let confirm = chooseBackup(backup, in: app)
        confirm.buttons["Cancel"].tap()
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
        let backup = saveExport(in: app)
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
        app.terminate()

        let reopened = launch(["-uiTestingPersistent"])
        openSettings(reopened)
        for identifier in Self.displayToggles {
            let toggle = reopened.switches[identifier]
            reveal(toggle, in: reopened)
            XCTAssertEqual(toggle.value as? String, "0", identifier)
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
        let backup = saveExport(in: app)

        let decrement = app.buttons["Decrease new characters per day"]
        reveal(decrement, in: app, movingDown: false)
        decrement.tap()
        waitForValue("9", in: app.staticTexts["settings-character-limit"])

        restoreExport(backup, in: app)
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
        failure.buttons["OK"].tap()
        app.tabBars.firstMatch.buttons["Today"].tap()
        waitForValue("10", in: app.staticTexts["today-characters-new"])
    }

    private func waitForBackground(_ app: XCUIApplication) {
        let backgrounded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.state != .runningForeground
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [backgrounded], timeout: 10), .completed)
    }

    private func saveExport(in app: XCUIApplication) -> String {
        let share = app.buttons["Share backup"]
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        share.tap()
        let file = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Hanzi Progress.json")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10), app.debugDescription)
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

    private func restoreExport(_ name: String, in app: XCUIApplication, capture: Bool = false) {
        let confirm = chooseBackup(name, in: app, capture: capture)
        if capture { attach("import-confirmation", app) }
        confirm.buttons["Replace progress"].tap()

        let restored = app.alerts["Progress restored"]
        XCTAssertTrue(restored.waitForExistence(timeout: 10), app.debugDescription)
        if capture { attach("import-restored", app) }
        restored.buttons["OK"].tap()
    }

    private func chooseBackup(_ name: String, in app: XCUIApplication, capture: Bool = false) -> XCUIElement {
        let importer = app.buttons["Import progress"]
        reveal(importer, in: app)
        importer.tap()
        let browse = app.buttons["Browse"].firstMatch
        XCTAssertTrue(browse.waitForExistence(timeout: 10))
        browse.tap()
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
        for _ in 0..<12 {
            if isClearOfBars(element, in: app) { return }
            // A loaded row's position decides the direction; the default only applies to rows not loaded yet.
            var down = movingDown
            if element.exists {
                let midY = element.frame.midY
                if midY > app.tabBars.firstMatch.frame.minY - 8 { down = true }
                if midY < app.navigationBars.firstMatch.frame.maxY + 8 { down = false }
            }
            scroll(in: app, movingDown: down)
        }
        XCTAssertTrue(isClearOfBars(element, in: app), element.debugDescription)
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

    private func attach(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
