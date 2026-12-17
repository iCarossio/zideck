import HanziKit
import XCTest

@MainActor
final class SettingsUITests: XCTestCase {
    func testDefaultsAndDailyLimitRefreshToday() {
        let app = launch()
        let newCharacters = app.staticTexts["today-characters-new"]
        waitForValue("10", in: newCharacters)
        openSettings(app)

        let decrement = app.buttons["Decrease new characters per day"]
        let limit = app.staticTexts["settings-character-limit"]
        XCTAssertTrue(decrement.waitForExistence(timeout: 10))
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
        XCTAssertTrue(app.buttons["Decrease new characters per day"].waitForExistence(timeout: 10))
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
        app.buttons["Edit"].tap()
        attach("card-languages-edit", app)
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

    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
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
            scroll(in: app, movingDown: movingDown)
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
        let studyButton = app.buttons["Study characters"].frame
        return frame.midY >= navigationBar.maxY + 8 && frame.midY <= studyButton.minY - 8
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
