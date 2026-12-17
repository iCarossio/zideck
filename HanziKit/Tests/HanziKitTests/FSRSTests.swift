import Foundation
import XCTest
@testable import HanziKit

final class FSRSTests: XCTestCase {
    private static let tolerance: Double = 1e-4
    private static let secondsPerDay: TimeInterval = 86_400

    // MARK: - Reference vector schema

    private struct VectorFile: Decodable {
        let referencePackage: String
        let referenceVersion: String
        let algorithm: String
        let parameters: [Double]
        let desiredRetention: Double
        let maximumInterval: Int
        let enableFuzzing: Bool
        let learningStepsSeconds: [Int]
        let relearningStepsSeconds: [Int]
        let seed: Int
        let sequences: [VectorSequence]

        enum CodingKeys: String, CodingKey {
            case referencePackage = "reference_package"
            case referenceVersion = "reference_version"
            case algorithm
            case parameters
            case desiredRetention = "desired_retention"
            case maximumInterval = "maximum_interval"
            case enableFuzzing = "enable_fuzzing"
            case learningStepsSeconds = "learning_steps_seconds"
            case relearningStepsSeconds = "relearning_steps_seconds"
            case seed
            case sequences
        }
    }

    private struct VectorSequence: Decodable {
        let name: String
        let kind: String
        let reviews: [VectorReview]
    }

    private struct VectorReview: Decodable {
        let rating: Int
        let elapsedSeconds: Int
        let retrievabilityBefore: Double
        let stability: Double
        let difficulty: Double
        let intervalDays: Int

        enum CodingKeys: String, CodingKey {
            case rating
            case elapsedSeconds = "elapsed_seconds"
            case retrievabilityBefore = "retrievability_before"
            case stability
            case difficulty
            case intervalDays = "interval_days"
        }
    }

    private func loadVectors() throws -> VectorFile {
        let url = try XCTUnwrap(
            Bundle.module.url(
                forResource: "fsrs_vectors",
                withExtension: "json",
                subdirectory: "Fixtures"
            ),
            "Missing Fixtures/fsrs_vectors.json in test bundle"
        )
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(VectorFile.self, from: data)
    }

    // MARK: - Reference vector verification

    func testReferenceVectorMetadataAndCoverage() throws {
        let fixture = try loadVectors()

        XCTAssertEqual(fixture.referencePackage, "fsrs")
        XCTAssertFalse(fixture.referenceVersion.isEmpty)
        XCTAssertEqual(fixture.algorithm, "FSRS-6")
        XCTAssertEqual(fixture.parameters.count, 21)
        XCTAssertEqual(fixture.desiredRetention, 0.9, accuracy: 1e-12)
        XCTAssertEqual(fixture.maximumInterval, 36_500)
        XCTAssertFalse(fixture.enableFuzzing)
        XCTAssertTrue(fixture.learningStepsSeconds.isEmpty)
        XCTAssertTrue(fixture.relearningStepsSeconds.isEmpty)
        XCTAssertGreaterThanOrEqual(fixture.sequences.count, 50)

        // Default weights in FSRS.swift must match the pinned reference package.
        XCTAssertEqual(FSRS.defaultParameters.count, fixture.parameters.count)
        for (index, (swiftWeight, refWeight)) in zip(FSRS.defaultParameters, fixture.parameters).enumerated() {
            XCTAssertEqual(
                swiftWeight,
                refWeight,
                accuracy: 1e-12,
                "Default parameter[\(index)] differs from reference fixture"
            )
        }

        // Verify all four grades and all gap categories are covered in the vectors.
        var ratingsSeen = Set<Int>()
        var sameDayCount = 0
        var earlyCount = 0
        var lateCount = 0
        var longGapCount = 0
        var lapseCount = 0
        var hitMaxInterval = false

        for sequence in fixture.sequences {
            var previousIntervalDays: Int?
            for (index, review) in sequence.reviews.enumerated() {
                ratingsSeen.insert(review.rating)
                if review.intervalDays == fixture.maximumInterval {
                    hitMaxInterval = true
                }
                if index > 0 {
                    if review.rating == Rating.again.rawValue {
                        lapseCount += 1
                    }
                    if review.elapsedSeconds < 86_400 {
                        sameDayCount += 1
                    } else if let prevDays = previousIntervalDays {
                        let elapsedDays = review.elapsedSeconds / 86_400
                        if elapsedDays < prevDays {
                            earlyCount += 1
                        } else if elapsedDays > prevDays {
                            lateCount += 1
                        }
                    }
                    if review.elapsedSeconds >= 30 * 86_400 {
                        longGapCount += 1
                    }
                }
                previousIntervalDays = review.intervalDays
            }
        }

        XCTAssertEqual(ratingsSeen, [1, 2, 3, 4])
        XCTAssertGreaterThan(sameDayCount, 0)
        XCTAssertGreaterThan(earlyCount, 0)
        XCTAssertGreaterThan(lateCount, 0)
        XCTAssertGreaterThan(longGapCount, 0)
        XCTAssertGreaterThan(lapseCount, 0)
        XCTAssertTrue(hitMaxInterval)
    }

