import Foundation
import GRDB
import XCTest
@testable import HanziKit

@MainActor
final class ProgressStoreTests: XCTestCase {
    // These keys are sampled from tools/tests/fixtures/rank/cedict_matched.txt.
    private let ni = ItemID(kind: .character, key: "你")
    private let hao = ItemID(kind: .character, key: "好")
    private let shi = ItemID(kind: .character, key: "是")
    private let women = ItemID(kind: .word, key: "我们")
    private let pengyou = ItemID(kind: .word, key: "朋友")
    private let now = Date(timeIntervalSinceReferenceDate: 787_320_000.123456)

    func testSaveAndLoadCardState() async throws {
        let store = try ProgressStore()
        let missing = try await store.state(for: ni)
        XCTAssertNil(missing)

        let state = CardState(
            item: ni, status: .lapsed, stability: 3.21, difficulty: 4.56,
            due: now.addingTimeInterval(60), lastReview: now, reps: 7, lapses: 2, step: 1
        )
        let word = CardState(item: women)
        try await store.save(state: state)
        try await store.save(state: word)
        let loaded = try await store.state(for: ni)
        let words = try await store.states(kind: .word)
        XCTAssertEqual(loaded, state)
        XCTAssertEqual(words, [word])
    }

    func testDueCardsOrderAndLimit() async throws {
        let store = try ProgressStore()
        let overdue = CardState(item: ni, status: .lapsed, due: now.addingTimeInterval(-60))
        let due = CardState(item: hao, status: .learning, due: now)
        let future = CardState(item: shi, status: .review, due: now.addingTimeInterval(1))
        let new = CardState(item: ItemID(kind: .character, key: "我"))
        let word = CardState(item: women, status: .learned, due: now.addingTimeInterval(-120))
        for state in [future, due, new, word, overdue] {
            try await store.save(state: state)
        }

        let availableIDs: Set<ItemID> = [ni, hao, shi, new.item, women]
        let cards = try await store.dueCards(kind: .character, now: now, limit: 10, availableIDs: availableIDs)
        let limited = try await store.dueCards(kind: .character, now: now, limit: 1, availableIDs: availableIDs)
        let zero = try await store.dueCards(kind: .character, now: now, limit: 0, availableIDs: availableIDs)
        XCTAssertEqual(cards, [overdue, due])
        XCTAssertEqual(limited, [overdue])
        XCTAssertEqual(zero, [])
    }

    func testCountsByKindAndStatus() async throws {
        let store = try ProgressStore()
        try await store.save(state: CardState(item: ni, status: .learning))
        try await store.save(state: CardState(item: hao, status: .learning))
        try await store.save(state: CardState(item: shi, status: .learned))
        try await store.save(state: CardState(item: women, status: .review))
        try await store.save(state: CardState(item: pengyou))

        let characters = try await store.counts(kind: .character)
        let words = try await store.counts(kind: .word)
        XCTAssertEqual(characters, [.new: 0, .learning: 2, .review: 0, .learned: 1, .lapsed: 0])
        XCTAssertEqual(words, [.new: 1, .learning: 0, .review: 1, .learned: 0, .lapsed: 0])
    }

