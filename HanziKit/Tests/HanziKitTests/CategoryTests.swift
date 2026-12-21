import Foundation
import GRDB
import HanziKit
import XCTest

@MainActor
final class CategoryTests: XCTestCase {
    private struct Stores {
        let clock: TestClock
        let calendar: Calendar
        let content: ContentStore
        let progress: ProgressStore

        func engine() -> SessionEngine {
            SessionEngine(
                content: content,
                progress: progress,
                clock: clock,
                meaningMatcher: MeaningMatcher(embeddings: NoEmbeddings())
            )
        }
    }

    private let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private static let expectedCategoryIDs = [
        "people", "body", "food", "home", "clothing", "time", "numbers", "places",
        "travel", "nature", "animals", "work", "money", "school", "language",
        "technology", "leisure", "feelings", "society", "actions", "describing",
        "grammar", "names", "ideas",
    ]

    private func fixtureURL() throws -> URL {
        try XCTUnwrap(Bundle.module.url(
            forResource: "content", withExtension: "sqlite", subdirectory: "Fixtures/categories"
        ))
    }

    private func uncategorisedFixtureURL() throws -> URL {
        try XCTUnwrap(Bundle.module.url(
            forResource: "content_fixture", withExtension: "sqlite", subdirectory: "Fixtures"
        ))
    }