    func testReplayAllReferenceVectors() throws {
        let fixture = try loadVectors()
        let scheduler = FSRS(
            parameters: fixture.parameters,
            desiredRetention: fixture.desiredRetention,
            maximumInterval: fixture.maximumInterval
        )

        let baseDate = Date(timeIntervalSince1970: 1_767_268_800) // 2026-01-01T12:00:00Z
        var replayedSequences = 0
        var replayedReviews = 0

        for sequence in fixture.sequences {
            var state: CardState? = nil
            var now = baseDate

            for (stepIndex, expected) in sequence.reviews.enumerated() {
                let rating = try XCTUnwrap(
                    Rating(rawValue: expected.rating),
                    "Invalid rating \(expected.rating) in \(sequence.name)[\(stepIndex)]"
                )

                if stepIndex > 0 {
                    now = now.addingTimeInterval(TimeInterval(expected.elapsedSeconds))
                }

                if let prior = state {
                    let actualRetrievability = scheduler.retrievability(state: prior, now: now)
                    XCTAssertEqual(
                        actualRetrievability,
                        expected.retrievabilityBefore,
                        accuracy: Self.tolerance,
                        "Retrievability mismatch at \(sequence.name)[\(stepIndex)]"
                    )
                } else {
                    XCTAssertEqual(expected.retrievabilityBefore, 0.0, accuracy: 1e-12)
                }

                let next = scheduler.next(state: state, rating: rating, now: now)

                XCTAssertEqual(
                    next.stability,
                    expected.stability,
                    accuracy: Self.tolerance,
                    "Stability mismatch at \(sequence.name)[\(stepIndex)]"
                )
                XCTAssertEqual(
                    next.difficulty,
                    expected.difficulty,
                    accuracy: Self.tolerance,
                    "Difficulty mismatch at \(sequence.name)[\(stepIndex)]"
                )

                let intervalSeconds = next.due.timeIntervalSince(now)
                XCTAssertEqual(
                    intervalSeconds.truncatingRemainder(dividingBy: Self.secondsPerDay),
                    0.0,
                    accuracy: 1e-9,
                    "Interval must be whole days at \(sequence.name)[\(stepIndex)]"
                )
                let actualIntervalDays = Int((intervalSeconds / Self.secondsPerDay).rounded())
                XCTAssertEqual(
                    actualIntervalDays,
                    expected.intervalDays,
                    "Interval mismatch at \(sequence.name)[\(stepIndex)]"
                )
                XCTAssertGreaterThanOrEqual(actualIntervalDays, FSRS.minimumIntervalDays)
                XCTAssertLessThanOrEqual(actualIntervalDays, FSRS.maximumIntervalDays)
                XCTAssertEqual(next.lastReview, now)
                XCTAssertEqual(next.reps, stepIndex + 1)

                state = next
                replayedReviews += 1
            }

            replayedSequences += 1
        }

        XCTAssertGreaterThanOrEqual(replayedSequences, 50)
        XCTAssertEqual(replayedSequences, fixture.sequences.count)
        XCTAssertGreaterThan(replayedReviews, 500)
        print("KPI_COUNT fsrs sequences=\(replayedSequences)")
    }

    // MARK: - Retrievability