    func testNewCardsCountAcrossLocalMidnight() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Paris"))
        let beforeMidnight = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 3, day: 28, hour: 23, minute: 59, second: 59
        )))
        let midnight = beforeMidnight.addingTimeInterval(1)
        let nextMidnight = midnight.addingTimeInterval(23 * 60 * 60)
        let clock = TestClock(now: beforeMidnight)
        let store = try ProgressStore(clock: clock, calendar: calendar)

        try await store.save(state: CardState(item: ni, status: .learning))
        try await store.save(state: CardState(item: shi))
        clock.advance(by: 1)
        try await store.save(state: CardState(item: ni, status: .review))
        try await store.save(state: CardState(item: hao, status: .learning))
        try await store.save(state: CardState(item: women, status: .learning))
        clock.now = nextMidnight
        try await store.save(state: CardState(item: shi, status: .learning))

        let priorDay = try await store.newCardsIntroduced(kind: .character, on: beforeMidnight)
        let today = try await store.newCardsIntroduced(kind: .character, on: midnight)
        let tomorrow = try await store.newCardsIntroduced(kind: .character, on: nextMidnight)
        let words = try await store.newCardsIntroduced(kind: .word, on: midnight)
        let introduced = try await store.introducedCharacterIDs()
        XCTAssertEqual(priorDay, 1)
        XCTAssertEqual(today, 1)
        XCTAssertEqual(tomorrow, 1)
        XCTAssertEqual(words, 1)
        XCTAssertEqual(introduced, [ni, hao, shi])
    }

    func testExportAndImportReproduceAllStatesAndReviews() async throws {
        let clock = TestClock(now: now)
        let source = try ProgressStore(clock: clock)
        let restored = try ProgressStore()
        let settings = UserSettings(newCharactersPerDay: 14, displayLangs: [.es, .en], enabledVarieties: [.erhua])
        let learning = CardState(item: ni, status: .learning, due: now.addingTimeInterval(60), lastReview: now, reps: 1)
        let reviewed = CardState(item: ni, status: .review, stability: 2, difficulty: 4, due: now.addingTimeInterval(172_800), lastReview: now, reps: 2)
        let word = CardState(item: pengyou, status: .lapsed, stability: 0.8, difficulty: 7, due: now, lastReview: now, reps: 3, lapses: 1)
        let first = niReview(before: nil, after: learning, overridden: false)
        let second = niReview(before: learning, after: reviewed, overridden: true)
        let third = ReviewLog(
            reviewedAt: now, rating: .again, pinyinInput: "péngyou", meaningInput: "family",
            pinyinVerdict: .correct, meaningVerdict: .wrong, overridden: false, elapsedMS: 5_024,
            stateBefore: CardState(item: pengyou, status: .review), stateAfter: word
        )
        try await source.save(settings: settings)
        try await source.save(state: learning, log: first)
        try await source.save(state: reviewed, log: second)
        try await source.save(state: word, log: third)
        try await source.save(state: CardState(item: hao))

        let json = try await source.exportJSON()
        let original = try JSONDecoder().decode(ProgressSnapshot.self, from: json)
        XCTAssertEqual(original.schemaVersion, 1)
        XCTAssertEqual(original.settings, settings)
        XCTAssertEqual(Set(original.cardStates.map(\.state)), [reviewed, word, CardState(item: hao)])
        XCTAssertEqual(original.reviewLog.map(\.log), [first, second, third])
        XCTAssertEqual(Set(original.reviewLog.map(\.id)).count, 3)

        try await restored.importJSON(json)
        let imported = try await snapshot(of: restored)
        let introduced = try await restored.newCardsIntroduced(kind: .character, on: now)
        XCTAssertEqual(imported, original)
        XCTAssertEqual(introduced, 1)

        try await restored.save(state: reviewed, log: second)
        let appended = try await snapshot(of: restored)
        XCTAssertEqual(Array(appended.reviewLog.dropLast()), original.reviewLog)
        XCTAssertGreaterThan(try XCTUnwrap(appended.reviewLog.last?.id), try XCTUnwrap(original.reviewLog.last?.id))
    }

    func testImportRejectsOtherSchemaVersions() async throws {
        let store = try ProgressStore()
        try await store.save(state: CardState(item: ni))
        let original = try await snapshot(of: store)
        do {
            try await store.importJSON(Data(#"{"schemaVersion":2}"#.utf8))
            XCTFail("Expected unsupported schema error")
        } catch let error as ProgressStoreError {
            XCTAssertEqual(error, .unsupportedSchemaVersion(2))
        }
        let after = try await snapshot(of: store)
        XCTAssertEqual(after, original)
    }

    func testConflictingImportRollsBackSettingsAndStates() async throws {
        let store = try ProgressStore()
        let state = CardState(item: ni, status: .learning, due: now)
        try await store.save(state: state, log: niReview(before: nil, after: state, overridden: false))
        let original = try await snapshot(of: store)

        let source = try ProgressStore()
        var update = state
        update.status = .review
        try await source.save(state: update, log: niReview(before: nil, after: update, overridden: true))
        try await source.save(settings: UserSettings(toneColours: false))
        let json = try await source.exportJSON()
        do {
            try await store.importJSON(json)
            XCTFail("Expected conflicting review ID to fail")
        } catch let error as DatabaseError {
            XCTAssertEqual(error.resultCode, .SQLITE_CONSTRAINT)
        }
        let after = try await snapshot(of: store)
        XCTAssertEqual(after, original)
    }

    func testFailedLogInsertRollsBackCardState() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("progress.sqlite").path
        let store = try ProgressStore(path: path)
        let existing = CardState(item: ni, status: .learning, due: now)
        try await store.save(state: existing)

        let dbQueue = try DatabaseQueue(path: path)
        try await dbQueue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_review BEFORE INSERT ON review_log
                BEGIN SELECT RAISE(ABORT, 'Review rejected'); END;
                """)
        }
        var updated = existing
        updated.status = .review
        updated.reps = 1
        do {
            try await store.save(state: updated, log: niReview(before: existing, after: updated, overridden: false))
            XCTFail("Expected the log insert to fail")
        } catch let error as DatabaseError {
            XCTAssertEqual(error.resultCode, .SQLITE_CONSTRAINT)
            XCTAssertEqual(error.message, "Review rejected")
        }
        let loaded = try await store.state(for: existing.item)
        let after = try await snapshot(of: store)
        XCTAssertEqual(loaded, existing)
        XCTAssertTrue(after.reviewLog.isEmpty)
    }

    func testReopeningDatabaseKeepsAlreadyKnownStateOverrideFlagAndSettings() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("progress.sqlite").path
        let clock = TestClock(now: now)
        let settings = UserSettings(
            toneColours: false, enabledVarieties: [.taiwan], desiredRetention: 0.85,
            typeAnswers: false, showPinyin: false, groupWords: false
        )
        let alreadyKnown = CardState(
            item: ni, status: .learned, stability: 26, difficulty: 3,
            due: now.addingTimeInterval(26 * 86_400), lastReview: now, reps: 1
        )
        let review = niReview(before: CardState(item: ni), after: alreadyKnown, overridden: true, rating: .easy)
        let reason = "Add 'you' as an accepted answer."
        do {
            let first = try ProgressStore(path: path, clock: clock)
            let defaults = try await first.loadSettings()
            XCTAssertEqual(defaults, UserSettings())
            try await first.save(settings: settings)
            try await first.save(state: alreadyKnown, log: review)
            try await first.flag(ni, reason: reason)
        }

        let reopened = try ProgressStore(path: path, clock: clock)
        let loaded = try await reopened.state(for: ni)
        let introduced = try await reopened.introducedCharacterIDs()
        let savedSettings = try await reopened.loadSettings()
        let history = try await snapshot(of: reopened)
        XCTAssertEqual(loaded, alreadyKnown)
        XCTAssertEqual(introduced, [ni])
        XCTAssertEqual(savedSettings, settings)
        XCTAssertEqual(history.reviewLog.map(\.log), [review])

        let inspection = try DatabaseQueue(path: path)
        let item = ni
        let flaggedAt = now.timeIntervalSinceReferenceDate
        try await inspection.read { db in
            let overridden = try Int.fetchAll(db, sql: "SELECT overridden FROM review_log")
            XCTAssertEqual(overridden, [1])
            let flags = try Row.fetchAll(db, sql: "SELECT * FROM flag")
            XCTAssertEqual(flags.count, 1)
            let flag = try XCTUnwrap(flags.first)
            XCTAssertEqual(flag["item_kind"] as String, item.kind.rawValue)
            XCTAssertEqual(flag["item_key"] as String, item.key)
            XCTAssertEqual(flag["created_at"] as Double, flaggedAt)
            XCTAssertEqual(flag["reason"] as String, reason)
        }
    }

    func testRemovedContentIsSkippedBeforeApplyingDueLimit() async throws {
        let store = try ProgressStore()
        let removed = CardState(item: women, status: .review, due: now.addingTimeInterval(-60))
        let available = CardState(item: pengyou, status: .learning, due: now)
        try await store.save(state: removed)
        try await store.save(state: available)
        let oldSession = try await store.dueCards(kind: .word, now: now, limit: 1, availableIDs: [women, pengyou])
        let rebuiltSession = try await store.dueCards(kind: .word, now: now, limit: 1, availableIDs: [pengyou])
        let emptySession = try await store.dueCards(kind: .word, now: now, limit: 1, availableIDs: [])
        let stored = try await store.state(for: women)
        XCTAssertEqual(oldSession, [removed])
        XCTAssertEqual(rebuiltSession, [available])
        XCTAssertTrue(emptySession.isEmpty)
        XCTAssertEqual(stored, removed)
    }

    func testApplicationDatabaseLocationAndBackupEligibility() throws {
        let applicationSupport = try XCTUnwrap(FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first)
        let productionURL = try ProgressStore.applicationDatabaseURL()
        XCTAssertEqual(productionURL.deletingLastPathComponent().deletingLastPathComponent(), applicationSupport)
        XCTAssertEqual(productionURL.lastPathComponent, "progress.sqlite")

        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sandbox = directory.appendingPathComponent("Application Support/Hanzi", isDirectory: true)
        let databaseURL = sandbox.appendingPathComponent(productionURL.lastPathComponent)
        let store = try ProgressStore.openApplicationDatabase(at: databaseURL)
        withExtendedLifetime(store) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: databaseURL.path))
        }
        for url in [sandbox, databaseURL] {
            let resources = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
            XCTAssertEqual(resources.isExcludedFromBackup, false)
        }
    }

    private func niReview(
        before: CardState?, after: CardState, overridden: Bool, rating: Rating = .good
    ) -> ReviewLog {
        ReviewLog(
            reviewedAt: now, rating: rating, pinyinInput: "nǐ", meaningInput: "you",
            pinyinVerdict: .correct, meaningVerdict: overridden ? .partial : .correct,
            overridden: overridden, elapsedMS: 3_271, stateBefore: before, stateAfter: after
        )
    }

    private func snapshot(of store: ProgressStore) async throws -> ProgressSnapshot {
        try await JSONDecoder().decode(ProgressSnapshot.self, from: store.exportJSON())
    }

    private func makeScratchDirectory() throws -> URL {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let directory = root.appendingPathComponent(".tmp", isDirectory: true)
            .appendingPathComponent("ANT-2511-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
