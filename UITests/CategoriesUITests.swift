import SQLite3
import XCTest

@MainActor
final class CategoriesUITests: XCTestCase {
    func testWordsTabListsCategoriesInDatabaseOrder() throws {
        let deck = try Deck()
        XCTAssertFalse(deck.categories.isEmpty)
        let app = launch(["-uiTesting"])
        openGrid(in: app)
        let grid = app.scrollViews["categories-grid"]
        attach("grid", app: app)

        var seen: [String] = []
        let byID = Dictionary(uniqueKeysWithValues: deck.categories.map { ($0.tileID, $0) })
        for _ in 0...deck.categories.count {
            let tiles = try visibleButtons(in: grid, prefix: "category-")
            for tile in tiles where !seen.contains(tile.identifier) {
                let category = try XCTUnwrap(byID[tile.identifier])
                XCTAssertEqual(tile.label, category.french)
                XCTAssertEqual(tile.value as? String, "0 of \(category.count.formatted()) learned")
                seen.append(tile.identifier)
            }
            if seen.count >= deck.categories.count { break }
            scroll(in: grid)
        }
        XCTAssertEqual(seen, deck.categories.map(\.tileID))
        app.buttons["All words"].tap()
        XCTAssertTrue(app.scrollViews["words-results"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["All words"].isSelected)
    }

    func testCategoryListsOnlyItsWordsInRankOrderAndOpensCardBack() throws {
        let deck = try Deck()
        let category = try XCTUnwrap(deck.categories.min { $0.count < $1.count })
        let words = deck.words[category.id, default: []]
        let first = try XCTUnwrap(words.first)
        let app = launch(["-uiTesting"])
        openGrid(in: app)
        open(category, in: app)
        XCTAssertEqual(app.staticTexts["category-title"].label, category.french)
        XCTAssertEqual(app.staticTexts["category-count-new"].value as? String, words.count.formatted())
        XCTAssertEqual(app.staticTexts["category-count-learning"].value as? String, "0")
        XCTAssertEqual(app.staticTexts["category-count-learned"].value as? String, "0")
        XCTAssertTrue(app.buttons["Study this category"].isEnabled)
        attach("detail", app: app)

        app.buttons["word-\(first)"].tap()
        XCTAssertTrue(app.staticTexts["Word details"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.descendants(matching: .any)["session-ruby"].label, first)
        app.buttons["Close details"].tap()

        let list = app.scrollViews["category-words"]
        var seen: [String] = []
        for _ in 0...words.count {
            let rows = try visibleButtons(in: list, prefix: "word-")
            let unseen = rows.map(\.identifier).filter { !seen.contains($0) }
            if unseen.isEmpty, seen.count >= words.count { break }
            seen.append(contentsOf: unseen)
            scroll(in: list)
        }
        XCTAssertEqual(seen, words.map { "word-\($0)" })
    }

    func testScopedStudyAndGradeSurviveRelaunch() throws {
        let deck = try Deck()
        let category = try XCTUnwrap(deck.categories.first { $0.count >= 5 })
        let words = deck.words[category.id, default: []]
        let first = try XCTUnwrap(words.first)
        let app = launch(["-uiTestingPersistent", "-resetStore"])
        openGrid(in: app)
        open(category, in: app)
        XCTAssertEqual(status(of: app.buttons["word-\(first)"]), "New")
        app.buttons["Study this category"].tap()

        let gotIt = app.buttons["Got it"]
        let skip = app.buttons["session-skip"]
        let ruby = app.descendants(matching: .any)["session-ruby"]
        let prompt = app.buttons["session-prompt"]
        var encountered: Set<String> = []
        var graded: String?
        for _ in 0..<10 {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                (gotIt.exists && gotIt.isEnabled) || (skip.exists && skip.isEnabled)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
            let introduction = gotIt.exists
            let word = introduction ? ruby.label : prompt.label
            XCTAssertTrue(words.contains(word), "\(word) is outside \(category.id)")
            encountered.insert(word)
            if introduction {
                if encountered.count >= 5, graded != nil { break }
                gotIt.tap()
                let advanced = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    skip.exists || (gotIt.exists && ruby.label != word)
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [advanced], timeout: 5), .completed)
            } else {
                skip.tap()
                let next = app.buttons["Continue"]
                XCTAssertTrue(next.waitForExistence(timeout: 5))
                if graded == nil {
                    app.buttons["Easy"].tap()
                    graded = word
                }
                next.tap()
                XCTAssertTrue(next.waitForNonExistence(timeout: 5))
                if encountered.count >= 5 { break }
            }
        }
        XCTAssertGreaterThanOrEqual(encountered.count, 5)
        let gradedWord = try XCTUnwrap(graded)
        app.terminate()

        let relaunched = launch(["-uiTestingPersistent"])
        openGrid(in: relaunched)
        open(category, in: relaunched)
        let reviewed = relaunched.buttons["word-\(gradedWord)"]
        XCTAssertTrue(reviewed.waitForExistence(timeout: 5))
        XCTAssertEqual(status(of: reviewed), "In progress")

        relaunched.buttons["Back to categories"].tap()
        relaunched.buttons["All words"].tap()
        let learning = relaunched.buttons["words-filter-learning"]
        XCTAssertTrue(learning.waitForExistence(timeout: 10))
        learning.tap()
        XCTAssertTrue(learning.isSelected)
        XCTAssertTrue(reviewed.waitForExistence(timeout: 10))
        XCTAssertEqual(status(of: reviewed), "In progress")
    }