    func testRetrievabilityEdgeCases() {
        let fsrs = FSRS()
        let t0 = Date(timeIntervalSince1970: 1_767_268_800)
        let item = ItemID(kind: .character, key: "你")

        // Unreviewed card has retrievability 0.
        let unreviewed = CardState(item: item)
        XCTAssertEqual(fsrs.retrievability(state: unreviewed, now: t0), 0.0, accuracy: 1e-12)

        // Reviewed card at elapsed = 0 or < 1 day has retrievability 1.
        let reviewed = CardState(
            item: item,
            status: .review,
            stability: 10.0,
            difficulty: 5.0,
            due: t0.addingTimeInterval(10 * Self.secondsPerDay),
            lastReview: t0,
            reps: 1,
            lapses: 0,
            step: 0
        )
        XCTAssertEqual(fsrs.retrievability(state: reviewed, now: t0), 1.0, accuracy: 1e-12)
        XCTAssertEqual(
            fsrs.retrievability(state: reviewed, now: t0.addingTimeInterval(43_200)),
            1.0,
            accuracy: 1e-12
        )
        // Negative clock skew clamps elapsed days to 0 -> retrievability 1.
        XCTAssertEqual(
            fsrs.retrievability(state: reviewed, now: t0.addingTimeInterval(-3_600)),
            1.0,
            accuracy: 1e-12
        )

        // By definition of stability S, R(t = S) == 0.9.
        let atStability = fsrs.retrievability(
            state: reviewed,
            now: t0.addingTimeInterval(10 * Self.secondsPerDay)
        )
        XCTAssertEqual(atStability, 0.9, accuracy: 1e-9)

        // Monotonically decreases with elapsed days.
        let later = fsrs.retrievability(
            state: reviewed,
            now: t0.addingTimeInterval(30 * Self.secondsPerDay)
        )
        XCTAssertLessThan(later, atStability)
        XCTAssertGreaterThan(later, 0.0)
    }

    // MARK: - Learning steps (with TestClock)

    func testLearningStepsNewCardGoodThenGraduate() {
        let t0 = Date(timeIntervalSince1970: 1_767_268_800)
        let clock = TestClock(now: t0)
        let scheduler = LearningSteps()
        let item = ItemID(kind: .character, key: "好")

        var state = CardState(item: item)
        XCTAssertEqual(state.status, .new)
        XCTAssertEqual(state.step, 0)

        // First Good advances from step 0 to step 1 (10 minutes).
        state = scheduler.next(state: state, rating: .good, clock: clock)
        XCTAssertEqual(state.status, .learning)
        XCTAssertEqual(state.step, 1)
        XCTAssertEqual(state.due, t0.addingTimeInterval(600))
        XCTAssertEqual(state.lastReview, t0)
        XCTAssertEqual(state.stability, 0.0)
        XCTAssertEqual(state.difficulty, 0.0)
        XCTAssertEqual(state.reps, 1)
        XCTAssertEqual(state.lapses, 0)

        // Advance clock 10 minutes; second Good graduates to FSRS.
        clock.advance(by: 600)
        let gradTime = clock.now
        state = scheduler.next(state: state, rating: .good, clock: clock)
        XCTAssertEqual(state.status, .review)
        XCTAssertEqual(state.step, 0)
        XCTAssertEqual(state.lastReview, gradTime)
        XCTAssertEqual(state.reps, 2)
        XCTAssertEqual(state.lapses, 0)
        XCTAssertEqual(state.stability, FSRS.defaultParameters[2], accuracy: 1e-9)
        XCTAssertGreaterThan(state.difficulty, 0.0)

        let expectedDays = scheduler.fsrs.nextIntervalDays(for: state.stability)
        XCTAssertEqual(
            state.due,
            gradTime.addingTimeInterval(TimeInterval(expectedDays) * Self.secondsPerDay)
        )
    }

