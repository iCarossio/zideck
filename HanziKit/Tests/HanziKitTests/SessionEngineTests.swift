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

        try await engine.start(kind: .character, scope: .cards([passed.id, missed.id], ignoreLock: false))
        var reviewed: Set<ItemID> = []
        for _ in 0..<4 {
            if case let .quiz(card)? = try await engine.next() {
                try await commit(engine, card, rating: card.id == passed.id ? .easy : .again)
                reviewed.insert(card.id)
            }
        }
        XCTAssertEqual(reviewed, [passed.id, missed.id])

        let scope = SessionScope.cards([passed.id, missed.id, untouched.id], ignoreLock: false)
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
            XCTAssertEqual(summary.reviewOnly, 5)
            try await engine.start(kind: kind, newCards: false)
            let planned = await engine.sessionProgress()
            XCTAssertEqual(planned.total, summary.reviewOnly)
            var presented: [ItemID] = []
            while let step = try await engine.next() {
                guard case let .quiz(card) = step else { return XCTFail("Expected a quiz") }
                presented.append(card.id)
                try await engine.selfGrade(.again)
                if presented.count > planned.total { return XCTFail("Repeated a future step") }
            }
            XCTAssertEqual(Set(presented), Set(ids.prefix(5)))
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
        try await reopened.start(kind: .character, scope: .cards([card.id], ignoreLock: false), newCards: false)
        let review = try await drain(reopened)
        XCTAssertEqual(review, [.quiz(card)])
        let completed = await reopened.sessionProgress()
        XCTAssertEqual(completed.done, 1)
        XCTAssertEqual(completed.total, 1)
        XCTAssertEqual(completed.reviewed, 1)
        XCTAssertEqual(try stores.progress.sessionProgress(kind: .character, now: now).checkpoint, study.checkpoint)

        try await reopened.start(kind: .character)
        let resumed = await reopened.sessionProgress()
        XCTAssertEqual(resumed.total, plan.total)
        XCTAssertEqual(resumed.introduced, plan.introduced)
        let introduction = try await reopened.next()
        XCTAssertEqual(introduction, .introduce(card))
        let knownQuiz = try await reopened.next()
        XCTAssertEqual(knownQuiz, .quiz(known))

        try await reopened.start(kind: .character, scope: .cards([knownID], ignoreLock: false), newCards: false)
        let knownReview = try await drain(reopened)
        XCTAssertEqual(knownReview, [.quiz(known)])
        try await reopened.start(kind: .character)
        let resumedKnownQuiz = try await reopened.next()
        XCTAssertEqual(resumedKnownQuiz, .quiz(known))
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
        try await intervening.start(kind: .character, scope: .cards([rank21.id], ignoreLock: false))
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
            (.quiz(a), .good, 3), (.quiz(b), .hard, 4), (.quiz(c), .easy, 5),
            (.quiz(a), .easy, 5)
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
        let stores = try stores()
        let engine = stores.engine()
        let card = try item(stores, "你")
        try await engine.start(kind: .character, scope: .cards([card.id], ignoreLock: false))
        let steps = try await drain(engine, rating: .again)
        XCTAssertEqual(steps, [.introduce(card), .quiz(card), .quiz(card)])
        let completed = await engine.sessionProgress()
        XCTAssertEqual(completed.done, 1)
        XCTAssertEqual(completed.total, 1)
        XCTAssertEqual(completed.reviewed, 2)
        XCTAssertEqual(completed.again, 2)
        let state = try await stores.progress.state(for: card.id)
        XCTAssertEqual(state?.status, .learning)
        XCTAssertEqual(state?.step, 0)
        XCTAssertEqual(state?.due, stores.clock.now.addingTimeInterval(60))
        try await engine.start(kind: .character, scope: .cards([card.id], ignoreLock: false))
        let beforeDue = try await drain(engine)
        XCTAssertTrue(beforeDue.isEmpty)
        let empty = await engine.sessionProgress()
        XCTAssertEqual(empty.total, 0)

        stores.clock.advance(by: 60)
        try await engine.start(kind: .character, scope: .cards([card.id], ignoreLock: false))
        let due = try await drain(engine)
        XCTAssertEqual(due, [.quiz(card)])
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
        for _ in 0..<34 {
            guard let step = try await engine.next() else { return XCTFail("Session ended early") }
            if case let .quiz(card) = step {
                attempts[card.rank, default: 0] += 1
                try await commit(engine, card, rating: card.rank <= 4 ? .again : .easy)
            }
        }
        let next = try await engine.next()
        XCTAssertNil(next)
        XCTAssertEqual((1...15).map { attempts[$0] ?? 0 }, [2, 2, 2, 2] + Array(repeating: 1, count: 11))
        let completed = await engine.sessionProgress()
        XCTAssertEqual(completed.done, 15)
        XCTAssertEqual(completed.total, 15)
        XCTAssertEqual(completed.introduced, 15)
        XCTAssertEqual(completed.reviewed, 19)
        XCTAssertEqual(completed.again, 8)
    }

    /// Only a card rated Again earlier in the session comes back flagged, and the flag survives a relaunch.
    func testRetryAfterMistakeFlagsOnlyACardMissedInThisSession() async throws {
        for (rating, flagged): (Rating, Bool) in [(.again, true), (.good, false)] {
            let stores = try stores()
            let engine = stores.engine()
            let card = try item(stores, "你")
            let scope = SessionScope.cards([card.id], ignoreLock: false)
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

    func testOneAndTenMinuteRetriesTakePriorityWhenTheirDelayElapses() async throws {
        for (rating, delay): (Rating, TimeInterval) in [(.again, 60), (.good, 600)] {
            let stores = try stores()
            let engine = stores.engine()
            try await engine.start(kind: .character)
            let first = try await engine.next()
            guard case let .introduce(card)? = first else { return XCTFail("Expected introduction") }
            for _ in 0..<3 {
                let step = try await engine.next()
                guard case .introduce? = step else { return XCTFail("Expected intervening introduction") }
            }
            let quiz = try await engine.next()
            XCTAssertEqual(quiz, .quiz(card))
            try await commit(engine, card, rating: rating)
            let state = try await stores.progress.state(for: card.id)
            XCTAssertEqual(state?.due, stores.clock.now.addingTimeInterval(delay))

            stores.clock.advance(by: delay - 1)
            guard case let .quiz(other)? = try await engine.next() else {
                return XCTFail("Expected a spaced quiz")
            }
            XCTAssertNotEqual(other.id, card.id)
            try await commit(engine, other, rating: .easy)

            stores.clock.advance(by: 1)
            let retry = try await engine.next()
            XCTAssertEqual(retry, .quiz(card))
            _ = try await drain(engine)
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
        XCTAssertGreaterThan(try XCTUnwrap(scheduled?.due), stores.clock.now)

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
        for (card, rating): (Item, Rating) in [(early, .easy), (again, .again), (middle, .easy), (good, .easy)] {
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
        XCTAssertEqual(state?.due, stores.clock.now.addingTimeInterval(60))
    }

    func testWordLockSkipsLockedRanksAndEventuallyUnlocksEveryWordCard() async throws {
        let stores = try stores()
        let engine = stores.engine()
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: stores.content.counts.wordCards))
        let words = stores.content.words(range: 1...Int.max)
        let later = try XCTUnwrap(words.dropFirst().first { $0.text == "知道" })
        try await engine.start(kind: .word)
        let initially = try await drain(engine)
        XCTAssertTrue(initially.isEmpty)

        let required = stores.content.characterIDs(ofWord: later.id)
        let one = try XCTUnwrap(required.first)
        XCTAssertGreaterThan(required.count, 1)
        try await stores.progress.save(state: CardState(item: one, status: .learning))
        try await engine.start(kind: .word)
        let partiallyUnlocked = try await drain(engine)
        XCTAssertFalse(introductions(partiallyUnlocked).contains { $0.id == later.id })

        for id in required.subtracting([one]) {
            try await stores.progress.save(state: CardState(item: id, status: .learning))
        }
        try await engine.start(kind: .word)
        let unlocked = try await drain(engine)
        let introducedWords = introductions(unlocked).map(\.id)
        XCTAssertTrue(introducedWords.contains(later.id))
        XCTAssertFalse(introducedWords.contains(try XCTUnwrap(words.first?.id)))

        for row in stores.content.characters(range: 1...Int.max) {
            try await stores.progress.save(state: CardState(item: row.id, status: .learning))
        }
        try await engine.start(kind: .word)
        let allUnlocked = try await drain(engine)
        let visited = introductions(partiallyUnlocked + unlocked + allUnlocked)
        XCTAssertEqual(Set(visited.map(\.id)), Set(words.map(\.id)))
        let summary = try await engine.summary(kind: .word)
        XCTAssertEqual(summary.total, stores.content.counts.wordCards)
        XCTAssertEqual(summary.newAvailable, 0)
    }

    func testScopedSessionsShareLimitAndPreviouslyIntroducedWordIgnoresLock() async throws {
        let stores = try stores()
        let engine = stores.engine()
        let first = try item(stores, "我们", kind: .word)
        let second = try item(stores, "什么", kind: .word)
        try await stores.progress.save(settings: UserSettings(newWordsPerDay: 1))
        try await engine.start(kind: .word, scope: .cards([first.id], ignoreLock: false))
        let locked = try await drain(engine)
        XCTAssertTrue(locked.isEmpty)

        try await engine.start(kind: .word, scope: .cards([first.id], ignoreLock: true))
        let category = try await drain(engine)
        XCTAssertEqual(category, [.introduce(first), .quiz(first)])

        try await engine.start(kind: .word, scope: .cards([second.id], ignoreLock: true))
        let atLimit = try await drain(engine)
        XCTAssertTrue(atLimit.isEmpty)
        let introduced = try await stores.progress.introducedCharacterIDs()
        XCTAssertTrue(introduced.isEmpty)

        let saved = try await stores.progress.state(for: first.id)
        stores.clock.now = try XCTUnwrap(saved?.due)
        try await engine.start(kind: .word, scope: .cards([second.id], ignoreLock: false))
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
        try await engine.start(kind: .word, scope: .cards([first.id], ignoreLock: true))
        let firstStep = try await engine.next()
        XCTAssertEqual(firstStep, .introduce(first))

        try await engine.start(kind: .word, scope: .cards([second.id], ignoreLock: true))
        let nextScope = try await drain(engine)
        XCTAssertEqual(nextScope, [.introduce(second), .quiz(second)])
        try await engine.start(kind: .word)
        let ordinary = try await drain(engine)
        XCTAssertEqual(ordinary, [.quiz(first)])
    }

    func testResumedQuizRejectsStaleAndDuplicateCommits() async throws {
        let stores = try stores()
        let card = try item(stores, "你")
        let scope = SessionScope.cards([card.id], ignoreLock: false)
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
        for rating in Rating.allCases {
            let stores = try stores()
            let engine = stores.engine()
            let card = try item(stores, "你")
            let scope = SessionScope.cards([card.id], ignoreLock: false)
            try await engine.start(kind: .character, scope: scope)
            let intro = try await engine.next()
            XCTAssertEqual(intro, .introduce(card))
            let quiz = try await engine.next()
            XCTAssertEqual(quiz, .quiz(card))

            // Switching to self-grading must discard even answers already checked on this quiz.
            _ = await engine.answer(item: card, pinyin: "ni3", meaning: "you")
            let before = try await stores.progress.state(for: card.id)
            let now = stores.clock.now
            let expected = LearningSteps().next(state: try XCTUnwrap(before), rating: rating, now: now)
            let intervals = try await engine.gradeIntervals(for: card)
            XCTAssertEqual(intervals[rating], expected.due.timeIntervalSince(now), "\(rating)")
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
            XCTAssertEqual(progress.total, 1)
            XCTAssertEqual(progress.done, rating == .again ? 0 : 1)
            XCTAssertEqual(progress.again, rating == .again ? 1 : 0)
            if rating == .again {
                let retry = try await resumed.next()
                XCTAssertEqual(retry, .quiz(card))
            }
        }
    }

    func testSelfGradeRefusesIntroduction() async throws {
        let stores = try stores()
        let engine = stores.engine()
        let card = try item(stores, "你")
        try await engine.start(kind: .character, scope: .cards([card.id], ignoreLock: false))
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
        let scope = SessionScope.cards([card.id], ignoreLock: false)
        try await stores.engine().markKnown(item: card)
        let reopened = try self.stores(path: path)
        let engine = reopened.engine()
        try await engine.start(kind: .character, scope: scope)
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
        let expected = FSRS().next(state: nil, item: card.id, rating: .easy, now: reopened.clock.now)
        XCTAssertEqual(log.stateAfter, expected)
        let saved = try await relaunch.progress.state(for: card.id)
        XCTAssertEqual(saved, expected)
        let database = try DatabaseQueue(path: path)
        let flags = try await database.read { db in
            try String.fetchAll(db, sql: "SELECT reason FROM flag WHERE item_kind = ? AND item_key = ?",
                                arguments: [card.id.kind, card.id.key])
        }
        XCTAssertEqual(flags, ["Check gloss"])
    }

    func testFailedReviewInsertKeepsCardAndQuizCheckpoint() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("progress.sqlite").path
        let stores = try stores(path: path)
        let card = try item(stores, "你")
        let scope = SessionScope.cards([card.id], ignoreLock: false)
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

    func testTransitionsForEveryStatusAndRating() async throws {
        let table: [(CardStatus, [(CardStatus, Int)])] = [
            (.new, [(.learning, 0), (.learning, 0), (.learning, 1), (.review, 0)]),
            (.learning, [(.learning, 0), (.learning, 0), (.learning, 1), (.review, 0)]),
            (.review, [(.lapsed, 0), (.review, 0), (.review, 0), (.review, 0)]),
            (.learned, [(.lapsed, 0), (.learned, 0), (.learned, 0), (.learned, 0)]),
            (.lapsed, [(.lapsed, 0), (.lapsed, 0), (.lapsed, 1), (.review, 0)]),
        ]
        for (prior, outcomes) in table {
            for (rating, (status, step)) in zip(Rating.allCases, outcomes) {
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
                try await engine.start(kind: .character, scope: .cards([card.id], ignoreLock: false))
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
                XCTAssertEqual(updated?.step, step, context)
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