    private func stores(contentURL: URL? = nil) throws -> Stores {
        let url = try contentURL ?? fixtureURL()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Paris"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 15, hour: 23, minute: 55
        )))
        let clock = TestClock(now: now)
        let progress = try ProgressStore(clock: clock, calendar: calendar)
        return Stores(
            clock: clock,
            calendar: calendar,
            content: try ContentStore(path: url.path),
            progress: progress
        )
    }

    private func scratchDirectory() throws -> URL {
        let directory = repo.appendingPathComponent(".tmp/categories-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func word(_ stores: Stores, _ key: String) throws -> Item {
        try XCTUnwrap(stores.content.item(ItemID(kind: .word, key: key)))
    }

    private func unlockWord(_ stores: Stores, _ key: String) async throws {
        let wordID = ItemID(kind: .word, key: key)
        let charIDs = stores.content.characterIDs(ofWord: wordID)
        XCTAssertFalse(charIDs.isEmpty, "Expected deck characters for \(key)")
        for charID in charIDs {
            try await stores.progress.save(state: CardState(item: charID, status: .learning, due: stores.clock.now))
        }
    }

    @discardableResult
    private func drain(_ engine: SessionEngine, rating: Rating = .easy) async throws -> [Step] {
        var steps: [Step] = []
        while let step = try await engine.next() {
            steps.append(step)
            guard steps.count <= 1_000 else {
                XCTFail("Session did not terminate")
                break
            }
            if case let .quiz(card) = step {
                let pinyin = try XCTUnwrap(card.standardPronunciations.first?.pinyin)
                let gloss = try XCTUnwrap(card.glosses.first?.text)
                let verdict = await engine.answer(item: card, pinyin: pinyin, meaning: gloss)
                try await engine.commit(
                    item: card,
                    verdict: verdict,
                    rating: rating,
                    overridden: rating != verdict.rating
                )
            }
        }
        return steps
    }

    private func introductions(_ steps: [Step]) -> [Item] {
        steps.compactMap { step in
            if case let .introduce(item) = step { return item }
            return nil
        }
    }

    private func stepItems(_ steps: [Step]) -> [Item] {
        steps.map { step in
            switch step {
            case let .introduce(item), let .quiz(item): return item
            }
        }
    }

    func testCategoriesListOrderNamesSymbolsAndCounts() throws {
        let content = try ContentStore(path: fixtureURL().path)
        let categories = content.categories()
        XCTAssertEqual(categories.map(\.id), Self.expectedCategoryIDs)
        XCTAssertEqual(categories.map(\.position), Array(0..<24))

        for category in categories {
            for lang in Lang.allCases {
                let name = try XCTUnwrap(category.names[lang])
                XCTAssertFalse(name.isEmpty, "Empty name for \(category.id) in \(lang)")
            }
            XCTAssertFalse(category.symbol.isEmpty, "Empty symbol for \(category.id)")
        }

        let food = try XCTUnwrap(categories.first { $0.id == "food" })
        XCTAssertEqual(food.position, 2)
        XCTAssertEqual(food.names, [
            .en: "Food and drink",
            .fr: "Aliments et boissons",
            .es: "Comida y bebida",
        ])
        XCTAssertEqual(food.name(for: .fr), "Aliments et boissons")
        XCTAssertEqual(food.symbol, "fork.knife")

        let counts = content.categoryCounts()
        XCTAssertEqual(Set(counts.keys), Set(Self.expectedCategoryIDs))
        XCTAssertEqual(counts["people"], 4)
        XCTAssertEqual(counts["work"], 6)
        for id in Self.expectedCategoryIDs where id != "people" && id != "work" {
            XCTAssertEqual(counts[id], 5, "Unexpected count for \(id)")
        }
        XCTAssertEqual(counts.values.reduce(0, +), 120)
        XCTAssertEqual(counts.values.reduce(0, +), content.counts.wordCards)
        XCTAssertGreaterThan(content.counts.words, content.counts.wordCards)

        // Word cards are returned in ascending word-rank order, not label-file order.
        let foodCards = content.wordCards(inCategory: "food")
        XCTAssertEqual(foodCards.map(\.key), ["咖啡", "苹果", "吃饭", "香蕉", "面条"])
        XCTAssertTrue(foodCards.allSatisfy { $0.kind == .word })

        let peopleCards = content.wordCards(inCategory: "people")
        XCTAssertEqual(peopleCards.map(\.key), ["妈妈", "爸爸", "哥哥", "姐姐"])

        let foodRows = content.wordRows(inCategory: "food")
        XCTAssertEqual(foodRows.map(\.id), foodCards)
        XCTAssertEqual(foodRows.map(\.rank), foodRows.map(\.rank).sorted())
        for row in foodRows {
            let item = try XCTUnwrap(content.item(row.id))
            XCTAssertEqual(item.category, "food")
            XCTAssertFalse(row.primaryPinyinMarks.isEmpty)
            XCTAssertNotNil(row.primaryGloss[.en])
        }

        // Uncategorised database yields empty category queries.
        let uncategorised = try ContentStore(path: uncategorisedFixtureURL().path)
        XCTAssertTrue(uncategorised.categories().isEmpty)
        XCTAssertTrue(uncategorised.categoryCounts().isEmpty)
        XCTAssertTrue(uncategorised.wordCards(inCategory: "food").isEmpty)
        XCTAssertTrue(uncategorised.wordRows(inCategory: "food").isEmpty)
    }

    func testCategoryProgressBucketsAcrossAllCardStatuses() async throws {
        let stores = try stores()
        let counts = stores.content.categoryCounts()

        let initial = try await CategoryProgress.load(content: stores.content, progress: stores.progress)
        XCTAssertEqual(Set(initial.keys), Set(Self.expectedCategoryIDs))
        for id in Self.expectedCategoryIDs {
            let progress = try XCTUnwrap(initial[id])
            XCTAssertEqual(progress.new, counts[id])
            XCTAssertEqual(progress.learning, 0)
            XCTAssertEqual(progress.learned, 0)
            XCTAssertEqual(progress.total, counts[id])
        }

        // Seed historical card states on the previous day so today's daily new-word limit stays intact.
        let yesterday = stores.clock.now.addingTimeInterval(-86_400)
        let today = stores.clock.now
        stores.clock.now = yesterday
        let foodCards = stores.content.wordCards(inCategory: "food")
        XCTAssertEqual(foodCards.count, 5)
        try await stores.progress.save(state: CardState(
            item: foodCards[0], status: .learned, stability: 30, difficulty: 4, due: today
        ))
        try await stores.progress.save(state: CardState(
            item: foodCards[1], status: .review, stability: 5, difficulty: 5, due: today
        ))
        try await stores.progress.save(state: CardState(
            item: foodCards[2], status: .learning, due: today
        ))
        try await stores.progress.save(state: CardState(
            item: foodCards[3], status: .lapsed, stability: 2, difficulty: 6, due: today
        ))
        try await stores.progress.save(state: CardState(
            item: foodCards[4], status: .new, due: today
        ))

        // Character progress must never affect word category progress.
        let charID = try XCTUnwrap(stores.content.characterIDs(ofWord: foodCards[0]).first)
        try await stores.progress.save(state: CardState(
            item: charID, status: .learned, stability: 40, difficulty: 3, due: today
        ))
        stores.clock.now = today

        let updated = try await CategoryProgress.load(content: stores.content, progress: stores.progress)
        let food = try XCTUnwrap(updated["food"])
        XCTAssertEqual(food, CategoryProgress(categoryID: "food", new: 1, learning: 3, learned: 1))
        XCTAssertEqual(food.total, 5)

        let single = try await CategoryProgress.load(
            categoryID: "food", content: stores.content, progress: stores.progress
        )
        XCTAssertEqual(single, food)

        let people = try XCTUnwrap(updated["people"])
        XCTAssertEqual(people, CategoryProgress(categoryID: "people", new: 4, learning: 0, learned: 0))

        // Running a real category session updates progress from new to learning.
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 2))
        let engine = stores.engine()
        try await engine.start(kind: .word, scope: CategorySession.scope(for: "people", in: stores.content))
        _ = try await drain(engine, rating: .easy)
        let peopleAfter = try await CategoryProgress.load(
            categoryID: "people", content: stores.content, progress: stores.progress
        )
        XCTAssertEqual(peopleAfter, CategoryProgress(categoryID: "people", new: 2, learning: 2, learned: 0))
    }

    func testCategorySessionScopeMatchesCategoryCardsWithIgnoreLock() throws {
        let stores = try stores()
        let food = try XCTUnwrap(stores.content.categories().first { $0.id == "food" })
        let expected = SessionScope.cards(Set(stores.content.wordCards(inCategory: "food")))

        XCTAssertEqual(CategorySession.scope(for: "food", in: stores.content), expected)
        XCTAssertEqual(CategorySession.scope(for: food, in: stores.content), expected)

        let session = CategorySession(content: stores.content)
        XCTAssertEqual(session.scope(for: "food"), expected)
        XCTAssertEqual(session.scope(for: food), expected)
    }

    func testCategorySessionContainsOnlyCardsOfCategoryInRankOrder() async throws {
        let stores = try stores()
        let engine = stores.engine()
        let now = stores.clock.now
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 20))

        // Make two late-ranked food cards due, plus due cards in other categories and unlocked grammar words.
        let olderFood = try word(stores, "面条")
        let newerFood = try word(stores, "香蕉")
        let duePeople = try word(stores, "妈妈")
        let dueWork = try word(stores, "工作")
        stores.clock.now = now.addingTimeInterval(-86_400)
        for (card, age) in [
            (olderFood, 5_400.0),
            (newerFood, 1_800.0),
            (duePeople, 7_200.0),
            (dueWork, 3_600.0),
        ] {
            var state = FSRS().next(state: nil, item: card.id, rating: .easy, now: stores.clock.now)
            state.due = now.addingTimeInterval(-age)
            try await stores.progress.save(state: state)
        }
        stores.clock.now = now
        try await unlockWord(stores, "我们")
        try await unlockWord(stores, "什么")

        let foodIDs = Set(stores.content.wordCards(inCategory: "food"))
        let scope = CategorySession.scope(for: "food", in: stores.content)
        try await engine.start(kind: .word, scope: scope)
        let steps = try await drain(engine)

        let visited = stepItems(steps)
        XCTAssertFalse(visited.isEmpty)
        XCTAssertTrue(visited.allSatisfy { $0.id.kind == .word && $0.category == "food" && foodIDs.contains($0.id) })
        XCTAssertEqual(Array(steps.prefix(2)), [.quiz(olderFood), .quiz(newerFood)])
        XCTAssertEqual(introductions(steps).map(\.text), ["咖啡", "苹果", "吃饭"])
    }

    func testCategorySessionIntroducesWordWhoseCharactersAreNotIntroduced() async throws {
        let stores = try stores()
        let engine = stores.engine()
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 1))

        let introducedBefore = try await stores.progress.introducedCharacterIDs()
        XCTAssertTrue(introducedBefore.isEmpty)

        // The ordinary word session starts with the most frequent word while no characters are introduced.
        try await engine.start(kind: .word)
        let ordinary = try await drain(engine)
        let first = try word(stores, "我们")
        XCTAssertEqual(ordinary, [.introduce(first), .quiz(first)])
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 2))

        let scope = CategorySession.scope(for: "food", in: stores.content)
        try await engine.start(kind: .word, scope: scope)
        let steps = try await drain(engine)

        let coffee = try word(stores, "咖啡")
        XCTAssertEqual(steps, [.introduce(coffee), .quiz(coffee)])
        let requiredCharacters = stores.content.characterIDs(ofWord: coffee.id)
        XCTAssertEqual(requiredCharacters, [
            ItemID(kind: .character, key: "咖"),
            ItemID(kind: .character, key: "啡"),
        ])
        let introducedAfter = try await stores.progress.introducedCharacterIDs()
        XCTAssertTrue(introducedAfter.isEmpty)
    }

    func testWordIntroducedInCategorySessionIsDueInOrdinarySession() async throws {
        let stores = try stores()
        let engine = stores.engine()
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 1))

        let scope = CategorySession.scope(for: "food", in: stores.content)
        try await engine.start(kind: .word, scope: scope)
        let firstSteps = try await drain(engine, rating: .easy)
        let coffee = try word(stores, "咖啡")
        XCTAssertEqual(firstSteps, [.introduce(coffee), .quiz(coffee)])

        let savedState = try await stores.progress.state(for: coffee.id)
        let saved = try XCTUnwrap(savedState)
        stores.clock.now = saved.due

        // Characters remain unintroduced, yet the card returns as an ordinary due review.
        let introducedCharacters = try await stores.progress.introducedCharacterIDs()
        XCTAssertTrue(introducedCharacters.isEmpty)
        // Reviews only on the later day.
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 0))

        let ordinaryEngine = stores.engine()
        let summary = try await ordinaryEngine.summary(kind: .word)
        XCTAssertEqual(summary.due, 1)
        XCTAssertEqual(summary.newAvailable, 0)

        try await ordinaryEngine.start(kind: .word)
        let ordinarySteps = try await drain(ordinaryEngine, rating: .easy)
        XCTAssertEqual(ordinarySteps, [.quiz(coffee)])
    }

    func testSharedDailyLimitAcrossOrdinaryAndCategorySessionsAndLocalMidnightReset() async throws {
        let stores = try stores()
        let ordinaryEngine = stores.engine()
        let categoryEngine = stores.engine()
        // The ordinary session introduces two words, then the allowance is raised to three.
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 2))
        try await ordinaryEngine.start(kind: .word)
        let ordinary = try await drain(ordinaryEngine)
        XCTAssertEqual(introductions(ordinary).map(\.text), ["我们", "什么"])
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 3))

        let foodScope = CategorySession.scope(for: "food", in: stores.content)
        try await categoryEngine.start(kind: .word, scope: foodScope)
        let categorySameDay = try await drain(categoryEngine)
        XCTAssertEqual(introductions(categorySameDay).map(\.text), ["咖啡"])

        let introducedToday = try await stores.progress.newCardsIntroduced(kind: .word, on: stores.clock.now)
        XCTAssertEqual(introducedToday, 3)

        // Limit exhausted for another category on the same day.
        let peopleScope = CategorySession.scope(for: "people", in: stores.content)
        try await categoryEngine.start(kind: .word, scope: peopleScope)
        let exhausted = try await drain(categoryEngine)
        XCTAssertTrue(exhausted.isEmpty)

        // 23:59:59 local time: still the same day.
        stores.clock.advance(by: 5 * 60 - 1)
        let beforeMidnight = try await categoryEngine.summary(kind: .word, scope: foodScope)
        XCTAssertEqual(beforeMidnight.newAvailable, 0)
        try await categoryEngine.start(kind: .word, scope: foodScope)
        let stillBlocked = try await drain(categoryEngine)
        XCTAssertTrue(stillBlocked.isEmpty)

        // 00:00:00 local midnight: daily limit resets.
        stores.clock.advance(by: 1)
        let atMidnight = try await categoryEngine.summary(kind: .word, scope: foodScope)
        XCTAssertEqual(atMidnight.newAvailable, 3)
        try await categoryEngine.start(kind: .word, scope: foodScope)
        let nextDay = try await drain(categoryEngine)
        XCTAssertEqual(introductions(nextDay).map(\.text), ["苹果", "吃饭", "香蕉"])
    }

    func testCategorySessionConsumesDailyLimitForOrdinarySession() async throws {
        let stores = try stores()
        let engine = stores.engine()
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 5))

        // Unlock three words for ordinary sessions.
        try await unlockWord(stores, "我们")
        try await unlockWord(stores, "什么")
        try await unlockWord(stores, "他们")

        // The people category has 4 cards, leaving 1 new word in today's shared allowance.
        let peopleScope = CategorySession.scope(for: "people", in: stores.content)
        try await engine.start(kind: .word, scope: peopleScope)
        let categorySteps = try await drain(engine)
        XCTAssertEqual(introductions(categorySteps).map(\.text), ["妈妈", "爸爸", "哥哥", "姐姐"])

        try await engine.start(kind: .word)
        let ordinarySteps = try await drain(engine)
        XCTAssertEqual(introductions(ordinarySteps).map(\.text), ["我们"])

        // Limit is now 5/5: neither ordinary nor another category introduces more cards today.
        try await engine.start(kind: .word)
        let ordinaryAfter = try await drain(engine)
        XCTAssertTrue(ordinaryAfter.isEmpty)

        let foodScope = CategorySession.scope(for: "food", in: stores.content)
        try await engine.start(kind: .word, scope: foodScope)
        let categoryAfter = try await drain(engine)
        XCTAssertTrue(categoryAfter.isEmpty)
    }

    func testDueReviewsOfOtherCategoriesAreNotIncluded() async throws {
        let stores = try stores()
        let engine = stores.engine()
        let now = stores.clock.now
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 1))

        let duePeople1 = try word(stores, "妈妈")
        let duePeople2 = try word(stores, "爸爸")
        let dueWork = try word(stores, "工作")
        let dueFood = try word(stores, "苹果")
        stores.clock.now = now.addingTimeInterval(-172_800)
        for (card, age) in [
            (duePeople1, 86_400.0),
            (duePeople2, 43_200.0),
            (dueWork, 21_600.0),
            (dueFood, 3_600.0),
        ] {
            var state = FSRS().next(state: nil, item: card.id, rating: .easy, now: stores.clock.now)
            state.due = now.addingTimeInterval(-age)
            try await stores.progress.save(state: state)
        }
        stores.clock.now = now

        // Leave an unfinished introduction follow-up pending in another category.
        let otherCard = try word(stores, "哥哥")
        let peopleScope = CategorySession.scope(for: "people", in: stores.content)
        try await engine.start(kind: .word, scope: .cards([otherCard.id]))
        let pendingIntro = try await engine.next()
        XCTAssertEqual(pendingIntro, .introduce(otherCard))

        // Start a food session with 0 remaining new cards: only dueFood should appear.
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 0))
        let foodScope = CategorySession.scope(for: "food", in: stores.content)
        let summary = try await engine.summary(kind: .word, scope: foodScope)
        XCTAssertEqual(summary.due, 1)
        XCTAssertEqual(summary.newAvailable, 0)

        try await engine.start(kind: .word, scope: foodScope)
        let steps = try await drain(engine)
        XCTAssertEqual(steps, [.quiz(dueFood)])

        // Due reviews in other categories remain overdue and untouched.
        for untouched in [duePeople1, duePeople2, dueWork] {
            let untouchedState = try await stores.progress.state(for: untouched.id)
            let state = try XCTUnwrap(untouchedState)
            XCTAssertLessThan(state.due, now)
        }

        // The pending follow-up in people still resolves when returning to that category.
        try await engine.start(kind: .word, scope: peopleScope)
        let resumedPeople = try await drain(engine)
        XCTAssertEqual(resumedPeople, [.quiz(duePeople1), .quiz(duePeople2), .quiz(otherCard)])
    }

    func testCategorySessionReviewsDueCardsBeforeReplayingOrdinaryIntroduction() async throws {
        // The apple introduction is left open in the ordinary session, then in the food category itself.
        for openedInCategory in [false, true] {
            let stores = try stores()
            let engine = stores.engine()
            let now = stores.clock.now
            let coffee = try word(stores, "咖啡")
            let banana = try word(stores, "香蕉")
            let apple = try word(stores, "苹果")
            let scope = CategorySession.scope(for: "food", in: stores.content)
            try await stores.progress.save(settings: UserSettings(newWordsPerDay: 1))

            stores.clock.now = now.addingTimeInterval(-86_400)
            for (card, delay) in [(coffee, 30.0), (banana, 60.0)] {
                var state = FSRS().next(state: nil, item: card.id, rating: .easy, now: stores.clock.now)
                state.due = now.addingTimeInterval(delay)
                try await stores.progress.save(state: state)
            }
            // Every word ranked before the apple was introduced earlier, so the ordinary session introduces it next.
            for row in stores.content.words(range: 1...Int.max) where row.rank < apple.rank && row.id != coffee.id {
                try await stores.progress.save(state: CardState(item: row.id, status: .review, due: now.addingTimeInterval(864_000)))
            }
            stores.clock.now = now
            try await engine.start(kind: .word, scope: openedInCategory ? scope : .all)
            let introduction = try await engine.next()
            XCTAssertEqual(introduction, .introduce(apple))

            stores.clock.advance(by: 60)
            try await engine.start(kind: .word, scope: scope)
            let first = try await engine.next()
            XCTAssertEqual(first, .quiz(coffee))

            let resumed = stores.engine()
            try await resumed.start(kind: .word, scope: scope)
            let activity = await resumed.sessionProgress()
            XCTAssertEqual(activity.total, 3)
            let steps = try await drain(resumed)
            XCTAssertEqual(steps, [.quiz(coffee), .quiz(banana), .introduce(apple), .quiz(apple)])
            let introducedToday = try await stores.progress.newCardsIntroduced(kind: .word, on: stores.clock.now)
            XCTAssertEqual(introducedToday, 1)
        }
    }

    func testEmptyCategoryYieldsEmptySessionAndZeroCounts() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let copyURL = directory.appendingPathComponent("empty_category.sqlite")
        try FileManager.default.copyItem(at: fixtureURL(), to: copyURL)

        let writable = try DatabaseQueue(path: copyURL.path)
        try await writable.write { db in
            try db.execute(sql: "UPDATE word SET category = NULL WHERE category = 'animals'")
        }

        let stores = try stores(contentURL: copyURL)
        let engine = stores.engine()
        let now = stores.clock.now
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 10))

        // Populate a due card in another category and unlock a word so non-empty sessions have work.
        let dueFood = try word(stores, "咖啡")
        stores.clock.now = now.addingTimeInterval(-86_400)
        var dueState = FSRS().next(state: nil, item: dueFood.id, rating: .easy, now: stores.clock.now)
        dueState.due = now.addingTimeInterval(-60)
        try await stores.progress.save(state: dueState)
        stores.clock.now = now
        try await unlockWord(stores, "我们")

        XCTAssertTrue(stores.content.categories().contains { $0.id == "animals" })
        XCTAssertEqual(stores.content.categoryCounts()["animals"], 0)
        XCTAssertTrue(stores.content.wordCards(inCategory: "animals").isEmpty)
        XCTAssertTrue(stores.content.wordRows(inCategory: "animals").isEmpty)

        let allProgress = try await CategoryProgress.load(content: stores.content, progress: stores.progress)
        XCTAssertEqual(
            allProgress["animals"],
            CategoryProgress(categoryID: "animals", new: 0, learning: 0, learned: 0)
        )

        let emptyScope = CategorySession.scope(for: "animals", in: stores.content)
        XCTAssertEqual(emptyScope, .cards([]))
        let summary = try await engine.summary(kind: .word, scope: emptyScope)
        XCTAssertEqual(summary.due, 0)
        XCTAssertEqual(summary.newAvailable, 0)
        XCTAssertEqual(summary.learned, 0)
        XCTAssertEqual(summary.total, 0)

        try await engine.start(kind: .word, scope: emptyScope)
        let steps = try await drain(engine)
        XCTAssertTrue(steps.isEmpty)

        // An unknown category ID also yields an empty session.
        let unknownScope = CategorySession.scope(for: "nonexistent", in: stores.content)
        XCTAssertEqual(unknownScope, .cards([]))
        try await engine.start(kind: .word, scope: unknownScope)
        let unknownSteps = try await drain(engine)
        XCTAssertTrue(unknownSteps.isEmpty)
    }
}