    func testLearningStepsAgainResetsToStepZeroAndHardRepeatsStep() {
        let t0 = Date(timeIntervalSince1970: 1_767_268_800)
        let clock = TestClock(now: t0)
        let scheduler = LearningSteps()
        let item = ItemID(kind: .word, key: "我们")

        var state = CardState(item: item)

        // Again on new card -> step 0 (1 minute).
        state = scheduler.next(state: state, rating: .again, clock: clock)
        XCTAssertEqual(state.status, .learning)
        XCTAssertEqual(state.step, 0)
        XCTAssertEqual(state.due, t0.addingTimeInterval(60))
        XCTAssertEqual(state.lapses, 0)

        // Hard at step 0 -> stays step 0, due in midpoint of 1m and 10m (330s).
        clock.advance(by: 60)
        state = scheduler.next(state: state, rating: .hard, clock: clock)
        XCTAssertEqual(state.status, .learning)
        XCTAssertEqual(state.step, 0)
        XCTAssertEqual(state.due, clock.now.addingTimeInterval(330))

        // Good moves from step 0 -> step 1 (10 minutes).
        clock.advance(by: 330)
        state = scheduler.next(state: state, rating: .good, clock: clock)
        XCTAssertEqual(state.status, .learning)
        XCTAssertEqual(state.step, 1)
        XCTAssertEqual(state.due, clock.now.addingTimeInterval(600))

        // Hard at step 1 -> stays step 1 (10 minutes).
        clock.advance(by: 600)
        state = scheduler.next(state: state, rating: .hard, clock: clock)
        XCTAssertEqual(state.status, .learning)
        XCTAssertEqual(state.step, 1)
        XCTAssertEqual(state.due, clock.now.addingTimeInterval(600))

        // Again at step 1 -> returns to step 0 (1 minute).
        clock.advance(by: 600)
        state = scheduler.next(state: state, rating: .again, clock: clock)
        XCTAssertEqual(state.status, .learning)
        XCTAssertEqual(state.step, 0)
        XCTAssertEqual(state.due, clock.now.addingTimeInterval(60))
        XCTAssertEqual(state.lapses, 0)
        XCTAssertEqual(state.stability, 0.0)

        // Recover: Good -> step 1 (10m), then Good -> graduates to FSRS.
        clock.advance(by: 60)
        state = scheduler.next(state: state, rating: .good, clock: clock)
        XCTAssertEqual(state.status, .learning)
        XCTAssertEqual(state.step, 1)

        clock.advance(by: 600)
        state = scheduler.next(state: state, rating: .good, clock: clock)
        XCTAssertEqual(state.status, .review)
        XCTAssertEqual(state.step, 0)
        XCTAssertEqual(state.stability, FSRS.defaultParameters[2], accuracy: 1e-9)
        XCTAssertEqual(state.reps, 7)
    }

    func testLearningStepsEasyGraduatesImmediately() {
        let t0 = Date(timeIntervalSince1970: 1_767_268_800)
        let clock = TestClock(now: t0)
        let scheduler = LearningSteps()
        let item = ItemID(kind: .character, key: "一")

        // Easy directly from .new graduates immediately to FSRS.
        let graduatedFromNew = scheduler.next(
            state: CardState(item: item),
            rating: .easy,
            clock: clock
        )
        XCTAssertEqual(graduatedFromNew.status, .review)
        XCTAssertEqual(graduatedFromNew.step, 0)
        XCTAssertEqual(graduatedFromNew.stability, FSRS.defaultParameters[3], accuracy: 1e-9)
        XCTAssertEqual(
            graduatedFromNew.due,
            t0.addingTimeInterval(
                TimeInterval(scheduler.fsrs.nextIntervalDays(for: graduatedFromNew.stability))
                    * Self.secondsPerDay
            )
        )

        // Easy from .learning step 0 also graduates immediately.
        var learning = scheduler.next(state: CardState(item: item), rating: .again, clock: clock)
        XCTAssertEqual(learning.status, .learning)
        clock.advance(by: 60)
        learning = scheduler.next(state: learning, rating: .easy, clock: clock)
        XCTAssertEqual(learning.status, .review)
        XCTAssertEqual(learning.step, 0)
        XCTAssertEqual(learning.stability, FSRS.defaultParameters[3], accuracy: 1e-9)
    }

    // MARK: - Learned and Lapsed statuses (with TestClock)