    func testDailyLimitDisablesCategoryStudy() throws {
        let deck = try Deck()
        let category = try XCTUnwrap(deck.categories.first { $0.count > 0 })
        let app = launch(["-uiTesting"])
        openGrid(in: app)
        attach("grid", app: app)
        open(category, in: app)
        XCTAssertTrue(app.buttons["Study this category"].isEnabled)
        attach("detail", app: app)
        app.buttons["Back to categories"].tap()

        app.tabBars.firstMatch.buttons["Settings"].tap()
        let decrease = app.buttons["Decrease new words per day"]
        let limit = app.staticTexts["settings-word-limit"]
        XCTAssertTrue(decrease.waitForExistence(timeout: 10))
        let allowance = try XCTUnwrap(Int(try XCTUnwrap(limit.value as? String)))
        for _ in 0..<allowance {
            let previous = try XCTUnwrap(limit.value as? String)
            decrease.tap()
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                limit.value as? String != previous
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        }
        XCTAssertFalse(decrease.isEnabled)

        openGrid(in: app)
        open(category, in: app)
        XCTAssertFalse(app.buttons["Study this category"].isEnabled)
        let message = app.staticTexts["category-study-unavailable"]
        XCTAssertTrue(message.exists)
        XCTAssertTrue(message.label.contains("tomorrow"))
        XCTAssertTrue(message.label.contains("Settings"))
        attach("disabled", app: app)
    }

