import Foundation
import GRDB
import XCTest
@testable import HanziKit

@MainActor
final class SessionEngineTests: XCTestCase {
    private struct Stores {
        let clock: TestClock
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

        func reviews() async throws -> [ReviewLog] {
            try JSONDecoder().decode(ProgressSnapshot.self, from: await progress.exportJSON()).reviewLog.map(\.log)
        }
    }

    private let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func scratchDirectory() throws -> URL {
        let directory = repo.appendingPathComponent(".tmp/session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func stores(contentURL: URL? = nil, path: String? = nil) throws -> Stores {
        let url = try contentURL ?? XCTUnwrap(Bundle.module.url(
            forResource: "content_fixture", withExtension: "sqlite", subdirectory: "Fixtures"
        ))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Paris"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 15, hour: 23, minute: 55
        )))
        let clock = TestClock(now: now)
        let progress = try path.map { try ProgressStore(path: $0, clock: clock, calendar: calendar) }
            ?? ProgressStore(clock: clock, calendar: calendar)
        return Stores(clock: clock, content: try ContentStore(path: url.path), progress: progress)
    }

    private func item(_ stores: Stores, _ key: String, kind: ItemKind = .character) throws -> Item {
        try XCTUnwrap(stores.content.item(ItemID(kind: kind, key: key)))
    }

    @discardableResult
    private func drain(_ engine: SessionEngine, rating: Rating = .easy) async throws -> [Step] {
        var steps: [Step] = []
        while let step = try await engine.next() {
            steps.append(step)
            guard steps.count <= 5_000 else {
                XCTFail("Session did not terminate")
                break
            }
            if case let .quiz(card) = step {
                try await commit(engine, card, rating: rating)
            }
        }
        return steps
    }

    private func commit(_ engine: SessionEngine, _ item: Item, rating: Rating) async throws {
        let pinyin = try XCTUnwrap(item.standardPronunciations.first?.pinyin)
        let gloss = try XCTUnwrap(item.glosses.first?.text)
        let verdict = await engine.answer(item: item, pinyin: pinyin, meaning: gloss)
        try await engine.commit(item: item, verdict: verdict, rating: rating, overridden: rating != verdict.rating)
    }

    private func introductions(_ steps: [Step]) -> [Item] {
        steps.compactMap { step in
            if case let .introduce(item) = step { return item }
            return nil
        }
    }

    func testSummaryCountsLearnedAndInProgressCardsInScope() async throws {
        let stores = try stores()
        let engine = stores.engine()
        let passed = try item(stores, "你")
        let missed = try item(stores, "有")
        let untouched = try item(stores, "是")
        let lapsed = try item(stores, "我")
        let learned = try item(stores, "的")
        let due = stores.clock.now.addingTimeInterval(86_400)
        try await stores.progress.save(state: CardState(item: lapsed.id, status: .lapsed, due: due))
        try await stores.progress.save(state: CardState(item: learned.id, status: .learned, due: due))

        try await engine.start(kind: .character, scope: .cards([passed.id, missed.id]))
        var reviewed: Set<ItemID> = []
        for _ in 0..<4 {
            if case let .quiz(card)? = try await engine.next() {
                try await commit(engine, card, rating: card.id == passed.id ? .easy : .again)
                reviewed.insert(card.id)
            }
        }
        XCTAssertEqual(reviewed, [passed.id, missed.id])

        let scope = SessionScope.cards([passed.id, missed.id, untouched.id])
        let scoped = try await engine.summary(kind: .character, scope: scope)
        XCTAssertEqual(scoped.total, 3)
        XCTAssertEqual(scoped.learned, 0)
        XCTAssertEqual(scoped.inProgress, 2)

        let deck = try await engine.summary(kind: .character)
        XCTAssertEqual(deck.learned, 1)
        XCTAssertEqual(deck.inProgress, 3)
    }

    func testReviewOnlyPresentsEligibleCardsAndFinishesWithFutureSteps() async throws {
        let stores = try stores()
        let now = stores.clock.now
        let future = now.addingTimeInterval(600)
        let reviewed = now.addingTimeInterval(-86_400)
        for kind in [ItemKind.character, .word] {
            let rows = kind == .character ? stores.content.characters(range: 1...8)
                : stores.content.words(range: 1...100)
            let ids = rows.prefix(8).map(\.id)
            XCTAssertEqual(ids.count, 8)
            let statuses: [(CardStatus, Date)] = [
                (.review, now), (.learned, now), (.learning, future), (.lapsed, future),
                (.learning, now), (.review, future), (.new, now)
            ]
            for (id, (status, due)) in zip(ids, statuses) {
                try await stores.progress.save(state: CardState(
                    item: id, status: status, stability: 3, difficulty: 5, due: due,
                    lastReview: status == .new ? nil : reviewed, reps: status == .new ? 0 : 1
                ))
            }
            let before = try await stores.progress.newCardsIntroduced(kind: kind, on: now)
            let engine = stores.engine()
            let summary = try await engine.summary(kind: kind)
            XCTAssertEqual(summary.reviewOnly, 3)
            try await engine.start(kind: kind, newCards: false)
            let planned = await engine.sessionProgress()
            XCTAssertEqual(planned.total, summary.reviewOnly)
            var presented: [ItemID] = []
            while let step = try await engine.next() {
                guard case let .quiz(card) = step else { return XCTFail("Expected a quiz") }
                presented.append(card.id)
                try await engine.selfGrade(.easy)
                if presented.count > planned.total { return XCTFail("Repeated a future step") }
            }
            XCTAssertEqual(Set(presented), [ids[0], ids[1], ids[4]])
            let complete = await engine.sessionProgress()
            XCTAssertEqual(complete.done, complete.total)
            XCTAssertEqual(complete.introduced, 0)
            let after = try await stores.progress.newCardsIntroduced(kind: kind, on: now)
            XCTAssertEqual(after, before)
        }
    }

    func testReviewOnlyResumesIndependentlyOfStudyWithPendingIntroduction() async throws {
        let stores = try stores()
        let engine = stores.engine()
        let now = stores.clock.now
        try await engine.start(kind: .character)
        guard case let .introduce(card)? = try await engine.next() else {
            return XCTFail("Expected an introduction")
        }
        let knownID = try XCTUnwrap(stores.content.characters(range: 2...2).first?.id)
        let known = try XCTUnwrap(stores.content.item(knownID))
        try await engine.markKnown(item: known)
        let study = try stores.progress.sessionProgress(kind: .character, now: now)
        let plan = await engine.sessionProgress()

        try await engine.start(kind: .character, newCards: false)
        let first = try await engine.next()
        XCTAssertEqual(first, .quiz(card))
        let reopened = stores.engine()
        try await reopened.start(kind: .character, newCards: false)
        try await reopened.start(kind: .character, scope: .cards([card.id]), newCards: false)
        let review = try await drain(reopened)
        XCTAssertEqual(review, [.quiz(card)])
        let completed = await reopened.sessionProgress()
        XCTAssertEqual(completed.done, 1)
        XCTAssertEqual(completed.total, 1)
        XCTAssertEqual(completed.reviewed, 1)
        XCTAssertEqual(try stores.progress.sessionProgress(kind: .character, now: now).checkpoint, study.checkpoint)

        // The card passed in Review only is not replayed, and it was all Study had to resume.
        try await reopened.start(kind: .character)
        let restarted = await reopened.sessionProgress()
        XCTAssertEqual(restarted.done, 0)
        XCTAssertEqual(restarted.total, plan.total - 1)
        XCTAssertEqual(restarted.introduced, 0)
        let knownQuiz = try await reopened.next()
        XCTAssertEqual(knownQuiz, .quiz(known))

        try await reopened.start(kind: .character, scope: .cards([knownID]), newCards: false)
        let knownReview = try await drain(reopened)
        XCTAssertEqual(knownReview, [.quiz(known)])
        try await reopened.start(kind: .character)
        let following = try await reopened.next()
        guard case let .introduce(fresh)? = following else { return XCTFail("Replayed a passed card") }
        XCTAssertFalse([card.id, known.id].contains(fresh.id))
    }

    func testOverdueReviewsFirstThenRankedIntroductionsAndSpacedQuizzes() async throws {
        let stores = try stores()
        let engine = stores.engine()
        let older = try item(stores, "你")
        let newer = try item(stores, "有")
        let now = stores.clock.now
        for (item, age) in [(newer, 3_600.0), (older, 86_400.0)] {
            var due = FSRS().next(state: nil, item: item.id, rating: .easy, now: now)
            due.due = now.addingTimeInterval(-age)
            try await stores.progress.save(state: due)
        }
        try await stores.progress.save(settings: UserSettings(newCharactersPerDay: 8))
        let summary = try await engine.summary(kind: .character)
        XCTAssertEqual(summary.due, 2)
        XCTAssertEqual(summary.newAvailable, 6)
        XCTAssertEqual(summary.total, stores.content.counts.characters)
        try await engine.start(kind: .character)
        let steps = try await drain(engine)
        XCTAssertEqual(Array(steps.prefix(2)), [.quiz(older), .quiz(newer)])

        let expected = stores.content.characters(range: 1...20)
            .map(\.id).filter { $0 != older.id && $0 != newer.id }.prefix(6)
        let introduced = introductions(steps)
        XCTAssertEqual(introduced.map(\.id), Array(expected))
        for card in introduced {
            let shown = try XCTUnwrap(steps.firstIndex(of: .introduce(card)))
            let quiz = try XCTUnwrap(steps.firstIndex(of: .quiz(card)))
            XCTAssertGreaterThanOrEqual(quiz - shown, 4)
        }
    }

    func testCurrentBatchAndLimitAcrossLocalMidnightAndResume() async throws {
        let stores = try stores()
        let engine = stores.engine()
        try await stores.progress.save(settings: UserSettings(newCharactersPerDay: 12))
        try await engine.start(kind: .character)
        let first = try await drain(engine)
        XCTAssertEqual(introductions(first).map(\.rank), Array(1...12))

        try await engine.start(kind: .character)
        let sameDay = try await drain(engine)
        XCTAssertTrue(sameDay.isEmpty)

        stores.clock.advance(by: 5 * 60 - 1)
        let beforeMidnight = try await engine.summary(kind: .character)
        XCTAssertEqual(beforeMidnight.newAvailable, 0)
        stores.clock.advance(by: 1)
        let atMidnight = try await engine.summary(kind: .character)
        XCTAssertEqual(atMidnight.newAvailable, 8)
        try await engine.start(kind: .character)
        var introduced: [Item] = []
        var quizzed: [Int] = []
        for _ in 0..<16 {
            guard let step = try await engine.next() else { return XCTFail("Expected rank 20") }
            switch step {
            case let .introduce(card): introduced.append(card)
            case let .quiz(card):
                try await commit(engine, card, rating: .easy)
                quizzed.append(card.rank)
            }
            if introduced.last?.rank == 20 { break }
        }
        XCTAssertEqual(introduced.map(\.rank), Array(13...20))
        let last = try XCTUnwrap(introduced.last)

        let resumed = stores.engine()
        let pending = try await resumed.summary(kind: .character)
        XCTAssertEqual(pending.newAvailable, 0)
        try await resumed.start(kind: .character)
        let second = try await drain(resumed)
        XCTAssertEqual(second.first, .introduce(last))
        XCTAssertEqual(introductions(second).map(\.rank), [20])
        quizzed += second.compactMap { step in
            if case let .quiz(card) = step { return card.rank }
            return nil
        }
        XCTAssertEqual(quizzed.sorted(), Array(13...20))

        try await resumed.start(kind: .character)
        let third = try await drain(resumed)
        XCTAssertEqual(introductions(third).map(\.rank), Array(21...24))
    }

    func testStudyOpensAtTheFirstCardUnlessItResumesTodaysSession() async throws {
        let stores = try stores()
        try await stores.progress.save(settings: UserSettings(newCharactersPerDay: 5))
        // Three cards introduced three days ago are due.
        let now = stores.clock.now
        stores.clock.advance(by: -3 * 86_400)
        for row in stores.content.characters(range: 1...3) {
            try await stores.progress.save(state: CardState(
                item: row.id, status: .review, stability: 3, difficulty: 5, due: now,
                lastReview: stores.clock.now, reps: 1
            ))
        }
        stores.clock.now = now
        let engine = stores.engine()
        func open(newCards: Bool = true) async throws -> [Int] {
            try await engine.start(kind: .character, newCards: newCards)
            let progress = await engine.sessionProgress()
            return [progress.done, progress.total]
        }
        /// Passes cards and leaves the next one open, as closing the session does.
        func pass(_ count: Int) async throws {
            var step = try await engine.next()
            for _ in 0..<count {
                while case .introduce? = step { step = try await engine.next() }
                guard case let .quiz(card)? = step else { return XCTFail("Expected a quiz") }
                try await commit(engine, card, rating: .easy)
                step = try await engine.next()
            }
        }

        let study = try await open()
        XCTAssertEqual(study, [0, 8])
        try await pass(2)
        let resumed = try await open()
        XCTAssertEqual(resumed, [2, 8])

        // Review only passes the open card, so Study has five new cards and nothing to resume.
        let review = try await open(newCards: false)
        XCTAssertEqual(review, [0, 1])
        try await drain(engine)
        let newCards = try await open()
        XCTAssertEqual(newCards, [0, 5])

        // The two cards left open overnight join the next day's five in a new count.
        try await pass(3)
        stores.clock.advance(by: 5 * 60)
        let nextDay = try await open()
        XCTAssertEqual(nextDay, [0, 7])
    }

    func testLearnMoreAddsAnotherDaysWorthForTodayOnly() async throws {
        let stores = try stores()
        try await stores.progress.save(settings: UserSettings(newCharactersPerDay: 12))
        let engine = stores.engine()
        func available() async throws -> [Int] {
            let summary = try await engine.summary(kind: .character)
            return [summary.newAvailable, summary.moreAvailable]
        }
        func studyRanks() async throws -> [Int] {
            try await engine.start(kind: .character)
            return introductions(try await drain(engine)).map(\.rank)
        }

        try await engine.learnMore(kind: .character)
        let fresh = try await available()
        XCTAssertEqual(fresh, [12, 0], "Today's cards come first")
        let today = try await studyRanks()
        XCTAssertEqual(today, Array(1...12))

        // A session never crosses a batch of 20 characters.
        let finished = try await available()
        XCTAssertEqual(finished, [0, 8])
        try await engine.learnMore(kind: .character)
        let raised = try await available()
        XCTAssertEqual(raised, [8, 0])
        let words = try await engine.summary(kind: .word)
        XCTAssertEqual(words.newAvailable, UserSettings().newWordsPerDay, "The other deck keeps its limit")
        let more = try await studyRanks()
        XCTAssertEqual(more, Array(13...20))

        // What is not used today does not add to tomorrow.
        try await engine.learnMore(kind: .character)
        let unused = try await available()
        XCTAssertEqual(unused, [12, 0])
        stores.clock.advance(by: 5 * 60)
        let tomorrow = try await studyRanks()
        XCTAssertEqual(tomorrow, Array(21...32))
        let done = try await available()
        XCTAssertEqual(done, [0, 8])

        try await stores.progress.save(settings: UserSettings(newCharactersPerDay: 0))
        let off = try await available()
        XCTAssertEqual(off, [0, 0], "No new cards a day means none are offered")
    }

    func testEmptyScopePreservesInterruptedCharacterBatch() async throws {
        let stores = try stores()
        try await stores.progress.save(settings: UserSettings(newCharactersPerDay: 12))
        let engine = stores.engine()
        try await engine.start(kind: .character)
        let first = try await drain(engine)
        XCTAssertEqual(introductions(first).map(\.rank), Array(1...12))

        stores.clock.advance(by: 5 * 60)
        try await engine.start(kind: .character)
        var quizzed: [Int] = []
        var introduced: [Int] = []
        for _ in 0..<16 {
            guard let step = try await engine.next() else { return XCTFail("Expected rank 20") }
            switch step {
            case let .introduce(card): introduced.append(card.rank)
            case let .quiz(card):
                try await commit(engine, card, rating: .easy)
                quizzed.append(card.rank)
            }
            if introduced.last == 20 { break }
        }
        XCTAssertEqual(introduced, Array(13...20))

        let rank21 = try item(stores, "到")
        XCTAssertEqual(rank21.rank, 21)
        let intervening = stores.engine()
        try await intervening.markKnown(item: rank21)
        try await intervening.start(kind: .character, scope: .cards([rank21.id]))
        let empty = try await drain(intervening)
        XCTAssertTrue(empty.isEmpty)

        let resumed = stores.engine()
        let summary = try await resumed.summary(kind: .character)
        XCTAssertEqual(summary.newAvailable, 0)
        try await resumed.start(kind: .character)
        let remaining = try await drain(resumed)
        XCTAssertTrue(introductions(remaining).isEmpty)
        for case let .quiz(card) in remaining { quizzed.append(card.rank) }
        XCTAssertEqual(quizzed.sorted(), Array(13...20))
        let deferred = try await stores.progress.state(for: rank21.id)
        XCTAssertNil(deferred)
        let introducedToday = try await stores.progress.newCardsIntroduced(kind: .character, on: stores.clock.now)
        XCTAssertEqual(introducedToday, 8)

        try await resumed.start(kind: .character)
        let nextBatch = try await drain(resumed)
        XCTAssertEqual(nextBatch.first, .quiz(rank21))
        XCTAssertEqual(nextBatch.filter { $0 == .quiz(rank21) }.count, 1)
        XCTAssertEqual(introductions(nextBatch).map(\.rank), Array(22...24))
        let atLimit = try await stores.progress.newCardsIntroduced(kind: .character, on: stores.clock.now)
        XCTAssertEqual(atLimit, 12)
    }

    func testProgressCountsEachPlannedCardAtItsFirstPassAcrossResume() async throws {
        let stores = try stores()
        var engine = stores.engine()
        let cards = try stores.content.characters(range: 1...5).map { try item(stores, $0.id.key) }
        guard cards.count == 5 else { return XCTFail("Expected five fixture cards") }
        let due = cards[0], a = cards[1], b = cards[2], c = cards[3], known = cards[4]
        try await stores.progress.save(settings: UserSettings(newCharactersPerDay: 4))
        let now = stores.clock.now
        stores.clock.advance(by: -86_400)
        var state = FSRS().next(state: nil, item: due.id, rating: .easy, now: stores.clock.now)
        state.due = now
        try await stores.progress.save(state: state)
        stores.clock.now = now
        try await engine.markKnown(item: known)
        try await engine.start(kind: .character)

        let steps: [(Step, Rating?, Int)] = [
            (.quiz(due), .easy, 1), (.quiz(known), .good, 2),
            (.introduce(a), nil, 2), (.introduce(b), nil, 2), (.introduce(c), nil, 2),
            (.quiz(a), .again, 2), (.quiz(b), .again, 2), (.quiz(c), .again, 2),
            (.quiz(a), .good, 3), (.quiz(b), .hard, 4), (.quiz(c), .easy, 5)
        ]
        var done = 0
        for (index, (step, rating, expectedDone)) in steps.enumerated() {
            let before = await engine.sessionProgress()
            XCTAssertEqual(before.total, 5, "Before step \(index + 1)")
            XCTAssertEqual(before.done, done, "Before step \(index + 1)")
            let next = try await engine.next()
            XCTAssertEqual(next, step)
            let presented = await engine.sessionProgress()
            XCTAssertEqual(presented.total, 5)
            XCTAssertEqual(presented.done, done)
            if let rating, case let .quiz(card)? = next {
                try await commit(engine, card, rating: rating)
            }
            let after = await engine.sessionProgress()
            XCTAssertEqual(after.total, 5)
            XCTAssertEqual(after.done, expectedDone, "After step \(index + 1)")
            done = expectedDone
            if index == 8 {
                engine = stores.engine()
                try await engine.start(kind: .character)
            }
        }
        let next = try await engine.next()
        XCTAssertNil(next)
        let completed = await engine.sessionProgress()
        XCTAssertEqual(completed.total, 5)
        XCTAssertEqual(completed.done, 5)
        XCTAssertEqual(completed.again, 3)
    }

    func testAgainReturnsAtQueueEndAndRepeatedAgainTerminates() async throws {
        for newCards in [true, false] {
            let stores = try stores()
            var engine = stores.engine()
            let card = try item(stores, "你")
            let scope = SessionScope.cards([card.id])
            if !newCards {
                try await stores.progress.save(state: CardState(
                    item: card.id, status: .learning, due: stores.clock.now
                ))
            }
            try await engine.start(kind: .character, scope: scope, newCards: newCards)
            if newCards {
                let introduction = try await engine.next()
                XCTAssertEqual(introduction, .introduce(card))
            }
            for _ in 0..<3 {
                let step = try await engine.next()
                XCTAssertEqual(step, .quiz(card))
                try await commit(engine, card, rating: .again)
                let progress = await engine.sessionProgress()
                XCTAssertEqual(progress.done, 0)
            }
            engine = stores.engine()
            try await engine.start(kind: .character, scope: scope, newCards: newCards)
            let retry = try await engine.next()
            XCTAssertEqual(retry, .quiz(card))
            try await commit(engine, card, rating: .good)
            let end = try await engine.next()
            XCTAssertNil(end)
            let completed = await engine.sessionProgress()
            XCTAssertEqual(completed.done, 1)
            XCTAssertEqual(completed.total, 1)
            XCTAssertEqual(completed.reviewed, 4)
            XCTAssertEqual(completed.again, 3)
            let reviews = try await stores.reviews()
            XCTAssertEqual(reviews.count, 4)
        }
    }

    func testDailyLimitReachedMidSessionExcludesUnseenCards() async throws {
        for resumes in [false, true] {
            let stores = try stores()
            var engine = stores.engine()
            try await stores.progress.save(settings: UserSettings(newCharactersPerDay: 3))
            try await engine.start(kind: .character)
            let planned = await engine.sessionProgress()
            XCTAssertEqual(planned.total, 3)
            guard case let .introduce(card)? = try await engine.next() else {
                return XCTFail("Expected first introduction")
            }

            try await stores.progress.save(settings: UserSettings(newCharactersPerDay: 1))
            if resumes {
                engine = stores.engine()
                try await engine.start(kind: .character)
                let replay = try await engine.next()
                XCTAssertEqual(replay, .introduce(card))
                let resumed = await engine.sessionProgress()
                XCTAssertEqual(resumed.done, 0)
                XCTAssertEqual(resumed.total, 1)
            }
            let steps = try await drain(engine)
            XCTAssertEqual(steps, [.quiz(card)])
            let completed = await engine.sessionProgress()
            XCTAssertEqual(completed.done, 1)
            XCTAssertEqual(completed.total, 1)
            XCTAssertEqual(completed.introduced, 1)
        }
    }

    func testFifteenCardSessionFinishesAfterFourCardsMissTwice() async throws {
        let stores = try stores()
        let engine = stores.engine()
        try await stores.progress.save(settings: UserSettings(newCharactersPerDay: 15))
        try await engine.start(kind: .character)
        var attempts: [Int: Int] = [:]
        for _ in 0..<38 {
            guard let step = try await engine.next() else { return XCTFail("Session ended early") }
            if case let .quiz(card) = step {
                attempts[card.rank, default: 0] += 1
                try await commit(engine, card, rating: card.rank <= 4 && attempts[card.rank, default: 0] <= 2 ? .again : .easy)
            }
        }
        let next = try await engine.next()
        XCTAssertNil(next)
        XCTAssertEqual((1...15).map { attempts[$0] ?? 0 }, [3, 3, 3, 3] + Array(repeating: 1, count: 11))
        let completed = await engine.sessionProgress()
        XCTAssertEqual(completed.done, 15)
        XCTAssertEqual(completed.total, 15)
        XCTAssertEqual(completed.introduced, 15)
        XCTAssertEqual(completed.reviewed, 23)
        XCTAssertEqual(completed.again, 8)
    }

    /// Only a card rated Again earlier in the session comes back flagged, and the flag survives a relaunch.
    func testRetryAfterMistakeFlagsOnlyACardMissedInThisSession() async throws {
        for (rating, flagged): (Rating, Bool) in [(.again, true), (.good, false)] {
            let stores = try stores()
            let engine = stores.engine()
            let card = try item(stores, "你")
            let scope = SessionScope.cards([card.id])
            try await engine.start(kind: .character, scope: scope)
            let introduction = try await engine.next()
            XCTAssertEqual(introduction, .introduce(card))
            let introduced = await engine.isRetryAfterMistake
            XCTAssertFalse(introduced)
            let first = try await engine.next()
            XCTAssertEqual(first, .quiz(card))
            let firstSight = await engine.isRetryAfterMistake
            XCTAssertFalse(firstSight)
            try await commit(engine, card, rating: rating)

            let retry = try await engine.next()
            guard rating == .again else {
                XCTAssertNil(retry, "A pass removes the retry")
                continue
            }
            XCTAssertEqual(retry, .quiz(card))
            let returning = await engine.isRetryAfterMistake
            XCTAssertEqual(returning, flagged, "\(rating)")

            let relaunched = stores.engine()
            try await relaunched.start(kind: .character, scope: scope)
            let resumed = try await relaunched.next()
            XCTAssertEqual(resumed, .quiz(card))
            let resumedFlag = await relaunched.isRetryAfterMistake
            XCTAssertEqual(resumedFlag, flagged, "\(rating) after relaunch")

            // Another scope starts a new session: the pending review carries over, the miss does not.
            let rescoped = stores.engine()
            try await rescoped.start(kind: .character, scope: .all)
            let carried = try await rescoped.next()
            XCTAssertEqual(carried, .quiz(card))
            let carriedFlag = await rescoped.isRetryAfterMistake
            XCTAssertFalse(carriedFlag, "\(rating) in another session")
            try await commit(rescoped, card, rating: .easy)
            let after = await rescoped.isRetryAfterMistake
            XCTAssertFalse(after)
        }
    }

    func testMissWaitsForOtherReadyWorkAndPassNeverReturns() async throws {
        for rating in [Rating.again, .good] {
            let stores = try stores()
            try await stores.progress.save(settings: UserSettings(newCharactersPerDay: 4))
            let engine = stores.engine()
            try await engine.start(kind: .character)
            guard case let .introduce(card)? = try await engine.next() else {
                return XCTFail("Expected introduction")
            }
            for _ in 0..<3 {
                let step = try await engine.next()
                guard case .introduce? = step else { return XCTFail("Expected intervening introduction") }
            }
            let quiz = try await engine.next()
            XCTAssertEqual(quiz, .quiz(card))
            try await commit(engine, card, rating: rating)
            stores.clock.advance(by: 3_600)
            let rest = try await drain(engine)
            XCTAssertEqual(rest.count, rating == .again ? 4 : 3)
            XCTAssertEqual(rest.firstIndex(of: .quiz(card)), rating == .again ? 3 : nil)
        }
    }

    func testResumeReplaysIntroductionAndPreservesFutureRetriesAndDailyLimit() async throws {
        let stores = try stores()
        try await stores.progress.save(settings: UserSettings(newCharactersPerDay: 2))
        let first = stores.engine()
        try await first.start(kind: .character)
        guard case let .introduce(a)? = try await first.next() else {
            return XCTFail("Expected introduction")
        }

        let second = stores.engine()
        try await second.start(kind: .character)
        let replay = try await second.next()
        XCTAssertEqual(replay, .introduce(a))
        guard case let .introduce(b)? = try await second.next() else {
            return XCTFail("Expected second introduction")
        }
        let quiz = try await second.next()
        XCTAssertEqual(quiz, .quiz(a))
        try await commit(second, a, rating: .again)
        let scheduled = try await stores.progress.state(for: a.id)
        XCTAssertEqual(scheduled?.due, stores.clock.now)

        let third = stores.engine()
        try await third.start(kind: .character)
        let resumed = try await drain(third)
        XCTAssertEqual(resumed, [.quiz(b), .quiz(a)])
        let count = try await stores.progress.newCardsIntroduced(kind: .character, on: stores.clock.now)
        XCTAssertEqual(count, 2)
        let logs = try await stores.reviews()
        XCTAssertEqual(logs.map(\.item), [a.id, b.id, a.id])
    }

    func testResumeOrdersReadyRetriesWithOrdinaryDueReviewsAndPreservesRetryHistory() async throws {
        let stores = try stores()
        stores.clock.advance(by: -15 * 60)
        let sessionStart = stores.clock.now
        stores.clock.advance(by: -86_400)
        let early = try item(stores, "你")
        let middle = try item(stores, "有")
        for (card, delay) in [(early, 30.0), (middle, 120.0)] {
            var state = FSRS().next(state: nil, item: card.id, rating: .easy, now: stores.clock.now)
            state.due = sessionStart.addingTimeInterval(delay)
            try await stores.progress.save(state: state)
        }
        stores.clock.now = sessionStart

        try await stores.progress.save(settings: UserSettings(newCharactersPerDay: 2))
        let engine = stores.engine()
        try await engine.start(kind: .character)
        guard case let .introduce(good)? = try await engine.next(),
              case let .introduce(again)? = try await engine.next() else {
            return XCTFail("Expected two introductions")
        }
        let first = try await engine.next()
        XCTAssertEqual(first, .quiz(good))
        try await commit(engine, good, rating: .good)
        let second = try await engine.next()
        XCTAssertEqual(second, .quiz(again))
        try await commit(engine, again, rating: .again)

        stores.clock.advance(by: 600)
        let resumed = stores.engine()
        try await resumed.start(kind: .character)
        let resumedProgress = await resumed.sessionProgress()
        XCTAssertEqual(resumedProgress.done, 1)
        XCTAssertEqual(resumedProgress.total, 4)
        for (card, rating): (Item, Rating) in [(early, .easy), (middle, .easy), (again, .again), (again, .good)] {
            guard case let .quiz(presented)? = try await resumed.next() else { return XCTFail("Expected quiz") }
            guard presented.id == card.id else {
                return XCTFail("Expected quiz for \(card.id.key), got \(presented.id.key)")
            }
            try await commit(resumed, card, rating: rating)
        }
        let complete = try await resumed.next()
        XCTAssertNil(complete)
        let progress = await resumed.sessionProgress()
        XCTAssertEqual(progress.done, 4)
        XCTAssertEqual(progress.total, 4)
        XCTAssertEqual(progress.reviewed, 6)
        let state = try await stores.progress.state(for: again.id)
        XCTAssertEqual(state?.due, try date("2026-12-17T23:00:00Z"))
    }

    func testWordSessionsFollowFrequencyOrderWhateverTheCharacterHistory() async throws {
        var reference: [Step]?
        let categorized = try XCTUnwrap(Bundle.module.url(
            forResource: "content", withExtension: "sqlite", subdirectory: "Fixtures/categories"
        ))
        // No character history with no character allowance, then partial and full history.
        for (historyCount, characterAllowance) in [(0, 0), (10, 2), (Int.max, 2)] {
            let stores = try stores(contentURL: categorized)
            let words = try stores.content.words(range: 1...Int.max).prefix(6).map { try XCTUnwrap(stores.content.item($0.id)) }
            let foodScope = CategorySession.scope(for: "food", in: stores.content)
            let food = try stores.content.words(range: 1...Int.max).filter { foodScope.includes($0.id) }
                .prefix(3).map { try XCTUnwrap(stores.content.item($0.id)) }
            XCTAssertEqual(food.count, 3)
            try await stores.progress.save(settings: UserSettings(
                newCharactersPerDay: characterAllowance, newWordsPerDay: 3
            ))
            let start = stores.clock.now
            stores.clock.now = start.addingTimeInterval(-86_400)
            for row in stores.content.characters(range: 1...Int.max).prefix(historyCount) {
                try await stores.progress.save(state: CardState(
                    item: row.id, status: .review, due: start.addingTimeInterval(30 * 86_400)
                ))
            }
            stores.clock.now = start

            // Character study never touches word progress or the word allowance.
            let engine = stores.engine()
            try await engine.start(kind: .character)
            try await drain(engine)
            let wordStates = try await stores.progress.states(kind: .word)
            XCTAssertTrue(wordStates.isEmpty)
            let characterStates = try await stores.progress.states(kind: .character)
            let charactersToday = try await stores.progress.newCardsIntroduced(kind: .character, on: start)

            let summary = try await engine.summary(kind: .word)
            XCTAssertFalse(summary.isLocked)
            XCTAssertEqual(summary.newAvailable, 3)
            try await engine.start(kind: .word)
            let first = try await engine.next()
            XCTAssertEqual(first, .introduce(words[0]))

            // Resume, then quiz a word marked known.
            let resumed = stores.engine()
            try await resumed.start(kind: .word)
            try await resumed.markKnown(item: words[4])
            var transcript = try await drain(resumed)
            XCTAssertEqual(transcript.first, .introduce(words[0]))
            XCTAssertTrue(transcript.contains(.quiz(words[4])))
            XCTAssertEqual(introductions(transcript).map(\.id), [words[0], words[1]].map(\.id))

            stores.clock.advance(by: 30 * 86_400)
            try await resumed.start(kind: .word, newCards: false)
            let reviews = try await drain(resumed)
            let reviewed = reviews.compactMap { step -> ItemID? in
                if case let .quiz(item) = step { return item.id }
                return nil
            }
            XCTAssertEqual(reviewed.count, reviews.count)
            XCTAssertEqual(Set(reviewed), Set([words[0], words[1], words[4]].map(\.id)))

            // A real category session introduces its own most frequent words.
            try await resumed.start(kind: .word, scope: foodScope)
            let scoped = try await drain(resumed)
            XCTAssertEqual(introductions(scoped), food)
            transcript += reviews + scoped

            // Word study never touches character progress or the character allowance.
            let charactersAfter = try await stores.progress.states(kind: .character)
            XCTAssertEqual(charactersAfter, characterStates)
            let charactersTodayAfter = try await stores.progress.newCardsIntroduced(kind: .character, on: start)
            XCTAssertEqual(charactersTodayAfter, charactersToday)

            if let reference {
                XCTAssertEqual(transcript, reference, "history \(historyCount)")
            } else {
                reference = transcript
            }
        }
    }

    func testScopedSessionsShareLimitAndPreviouslyIntroducedWordIgnoresLock() async throws {
        let stores = try stores()
        let engine = stores.engine()
        let first = try item(stores, "我们", kind: .word)
        let second = try item(stores, "什么", kind: .word)
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 1))
        try await engine.start(kind: .word, scope: .cards([first.id]))
        let category = try await drain(engine)
        XCTAssertEqual(category, [.introduce(first), .quiz(first)])

        try await engine.start(kind: .word, scope: .cards([second.id]))
        let atLimit = try await drain(engine)
        XCTAssertTrue(atLimit.isEmpty)
        let introduced = try await stores.progress.introducedCharacterIDs()
        XCTAssertTrue(introduced.isEmpty)

        let saved = try await stores.progress.state(for: first.id)
        stores.clock.now = try XCTUnwrap(saved?.due)
        // Reviews only on the later day, so the second scope has nothing to introduce.
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 0))
        try await engine.start(kind: .word, scope: .cards([second.id]))
        let excluded = try await drain(engine)
        XCTAssertTrue(excluded.isEmpty)
        try await engine.start(kind: .word)
        let ordinary = try await drain(engine)
        XCTAssertEqual(ordinary, [.quiz(first)])
    }

    func testChangingScopePreservesPendingQuizWithoutLeakingIt() async throws {
        let stores = try stores()
        let engine = stores.engine()
        let first = try item(stores, "我们", kind: .word)
        let second = try item(stores, "什么", kind: .word)
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 2))
        try await engine.start(kind: .word, scope: .cards([first.id]))
        let firstStep = try await engine.next()
        XCTAssertEqual(firstStep, .introduce(first))

        try await engine.start(kind: .word, scope: .cards([second.id]))
        let nextScope = try await drain(engine)
        XCTAssertEqual(nextScope, [.introduce(second), .quiz(second)])
        try await engine.start(kind: .word)
        let ordinary = try await drain(engine)
        XCTAssertEqual(ordinary, [.quiz(first)])
    }

    func testResumedQuizRejectsStaleAndDuplicateCommits() async throws {
        let stores = try stores()
        let card = try item(stores, "你")
        let scope = SessionScope.cards([card.id])
        let first = stores.engine()
        try await first.start(kind: .character, scope: scope)
        let intro = try await first.next()
        XCTAssertEqual(intro, .introduce(card))
        let quiz = try await first.next()
        XCTAssertEqual(quiz, .quiz(card))

        let resumed = stores.engine()
        try await resumed.start(kind: .character, scope: scope)
        let restored = try await resumed.next()
        XCTAssertEqual(restored, quiz)
        do {
            try await commit(first, card, rating: .easy)
            XCTFail("A superseded session committed")
        } catch let error as SessionEngineError {
            XCTAssertEqual(error, .sessionChanged)
        }
        try await commit(resumed, card, rating: .easy)
        do {
            try await commit(resumed, card, rating: .easy)
            XCTFail("A quiz committed twice")
        } catch let error as SessionEngineError {
            XCTAssertEqual(error, .quizNotPresented(card.id))
        }
        let reviews = try await stores.reviews()
        XCTAssertEqual(reviews.map(\.item), [card.id])
    }

    func testGradingUsesFixturePronunciationsGlossesAndDefaultMapping() async throws {
        let stores = try stores()
        let engine = stores.engine()
        let garbage = try item(stores, "垃圾", kind: .word)
        let correct = await engine.answer(item: garbage, pinyin: "le4 se4", meaning: "trash")
        XCTAssertEqual(correct.pinyin, .correct)
        XCTAssertEqual(correct.meaning, .correct)
        XCTAssertNotNil(correct.note)
        XCTAssertEqual(correct.rating, .good)

        let partial = await engine.answer(item: garbage, pinyin: "la1 ji1", meaning: "household trash")
        XCTAssertEqual(partial.meaning, .partial)
        XCTAssertEqual(partial.rating, .hard)
        let wrong = await engine.answer(item: garbage, pinyin: "peng2 you3", meaning: "trash")
        XCTAssertEqual(wrong.rating, .again)

        let shi = try item(stores, "是")
        let accent = try XCTUnwrap(shi.variants(.southern).first)
        let gloss = try XCTUnwrap(shi.glosses.first?.text)
        let accentVerdict = await engine.answer(item: shi, pinyin: accent.pinyin, meaning: gloss)
        XCTAssertEqual(accentVerdict.pinyin, .wrong)
        XCTAssertEqual(accentVerdict.rating, .again)
    }

    func testSelfGradesPersistChosenRatingAndScheduleTheCard() async throws {
        let days: [Rating: TimeInterval] = [.again: 0, .hard: 1, .good: 3, .easy: 7]
        let dues: [Rating: String] = [
            .hard: "2026-12-15T23:00:00Z", .good: "2026-12-17T23:00:00Z", .easy: "2026-12-21T23:00:00Z",
        ]
        for rating in Rating.allCases {
            let stores = try stores()
            let engine = stores.engine()
            let card = try item(stores, "你")
            let scope = SessionScope.cards([card.id])
            try await engine.start(kind: .character, scope: scope)
            let intro = try await engine.next()
            XCTAssertEqual(intro, .introduce(card))
            let quiz = try await engine.next()
            XCTAssertEqual(quiz, .quiz(card))

            // Switching to self-grading must discard even answers already checked on this quiz.
            _ = await engine.answer(item: card, pinyin: "ni3", meaning: "you")
            let before = try await stores.progress.state(for: card.id)
            let now = stores.clock.now
            var expected = FSRS().next(state: try XCTUnwrap(before), rating: rating, now: now)
            expected.due = try dues[rating].map { try date($0) } ?? now
            expected.step = 0
            if rating == .again { expected.status = .learning }
            let intervals = try await engine.gradeIntervals(for: card)
            XCTAssertEqual(intervals[rating], days[rating].map { $0 * 86_400 }, "\(rating)")
            try await engine.selfGrade(rating)

            let reviews = try await stores.reviews()
            XCTAssertEqual(reviews.count, 1, "\(rating)")
            let log = try XCTUnwrap(reviews.first)
            XCTAssertEqual(log.rating, rating)
            XCTAssertEqual(log.pinyinInput, "")
            XCTAssertEqual(log.meaningInput, "")
            XCTAssertEqual(log.pinyinVerdict, .selfRated)
            XCTAssertEqual(log.meaningVerdict, .selfRated)
            XCTAssertFalse(log.overridden)
            XCTAssertEqual(log.stateBefore, before)
            XCTAssertEqual(log.stateAfter, expected)
            let saved = try await stores.progress.state(for: card.id)
            XCTAssertEqual(saved, expected, "\(rating)")

            let resumed = stores.engine()
            try await resumed.start(kind: .character, scope: scope)
            let progress = await resumed.sessionProgress()
            // Only a miss leaves something to resume.
            XCTAssertEqual(progress.total, rating == .again ? 1 : 0)
            XCTAssertEqual(progress.done, 0)
            XCTAssertEqual(progress.again, rating == .again ? 1 : 0)
            if rating == .again {
                let retry = try await resumed.next()
                XCTAssertEqual(retry, .quiz(card))
            }
        }
    }

    private func date(_ iso: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: iso))
    }

    func testSelfGradeRefusesIntroduction() async throws {
        let stores = try stores()
        let engine = stores.engine()
        let card = try item(stores, "你")
        try await engine.start(kind: .character, scope: .cards([card.id]))
        let intro = try await engine.next()
        XCTAssertEqual(intro, .introduce(card))
        do {
            try await engine.selfGrade(.easy)
            XCTFail("An introduction was graded")
        } catch let error as SessionEngineError {
            XCTAssertEqual(error, .quizNotPresented(card.id))
        }
        let reviews = try await stores.reviews()
        XCTAssertTrue(reviews.isEmpty)
    }

    func testMarkKnownOverrideAndFlagPersistAcrossDatabaseReopen() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("progress.sqlite").path
        let stores = try stores(path: path)
        let card = try item(stores, "你")
        let scope = SessionScope.cards([card.id])
        try await stores.engine().markKnown(item: card)
        let reopened = try self.stores(path: path)
        let engine = reopened.engine()
        let queuedBeforeStart = try await engine.isKnownQueued(card.id)
        XCTAssertTrue(queuedBeforeStart)
        let flaggedBefore = try await reopened.progress.isFlagged(card.id)
        XCTAssertFalse(flaggedBefore)
        try await engine.start(kind: .character, scope: scope)
        let queuedInRun = try await engine.isKnownQueued(card.id)
        XCTAssertTrue(queuedInRun)
        let quiz = try await engine.next()
        XCTAssertEqual(quiz, .quiz(card))
        let verdict = await engine.answer(item: card, pinyin: "ni3", meaning: "")
        XCTAssertEqual(verdict.rating, .again)
        reopened.clock.advance(by: 2)
        try await engine.commit(item: card, verdict: verdict, rating: .good, overridden: true)
        try await reopened.progress.flag(card.id, reason: "Check gloss")
        let complete = try await engine.next()
        XCTAssertNil(complete)

        let relaunch = try self.stores(path: path)
        let rows = try await relaunch.reviews()
        let log = try XCTUnwrap(rows.first)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(log.rating, .good)
        XCTAssertTrue(log.overridden)
        XCTAssertEqual(log.pinyinInput, "ni3")
        XCTAssertEqual(log.meaningInput, "")
        XCTAssertEqual(log.meaningVerdict, .wrong)
        XCTAssertEqual(log.elapsedMS, 2_000)
        var expected = FSRS().next(state: nil, item: card.id, rating: .good, now: reopened.clock.now)
        expected.due = try date("2026-12-17T23:00:00Z")
        XCTAssertEqual(log.stateAfter, expected)
        let saved = try await relaunch.progress.state(for: card.id)
        XCTAssertEqual(saved, expected)
        let database = try DatabaseQueue(path: path)
        let flags = try await database.read { db in
            try String.fetchAll(db, sql: "SELECT reason FROM flag WHERE item_kind = ? AND item_key = ?",
                                arguments: [card.id.kind, card.id.key])
        }
        XCTAssertEqual(flags, ["Check gloss"])
        let flagged = try await relaunch.progress.isFlagged(card.id)
        XCTAssertTrue(flagged)
        let queuedAfterQuiz = try await relaunch.engine().isKnownQueued(card.id)
        XCTAssertFalse(queuedAfterQuiz)
    }

    func testCheckpointSavedWithWordLockFlagResumesInSameScope() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("progress.sqlite").path
        let stores = try stores(path: path)
        let first = try item(stores, "我们", kind: .word)
        let second = try item(stores, "什么", kind: .word)
        let scope = SessionScope.cards([first.id, second.id])
        let engine = stores.engine()
        try await engine.start(kind: .word, scope: scope)
        let intro = try await engine.next()
        XCTAssertEqual(intro, .introduce(first))
        let before = await engine.sessionProgress()

        // Older builds stored the scope with a word lock flag.
        let database = try DatabaseQueue(path: path)
        try await database.write { db in
            let payload = try XCTUnwrap(Data.fetchOne(
                db, sql: "SELECT payload FROM session_checkpoint WHERE item_kind = ?", arguments: [ItemKind.word]
            ))
            var checkpoint = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
            var tally = try XCTUnwrap(checkpoint["tally"] as? [String: Any])
            tally["ignoresWordLock"] = true
            checkpoint["tally"] = tally
            try db.execute(sql: "UPDATE session_checkpoint SET payload = ? WHERE item_kind = ?",
                           arguments: [JSONSerialization.data(withJSONObject: checkpoint), ItemKind.word])
        }

        let resumed = try self.stores(path: path).engine()
        try await resumed.start(kind: .word, scope: scope)
        let progress = await resumed.sessionProgress()
        XCTAssertEqual(progress.total, before.total)
        let steps = try await drain(resumed)
        XCTAssertEqual(steps.first, .introduce(first))
        XCTAssertEqual(introductions(steps), [first, second])
    }

    func testFailedReviewInsertKeepsCardAndQuizCheckpoint() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("progress.sqlite").path
        let stores = try stores(path: path)
        let card = try item(stores, "你")
        let scope = SessionScope.cards([card.id])
        let engine = stores.engine()
        try await engine.start(kind: .character, scope: scope)
        let intro = try await engine.next()
        XCTAssertEqual(intro, .introduce(card))
        let quiz = try await engine.next()
        XCTAssertEqual(quiz, .quiz(card))
        let before = try await stores.progress.state(for: card.id)

        let database = try DatabaseQueue(path: path)
        try await database.write { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_review BEFORE INSERT ON review_log
                BEGIN
                    SELECT RAISE(ABORT, 'reject review');
                END
                """)
        }
        do {
            try await commit(engine, card, rating: .easy)
            XCTFail("The review insert should fail")
        } catch is DatabaseError {}
        let rolledBack = try await stores.progress.state(for: card.id)
        XCTAssertEqual(rolledBack, before)

        try await database.write { db in try db.execute(sql: "DROP TRIGGER reject_review") }
        let reopened = try self.stores(path: path)
        let resumed = reopened.engine()
        try await resumed.start(kind: .character, scope: scope)
        let restored = try await resumed.next()
        XCTAssertEqual(restored, quiz)
        try await commit(resumed, card, rating: .easy)
        let reviews = try await reopened.reviews()
        XCTAssertEqual(reviews.map(\.item), [card.id])
    }

    /// The study zone (Auckland) differs from the device and leaves DST on 2027-04-04.
    func testPassesFollowStudyCalendarDaysAcrossDSTAndRestart() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Pacific/Auckland"))
        for (rating, days): (Rating, Int) in [(.hard, 1), (.good, 3), (.easy, 7)] {
            let directory = try scratchDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let path = directory.appendingPathComponent("progress.sqlite").path
            let clock = TestClock(now: try date("2027-04-02T08:00:00Z"))
            let content = try stores().content
            let card = try XCTUnwrap(content.item(ItemID(kind: .character, key: "你")))
            let scope = SessionScope.cards([card.id])
            func open() throws -> Stores {
                Stores(clock: clock, content: content,
                       progress: try ProgressStore(path: path, clock: clock, calendar: calendar))
            }
            func grade(_ rating: Rating) async throws -> CardState {
                let stores = try open()
                let engine = stores.engine()
                try await engine.start(kind: .character, scope: scope)
                var step = try await engine.next()
                if case .introduce? = step { step = try await engine.next() }
                XCTAssertEqual(step, .quiz(card))
                try await engine.selfGrade(rating)
                let state = try await stores.progress.state(for: card.id)
                return try XCTUnwrap(state)
            }
            func assertHidden(at iso: String) async throws {
                clock.now = try date(iso)
                for newCards in [true, false] {
                    let engine = try open().engine()
                    try await engine.start(kind: .character, scope: scope, newCards: newCards)
                    let step = try await engine.next()
                    XCTAssertNil(step, iso)
                }
            }

            let missed = try await grade(.again)
            XCTAssertEqual(missed.due, clock.now)
            try await DatabaseQueue(path: path).write { db in try db.execute(sql: "DELETE FROM session_checkpoint") }
            let first = try await grade(rating)
            let midnight = calendar.startOfDay(for: clock.now)
            let expected = try XCTUnwrap(calendar.date(byAdding: .day, value: days, to: midnight))
            XCTAssertEqual(first.due, expected, "\(rating)")
            let backup = try await open().progress.exportJSON()
            let restoredPath = directory.appendingPathComponent("restored.sqlite").path
            let restored = try ProgressStore(path: restoredPath, clock: clock, calendar: calendar)
            _ = try await restored.replaceProgress(with: backup)
            for candidatePath in [path, restoredPath] {
                let reopened = try ProgressStore(path: candidatePath, clock: clock, calendar: calendar)
                let saved = try await reopened.state(for: card.id)
                XCTAssertEqual(saved?.due, expected)
                clock.now = try XCTUnwrap(calendar.date(byAdding: .minute, value: -1, to: expected))
                for newCards in [true, false] {
                    let engine = Stores(clock: clock, content: content, progress: reopened).engine()
                    try await engine.start(kind: .character, scope: scope, newCards: newCards)
                    let hidden = try await engine.next()
                    XCTAssertNil(hidden, "\(rating) \(newCards)")
                }
                clock.now = expected
                for newCards in [true, false] {
                    let engine = Stores(clock: clock, content: content, progress: reopened).engine()
                    try await engine.start(kind: .character, scope: scope, newCards: newCards)
                    let eligible = try await engine.next()
                    XCTAssertEqual(eligible, .quiz(card), "\(rating) \(newCards)")
                }
            }
            clock.now = first.due
            let second = try await grade(.good)
            XCTAssertGreaterThan(second.stability, first.stability)
            XCTAssertGreaterThan(second.due, first.due)
            clock.now = try XCTUnwrap(calendar.date(byAdding: .minute, value: -1, to: second.due))
            let hiddenTime = clock.now
            let formatter = ISO8601DateFormatter()
            try await assertHidden(at: formatter.string(from: hiddenTime))
        }
    }

    func testHardHardGoodOnDistinctDaysKeepsMemoryPositiveAndRecoversALapse() async throws {
        let stores = try stores()
        let engine = stores.engine()
        let card = try item(stores, "你")
        let scope = SessionScope.cards([card.id])
        var previous: CardState?
        for rating: Rating in [.hard, .hard, .good, .again, .hard] {
            try await engine.start(kind: .character, scope: scope)
            var step = try await engine.next()
            if case .introduce? = step { step = try await engine.next() }
            XCTAssertEqual(step, .quiz(card))
            try await engine.selfGrade(rating)
            let saved = try await stores.progress.state(for: card.id)
            let state = try XCTUnwrap(saved)
            XCTAssertEqual(state.status, rating == .again ? .lapsed : .review, "\(rating)")
            XCTAssertGreaterThan(state.stability, 0)
            if rating != .again {
                XCTAssertGreaterThan(state.due, stores.clock.now)
                stores.clock.now = state.due
            }
            previous = state
        }
        XCTAssertEqual(previous?.lapses, 1)
    }

    /// Answers one card on each due date, Good after the first answer, until it is learned.
    func testDaysUntilLearnedAndSuggestedGrades() async throws {
        struct Answer: Equatable {
            let day: Int
            let suggested: Rating
        }
        let paths: [(first: Rating, answers: [Answer])] = [
            (.good, [.init(day: 0, suggested: .good), .init(day: 3, suggested: .good), .init(day: 11, suggested: .easy)]),
            (.easy, [.init(day: 0, suggested: .good), .init(day: 7, suggested: .easy)]),
            (.again, [.init(day: 0, suggested: .good), .init(day: 0, suggested: .hard), .init(day: 3, suggested: .good),
                      .init(day: 9, suggested: .good), .init(day: 21, suggested: .easy)]),
        ]
        for (first, expected) in paths {
            let stores = try stores()
            let engine = stores.engine()
            let card = try item(stores, "你")
            let calendar = CalendarReviews(calendar: stores.progress.calendar)
            let opened = stores.clock.now
            var answers: [Answer] = []
            var status = CardStatus.new
            while status != .learned, answers.count < 10 {
                try await engine.start(kind: .character, scope: .cards([card.id]))
                var step = try await engine.next()
                if case .introduce? = step { step = try await engine.next() }
                XCTAssertEqual(step, .quiz(card))
                let suggested = try await engine.suggestedRating(for: card)
                answers.append(.init(day: calendar.scheduledDays(from: opened, to: stores.clock.now), suggested: suggested))
                try await engine.selfGrade(answers.count == 1 ? first : .good)
                let saved = try await stores.progress.state(for: card.id)
                let state = try XCTUnwrap(saved)
                status = state.status
                stores.clock.now = max(stores.clock.now, state.due)
            }
            XCTAssertEqual(answers, expected, "First answer \(first)")
            XCTAssertEqual(status, .learned)
        }
    }

    /// Older builds queued a minute step after misses and passes alike, without an index on the log.
    func testLegacyCheckpointKeepsEachMissAsOneRetryAndDropsFuturePasses() async throws {
        // The mode that saved the checkpoint, then the mode opened after the upgrade.
        for (savedBy, newCards) in [(true, true), (false, false), (true, false)] {
            let directory = try scratchDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let path = directory.appendingPathComponent("progress.sqlite").path
            let stores = try stores(path: path)
            let now = stores.clock.now
            let cards = [try item(stores, "你"), try item(stores, "有")]
            let scope = SessionScope.cards(Set(cards.map(\.id)))
            var states: [CardState] = []
            for (card, rating) in zip(cards, [Rating.again, .good]) {
                let before = CardState(item: card.id, status: .learning, due: now)
                var after = before
                after.reps = 1
                after.lastReview = now
                after.due = now.addingTimeInterval(rating == .again ? 60 : 600)
                states.append(after)
                try await stores.progress.save(state: after, log: ReviewLog(
                    reviewedAt: now, rating: rating, pinyinInput: "", meaningInput: "",
                    pinyinVerdict: .selfRated, meaningVerdict: .selfRated, overridden: false,
                    elapsedMS: 0, stateBefore: before, stateAfter: after
                ))
            }
            let followUps: [[String: Any]] = try states.map { state in
                let id = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state.item))
                return ["id": id, "timing": ["at": ["_0": state.due.timeIntervalSinceReferenceDate]],
                        "retriedSteps": [state.step]]
            }
            let payload = try JSONSerialization.data(withJSONObject: [
                "revision": UUID().uuidString, "shown": 2, "followUps": followUps, "known": [Any](),
            ])
            try stores.progress.saveSessionCheckpoint(
                kind: .character, newCards: savedBy, replacing: nil, with: payload, update: nil
            )
            let database = try DatabaseQueue(path: path)
            try await database.write { db in
                try db.execute(sql: "DROP INDEX review_log_item_history")
                try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v5'")
            }

            try await stores.progress.flag(cards[0].id, reason: "Legacy flag")
            let backup = try await stores.progress.exportJSON()
            let originalReviews = try await stores.reviews()
            for mode in [true, false] {
                let restoredPath = directory.appendingPathComponent("restore-\(mode).sqlite").path
                let fresh = try self.stores(path: restoredPath)
                _ = try await fresh.progress.replaceProgress(with: backup)
                let restored = try self.stores(path: restoredPath)
                for (card, state) in zip(cards, states) {
                    let saved = try await restored.progress.state(for: card.id)
                    XCTAssertEqual(saved, state)
                }
                let reviews = try await restored.reviews()
                XCTAssertEqual(reviews, originalReviews)
                let counts = try await restored.progress.backupCounts()
                XCTAssertEqual(counts.flags, 1)
                let engine = restored.engine()
                try await engine.start(kind: .character, scope: scope, newCards: mode)
                let steps = try await drain(engine)
                XCTAssertEqual(steps, [.quiz(cards[0])], "Restored mode \(mode)")
            }

            let upgraded = try self.stores(path: path)
            let engine = upgraded.engine()
            let summary = try await engine.summary(kind: .character, scope: scope)
            XCTAssertEqual(summary.reviewOnly, 1, "The delayed miss is ready")
            try await engine.start(kind: .character, scope: scope, newCards: newCards)
            for (card, state) in zip(cards, states) {
                let saved = try await upgraded.progress.state(for: card.id)
                XCTAssertEqual(saved, state, "Upgrade keeps due dates")
            }
            let steps = try await drain(engine)
            XCTAssertEqual(steps, [.quiz(cards[0])], "newCards \(newCards)")
            let plan = try await DatabaseQueue(path: path).read { db in
                try Row.fetchAll(db, sql: """
                    EXPLAIN QUERY PLAN SELECT reviewed_at, rating FROM review_log
                    WHERE item_kind = 'character' AND item_key = 'x' ORDER BY reviewed_at, id
                    """).map { String.fromDatabaseValue($0["detail"]) ?? "" }
            }
            XCTAssertTrue(plan.contains { $0.contains("review_log_item_history") }, "\(plan)")
            XCTAssertFalse(plan.contains { $0.contains("TEMP B-TREE") }, "\(plan)")
        }
    }

    func testMissRepeatedInReviewOnlyStaysARetryInTheSuspendedSession() async throws {
        let stores = try stores()
        let engine = stores.engine()
        let cards = [try item(stores, "你"), try item(stores, "有")]
        let scope = SessionScope.cards(Set(cards.map(\.id)))
        func missNext(newCards: Bool) async throws -> Item {
            try await engine.start(kind: .character, scope: scope, newCards: newCards)
            while let step = try await engine.next() {
                if case let .quiz(card) = step {
                    try await commit(engine, card, rating: .again)
                    return card
                }
            }
            return try XCTUnwrap(nil, "Expected a quiz")
        }

        let missed = try await missNext(newCards: true)
        stores.clock.now.addTimeInterval(60)
        let reviewed = try await missNext(newCards: false)
        XCTAssertEqual(reviewed, missed)

        try await engine.start(kind: .character, scope: scope)
        var retried = false
        while !retried, let step = try await engine.next() {
            guard case let .quiz(card) = step else { continue }
            if card == missed {
                retried = await engine.isRetryAfterMistake
                XCTAssertTrue(retried, "The suspended session still shows the previous mistake")
            }
            try await commit(engine, card, rating: .good)
        }
        XCTAssertTrue(retried)
    }

    func testTransitionsForEveryStatusAndRating() async throws {
        let table: [(CardStatus, [CardStatus])] = [
            (.new, [.learning, .review, .review, .review]),
            (.learning, [.learning, .review, .review, .review]),
            (.review, [.lapsed, .review, .review, .review]),
            (.learned, [.lapsed, .learned, .learned, .learned]),
            (.lapsed, [.lapsed, .review, .review, .review]),
        ]
        for (prior, outcomes) in table {
            for (rating, status) in zip(Rating.allCases, outcomes) {
                let stores = try stores()
                let card = try item(stores, "你")
                let scheduler = FSRS()
                let now = stores.clock.now
                var state = CardState(item: card.id, status: prior, due: now)
                switch prior {
                case .new, .learning:
                    break
                case .review, .lapsed:
                    state = scheduler.next(state: nil, item: card.id, rating: .good, now: now)
                case .learned:
                    for _ in 0..<8 {
                        state = scheduler.next(state: state, rating: .easy, now: state.due)
                    }
                    stores.clock.now = state.due
                }
                state.status = prior
                state.due = stores.clock.now
                if prior != .new {
                    try await stores.progress.save(state: state)
                }

                let engine = stores.engine()
                try await engine.start(kind: .character, scope: .cards([card.id]))
                if prior == .new {
                    let intro = try await engine.next()
                    XCTAssertEqual(intro, .introduce(card))
                }
                let quiz = try await engine.next()
                XCTAssertEqual(quiz, .quiz(card))
                try await commit(engine, card, rating: rating)
                let updated = try await stores.progress.state(for: card.id)
                let context = "\(prior) / \(rating)"
                XCTAssertEqual(updated?.status, status, context)
                XCTAssertEqual(updated?.step, 0, context)
                XCTAssertEqual(updated?.reps, state.reps + 1, context)
                let lapsed = (prior == .review || prior == .learned) && rating == .again
                XCTAssertEqual(updated?.lapses, state.lapses + (lapsed ? 1 : 0), context)
            }
        }
    }

    func testThirtyDaysEndsEverySessionAndProducesLearnedCards() async throws {
        let stores = try stores(contentURL: repo.appendingPathComponent("Content/content.sqlite"))
        let engine = stores.engine()
        for day in 1...30 {
            try await engine.start(kind: .character)
            let steps = try await drain(engine, rating: .good)
            XCTAssertEqual(introductions(steps).map(\.rank), Array(((day - 1) * 10 + 1)...(day * 10)))
            let count = try await stores.progress.newCardsIntroduced(kind: .character, on: stores.clock.now)
            XCTAssertEqual(count, 10)
            stores.clock.advance(by: 86_400)
        }
        let summary = try await engine.summary(kind: .character)
        XCTAssertGreaterThan(summary.learned, 0)
    }
}