    func testLearnedThresholdAndLapseRelearningCycle() {
        let t0 = Date(timeIntervalSince1970: 1_767_268_800)
        let clock = TestClock(now: t0)
        let scheduler = LearningSteps()
        let item = ItemID(kind: .character, key: "学")

        // Graduate immediately via Easy (initial stability ~8.3 < 21 -> .review).
        var state = scheduler.next(state: CardState(item: item), rating: .easy, clock: clock)
        XCTAssertEqual(state.status, .review)
        XCTAssertLessThan(state.stability, learnedStabilityDays)

        // Advance to due date and rate Good -> stability crosses 21 days -> .learned.
        clock.now = state.due
        state = scheduler.next(state: state, rating: .good, clock: clock)
        XCTAssertGreaterThanOrEqual(state.stability, learnedStabilityDays)
        XCTAssertEqual(state.status, .learned)
        XCTAssertEqual(state.lapses, 0)

        let stabilityBeforeLapse = state.stability

        // Advance to due date and rate Again -> lapses into .lapsed at step 0 (1 minute).
        clock.now = state.due
        let lapseTime = clock.now
        state = scheduler.next(state: state, rating: .again, clock: clock)
        XCTAssertEqual(state.status, .lapsed)
        XCTAssertEqual(state.step, 0)
        XCTAssertEqual(state.lapses, 1)
        XCTAssertEqual(state.due, lapseTime.addingTimeInterval(60))
        XCTAssertLessThan(state.stability, stabilityBeforeLapse)

        let postLapseStability = state.stability
        let postLapseDifficulty = state.difficulty

        // Again during relearning returns to step 0 (1m) and does NOT double-count lapses.
        clock.advance(by: 60)
        state = scheduler.next(state: state, rating: .again, clock: clock)
        XCTAssertEqual(state.status, .lapsed)
        XCTAssertEqual(state.step, 0)
        XCTAssertEqual(state.lapses, 1)
        XCTAssertEqual(state.due, clock.now.addingTimeInterval(60))
        XCTAssertEqual(state.stability, postLapseStability, accuracy: 1e-12)
        XCTAssertEqual(state.difficulty, postLapseDifficulty, accuracy: 1e-12)

        // Good moves to step 1 (10 minutes), still .lapsed.
        clock.advance(by: 60)
        state = scheduler.next(state: state, rating: .good, clock: clock)
        XCTAssertEqual(state.status, .lapsed)
        XCTAssertEqual(state.step, 1)
        XCTAssertEqual(state.due, clock.now.addingTimeInterval(600))
        XCTAssertEqual(state.lapses, 1)

        // Again at step 1 resets to step 0 (1 minute), still .lapsed.
        clock.advance(by: 600)
        state = scheduler.next(state: state, rating: .again, clock: clock)
        XCTAssertEqual(state.status, .lapsed)
        XCTAssertEqual(state.step, 0)
        XCTAssertEqual(state.due, clock.now.addingTimeInterval(60))
        XCTAssertEqual(state.lapses, 1)

        // Good -> step 1 (10m), then Good -> graduates back to FSRS (.review since S < 21).
        clock.advance(by: 60)
        state = scheduler.next(state: state, rating: .good, clock: clock)
        XCTAssertEqual(state.status, .lapsed)
        XCTAssertEqual(state.step, 1)

        clock.advance(by: 600)
        let regradTime = clock.now
        state = scheduler.next(state: state, rating: .good, clock: clock)
        XCTAssertEqual(state.status, .review)
        XCTAssertEqual(state.step, 0)
        XCTAssertEqual(state.lapses, 1)
        XCTAssertLessThan(state.stability, learnedStabilityDays)
        XCTAssertGreaterThanOrEqual(
            state.due.timeIntervalSince(regradTime),
            Self.secondsPerDay
        )

        // Subsequent successful reviews eventually bring the card back to .learned.
        for _ in 0..<6 where state.status != .learned {
            clock.now = state.due
            state = scheduler.next(state: state, rating: .good, clock: clock)
        }
        XCTAssertEqual(state.status, .learned)
        XCTAssertGreaterThanOrEqual(state.stability, learnedStabilityDays)
    }

    func testLapsedStatusPersistsUntilGraduationEvenWithHighStability() {
        let t0 = Date(timeIntervalSince1970: 1_767_268_800)
        let clock = TestClock(now: t0)
        let scheduler = LearningSteps()
        let item = ItemID(kind: .word, key: "中国")

        // Very high stability so forget stability still exceeds learnedStabilityDays (21).
        let mature = CardState(
            item: item,
            status: .learned,
            stability: 36_500.0,
            difficulty: 1.0,
            due: t0,
            lastReview: t0.addingTimeInterval(-36_500 * Self.secondsPerDay),
            reps: 15,
            lapses: 0,
            step: 0
        )

        let lapsed = scheduler.next(state: mature, rating: .again, clock: clock)
        XCTAssertGreaterThanOrEqual(lapsed.stability, learnedStabilityDays)
        XCTAssertEqual(lapsed.status, .lapsed)
        XCTAssertEqual(lapsed.step, 0)
        XCTAssertEqual(lapsed.lapses, 1)
        XCTAssertEqual(lapsed.due, t0.addingTimeInterval(60))

        // Easy graduates immediately and restores .learned status.
        clock.advance(by: 60)
        let graduated = scheduler.next(state: lapsed, rating: .easy, clock: clock)
        XCTAssertEqual(graduated.status, .learned)
        XCTAssertGreaterThanOrEqual(graduated.stability, learnedStabilityDays)
        XCTAssertEqual(graduated.step, 0)
        XCTAssertEqual(graduated.lapses, 1)
    }