    func testLongNamesFollowDisplayLanguage() throws {
        let deck = try Deck()
        let french = try XCTUnwrap(deck.categories.max { $0.french.count < $1.french.count })
        let spanish = try XCTUnwrap(deck.categories.max { $0.spanish.count < $1.spanish.count })
        let app = launch(["-uiTesting"])
        openGrid(in: app)
        reveal(french, in: app)
        XCTAssertEqual(app.buttons[french.tileID].label, french.french)
        attach("grid-french", app: app)
        open(french, in: app)
        XCTAssertEqual(app.staticTexts["category-title"].label, french.french)
        attach("detail-french", app: app)
        app.buttons["Back to categories"].tap()

        app.tabBars.firstMatch.buttons["Settings"].tap()
        let languages = app.descendants(matching: .any)["settings-display-languages"].firstMatch
        let form = app.collectionViews.firstMatch
        XCTAssertTrue(form.waitForExistence(timeout: 10))
        for _ in 0..<4 where !languages.isHittable { form.swipeUp() }
        languages.tap()
        let addSpanish = app.buttons["Add Spanish"]
        XCTAssertTrue(addSpanish.waitForExistence(timeout: 5))
        addSpanish.tap()
        let removeFrench = app.buttons["Remove French"]
        XCTAssertTrue(app.buttons["Remove Spanish"].waitForExistence(timeout: 5))
        removeFrench.tap()
        XCTAssertTrue(removeFrench.waitForNonExistence(timeout: 5))
        app.buttons["Remove English"].tap()
        XCTAssertTrue(app.buttons["Remove English"].waitForNonExistence(timeout: 5))

        openGrid(in: app)
        reveal(spanish, in: app)
        XCTAssertEqual(app.buttons[spanish.tileID].label, spanish.spanish)
        attach("grid-spanish", app: app)
        open(spanish, in: app)
        XCTAssertEqual(app.staticTexts["category-title"].label, spanish.spanish)
        attach("detail-spanish", app: app)
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    private func openGrid(in app: XCUIApplication) {
        let tab = app.tabBars.firstMatch.buttons["Words"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        XCTAssertTrue(app.buttons["All words"].waitForExistence(timeout: 10))
        let byCategory = app.buttons["By category"]
        if !byCategory.isSelected { byCategory.tap() }
        XCTAssertTrue(byCategory.isSelected)
        let grid = app.scrollViews["categories-grid"]
        let tiles = grid.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "category-"))
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10))
    }

    private func open(_ category: Deck.Category, in app: XCUIApplication) {
        reveal(category, in: app)
        app.buttons[category.tileID].tap()
        XCTAssertTrue(app.buttons["Study this category"].waitForExistence(timeout: 10))
    }

    private func reveal(_ category: Deck.Category, in app: XCUIApplication) {
        let grid = app.scrollViews["categories-grid"]
        let tile = grid.buttons[category.tileID]
        var viewport = grid.frame
        let studyButton = app.buttons["Study words"]
        if studyButton.exists {
            viewport.size.height = min(viewport.maxY, studyButton.frame.minY) - viewport.minY
        }
        for _ in 0..<15 {
            if tile.isHittable, viewport.contains(tile.frame) { return }
            scroll(in: grid)
        }
        XCTAssertTrue(tile.isHittable && viewport.contains(tile.frame), category.tileID)
    }

    private func visibleButtons(in scrollView: XCUIElement, prefix: String) throws -> [any XCUIElementSnapshot] {
        let snapshot = try scrollView.snapshot()
        let viewport = snapshot.frame
        func buttons(in node: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
            if node.elementType == .button, node.identifier.hasPrefix(prefix),
               viewport.contains(CGPoint(x: node.frame.midX, y: node.frame.midY)) {
                return [node]
            }
            return node.children.flatMap { buttons(in: $0) }
        }
        return buttons(in: snapshot).sorted {
            if abs($0.frame.minY - $1.frame.minY) < 2 { return $0.frame.minX < $1.frame.minX }
            return $0.frame.minY < $1.frame.minY
        }
    }

    private func scroll(in view: XCUIElement) {
        let start = view.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6))
        let end = view.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.15))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
    }

    private func status(of word: XCUIElement) -> String? {
        (word.value as? String)?.components(separatedBy: ", ").dropFirst().first
    }

    private func attach(_ name: String, app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

private struct Deck {
    struct Category {
        let id: String
        let french: String
        let spanish: String
        let count: Int

        var tileID: String { "category-\(id)" }
    }

    let categories: [Category]
    let words: [String: [String]]

    init() throws {
        let bundle = Bundle(for: CategoriesUITests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "content", withExtension: "sqlite"))
        var database: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(database) }
        guard result == SQLITE_OK else { throw Self.databaseError(database) }

        categories = try Self.query(database, """
            SELECT c.id, c.fr, c.es, COUNT(w.word)
            FROM category AS c
            LEFT JOIN word AS w ON w.category = c.id AND w.is_card = 1
            GROUP BY c.id
            ORDER BY c.position
            """) { row in
            Category(id: Self.string(row, 0), french: Self.string(row, 1),
                     spanish: Self.string(row, 2), count: Int(sqlite3_column_int(row, 3)))
        }
        let pairs = try Self.query(database, """
            SELECT category, word FROM word WHERE is_card = 1 ORDER BY rank
            """) { row in (Self.string(row, 0), Self.string(row, 1)) }
        words = Dictionary(grouping: pairs, by: \.0).mapValues { $0.map(\.1) }
    }

    private static func query<T>(
        _ database: OpaquePointer?, _ sql: String, row: (OpaquePointer?) -> T
    ) throws -> [T] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw databaseError(database)
        }
        var values: [T] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            values.append(row(statement))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw databaseError(database) }
        return values
    }

    private static func string(_ row: OpaquePointer?, _ column: Int32) -> String {
        String(cString: sqlite3_column_text(row, column))
    }

    private static func databaseError(_ database: OpaquePointer?) -> NSError {
        NSError(domain: "SQLite", code: Int(sqlite3_errcode(database)), userInfo: [
            NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))
        ])
    }
}