    func testCustomDesiredRetentionAffectsIntervals() {
        let lower = FSRS(desiredRetention: 0.85)
        let standard = FSRS(desiredRetention: 0.90)
        let higher = FSRS(desiredRetention: 0.95)

        let stability = 50.0
        let ivlLower = lower.nextIntervalDays(for: stability)
        let ivlStandard = standard.nextIntervalDays(for: stability)
        let ivlHigher = higher.nextIntervalDays(for: stability)

        XCTAssertGreaterThan(ivlLower, ivlStandard)
        XCTAssertGreaterThan(ivlStandard, ivlHigher)
        XCTAssertEqual(ivlStandard, 50)
    }

    func testEmptyLearningStepsHandsDirectlyToFSRS() {
        let t0 = Date(timeIntervalSince1970: 1_767_268_800)
        let clock = TestClock(now: t0)
        let scheduler = LearningSteps(steps: [])
        let item = ItemID(kind: .character, key: "人")

        let next = scheduler.next(state: CardState(item: item), rating: .good, clock: clock)
        XCTAssertEqual(next.status, .review)
        XCTAssertEqual(next.stability, FSRS.defaultParameters[2], accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(next.due.timeIntervalSince(t0), Self.secondsPerDay)
    }

    func testMaximumIntervalBoundedAcrossInitMutationAndDecoding() throws {
        // Initializer bounds values above 36_500 and below 1.
        let overInit = FSRS(maximumInterval: 36_501)
        XCTAssertEqual(overInit.maximumInterval, FSRS.maximumIntervalDays)
        XCTAssertEqual(overInit.nextIntervalDays(for: 50_000), FSRS.maximumIntervalDays)

        let underInit = FSRS(maximumInterval: 0)
        XCTAssertEqual(underInit.maximumInterval, FSRS.minimumIntervalDays)
        XCTAssertEqual(underInit.nextIntervalDays(for: 50_000), FSRS.minimumIntervalDays)

        let negativeInit = FSRS(maximumInterval: -100)
        XCTAssertEqual(negativeInit.maximumInterval, FSRS.minimumIntervalDays)
        XCTAssertEqual(negativeInit.nextIntervalDays(for: 50_000), FSRS.minimumIntervalDays)

        // Mutating maximumInterval stays bounded to 1...36_500.
        var mutated = FSRS()
        mutated.maximumInterval = 100_000
        XCTAssertEqual(mutated.maximumInterval, FSRS.maximumIntervalDays)
        XCTAssertEqual(mutated.nextIntervalDays(for: 50_000), FSRS.maximumIntervalDays)

        mutated.maximumInterval = 0
        XCTAssertEqual(mutated.maximumInterval, FSRS.minimumIntervalDays)
        XCTAssertEqual(mutated.nextIntervalDays(for: 50_000), FSRS.minimumIntervalDays)

        mutated.maximumInterval = 180
        XCTAssertEqual(mutated.maximumInterval, 180)
        XCTAssertEqual(mutated.nextIntervalDays(for: 50_000), 180)

        // Decoding out-of-range maximumInterval clamps into 1...36_500.
        let paramsJSON = try String(
            data: JSONEncoder().encode(FSRS.defaultParameters),
            encoding: .utf8
        )!
        let highJSON = Data(
            "{\"parameters\":\(paramsJSON),\"desiredRetention\":0.9,\"maximumInterval\":99999}".utf8
        )
        let decodedHigh = try JSONDecoder().decode(FSRS.self, from: highJSON)
        XCTAssertEqual(decodedHigh.maximumInterval, FSRS.maximumIntervalDays)
        XCTAssertEqual(decodedHigh.nextIntervalDays(for: 50_000), FSRS.maximumIntervalDays)

        let lowJSON = Data(
            "{\"parameters\":\(paramsJSON),\"desiredRetention\":0.9,\"maximumInterval\":-5}".utf8
        )
        let decodedLow = try JSONDecoder().decode(FSRS.self, from: lowJSON)
        XCTAssertEqual(decodedLow.maximumInterval, FSRS.minimumIntervalDays)
        XCTAssertEqual(decodedLow.nextIntervalDays(for: 50_000), FSRS.minimumIntervalDays)
    }

    func testSchedulerTypesConformToSendableCodableHashable() throws {
        func verify<T: Sendable & Codable & Hashable>(_: T.Type) {}
        verify(FSRS.self)
        verify(LearningSteps.self)

        let original = LearningSteps()
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(LearningSteps.self, from: encoded)
        XCTAssertEqual(decoded, original)
    }
}
