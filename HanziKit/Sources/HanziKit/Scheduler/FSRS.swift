import Foundation

/// FSRS-6 long-term spaced-repetition scheduler.
///
/// Implements the 21-parameter FSRS-6 formulas (initial stability and difficulty,
/// difficulty update with linear damping and mean reversion, recall and lapse
/// stability, same-day short-term stability, and whole-day interval calculation
/// from the power forgetting curve). Sub-day learning steps live in `LearningSteps`.
public struct FSRS: Sendable, Codable, Hashable {
    /// Default FSRS-6 weights (21 parameters), matching `fsrs` 6.3.4.
    public static let defaultParameters: [Double] = [
        0.212,
        1.2931,
        2.3065,
        8.2956,
        6.4133,
        0.8334,
        3.0194,
        0.001,
        1.8722,
        0.1666,
        0.796,
        1.4835,
        0.0614,
        0.2629,
        1.6483,
        0.6014,
        1.8729,
        0.5425,
        0.0912,
        0.0658,
        0.1542,
    ]

    public static let defaultDesiredRetention: Double = 0.9
    public static let minimumIntervalDays: Int = 1
    public static let maximumIntervalDays: Int = 36_500
    public static let minimumStability: Double = 0.001
    public static let minimumDifficulty: Double = 1.0
    public static let maximumDifficulty: Double = 10.0

    private static let secondsPerDay: TimeInterval = 86_400

    public var parameters: [Double]
    public var desiredRetention: Double
    public var maximumInterval: Int {
        didSet {
            let clamped = Self.clampMaximumInterval(maximumInterval)
            if maximumInterval != clamped {
                maximumInterval = clamped
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case parameters
        case desiredRetention
        case maximumInterval
    }

    public init(
        parameters: [Double] = FSRS.defaultParameters,
        desiredRetention: Double = FSRS.defaultDesiredRetention,
        maximumInterval: Int = FSRS.maximumIntervalDays
    ) {
        precondition(parameters.count == 21, "FSRS-6 requires exactly 21 parameters.")
        precondition(parameters[20] > 0, "FSRS-6 decay parameter w[20] must be positive.")
        precondition(
            desiredRetention > 0 && desiredRetention < 1,
            "desiredRetention must be strictly between 0 and 1."
        )

        self.parameters = parameters
        self.desiredRetention = desiredRetention
        self.maximumInterval = Self.clampMaximumInterval(maximumInterval)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let parameters = try container.decode([Double].self, forKey: .parameters)
        let desiredRetention = try container.decode(Double.self, forKey: .desiredRetention)
        let maximumInterval = try container.decode(Int.self, forKey: .maximumInterval)

        guard parameters.count == 21 else {
            throw DecodingError.dataCorruptedError(
                forKey: .parameters,
                in: container,
                debugDescription: "FSRS-6 requires exactly 21 parameters."
            )
        }
        guard parameters[20] > 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .parameters,
                in: container,
                debugDescription: "FSRS-6 decay parameter w[20] must be positive."
            )
        }
        guard desiredRetention > 0 && desiredRetention < 1 else {
            throw DecodingError.dataCorruptedError(
                forKey: .desiredRetention,
                in: container,
                debugDescription: "desiredRetention must be strictly between 0 and 1."
            )
        }

        self.parameters = parameters
        self.desiredRetention = desiredRetention
        self.maximumInterval = Self.clampMaximumInterval(maximumInterval)
    }

    private var decay: Double {
        -parameters[20]
    }

    private var factor: Double {
        pow(0.9, 1.0 / decay) - 1.0
    }

    /// Predicted probability of recall at `now` using the FSRS-6 power forgetting curve.
    ///
    /// Returns `0` when the card has not yet been scheduled by FSRS.
    public func retrievability(state: CardState, now: Date) -> Double {
        guard let lastReview = state.lastReview, state.stability > 0 else {
            return 0.0
        }

        let elapsedDays = max(0, Self.elapsedWholeDays(from: lastReview, to: now))
        return pow(1.0 + factor * Double(elapsedDays) / state.stability, decay)
    }

    /// Computes the next FSRS-6 scheduling state for a review at `now`.
    public func next(state: CardState?, rating: Rating, now: Date) -> CardState {
        next(
            state: state,
            item: state?.item ?? ItemID(kind: .character, key: ""),
            rating: rating,
            now: now
        )
    }

    /// Computes the next FSRS-6 scheduling state for a review at `now`, supplying
    /// `item` when `state` is `nil`.
    public func next(state: CardState?, item: ItemID, rating: Rating, now: Date) -> CardState {
        let resolvedItem = state?.item ?? item
        let reps = (state?.reps ?? 0) + 1

        let newStability: Double
        let newDifficulty: Double
        let lapses: Int
        let status: CardStatus

        if let prior = state,
           let lastReview = prior.lastReview,
           prior.stability > 0,
           prior.difficulty > 0
        {
            let elapsedDays = Self.elapsedWholeDays(from: lastReview, to: now)
            if elapsedDays < 1 {
                newStability = shortTermStability(stability: prior.stability, rating: rating)
            } else {
                let r = retrievability(state: prior, now: now)
                newStability = nextStability(
                    difficulty: prior.difficulty,
                    stability: prior.stability,
                    retrievability: r,
                    rating: rating
                )
            }

            newDifficulty = nextDifficulty(difficulty: prior.difficulty, rating: rating)

            let wasReviewOrLearned = prior.status == .review || prior.status == .learned
            if rating == .again && (wasReviewOrLearned || prior.status == .lapsed) {
                lapses = prior.lapses + (wasReviewOrLearned ? 1 : 0)
                status = .lapsed
            } else {
                lapses = prior.lapses
                status = Self.statusForStability(newStability)
            }
        } else {
            newStability = initialStability(rating: rating)
            newDifficulty = initialDifficulty(rating: rating, clamp: true)
            lapses = state?.lapses ?? 0
            status = Self.statusForStability(newStability)
        }

        let intervalDays = nextIntervalDays(for: newStability)
        let due = now.addingTimeInterval(TimeInterval(intervalDays) * Self.secondsPerDay)

        return CardState(
            item: resolvedItem,
            status: status,
            stability: newStability,
            difficulty: newDifficulty,
            due: due,
            lastReview: now,
            reps: reps,
            lapses: lapses,
            step: 0
        )
    }

    /// Whole-day review interval derived from the forgetting curve, clamped to
    /// `[1, min(max(maximumInterval, 1), 36_500)]`.
    public func nextIntervalDays(for stability: Double) -> Int {
        let effectiveMax = Self.clampMaximumInterval(maximumInterval)
        let rawInterval = (stability / factor) * (pow(desiredRetention, 1.0 / decay) - 1.0)
        if rawInterval.isNaN {
            return Self.minimumIntervalDays
        }
        let rounded = rawInterval.rounded(.toNearestOrEven)
        let clamped = min(
            max(rounded, Double(Self.minimumIntervalDays)),
            Double(effectiveMax)
        )
        return Int(clamped)
    }

    // MARK: - FSRS-6 formulas

    private static func clampMaximumInterval(_ interval: Int) -> Int {
        min(max(interval, minimumIntervalDays), maximumIntervalDays)
    }

    private static func statusForStability(_ stability: Double) -> CardStatus {
        stability >= learnedStabilityDays ? .learned : .review
    }

    private static func elapsedWholeDays(from lastReview: Date, to now: Date) -> Int {
        Int(floor(now.timeIntervalSince(lastReview) / secondsPerDay))
    }

    private func clampStability(_ stability: Double) -> Double {
        max(stability, Self.minimumStability)
    }

    private func clampDifficulty(_ difficulty: Double) -> Double {
        min(max(difficulty, Self.minimumDifficulty), Self.maximumDifficulty)
    }

    private func initialStability(rating: Rating) -> Double {
        clampStability(parameters[rating.rawValue - 1])
    }

    private func initialDifficulty(rating: Rating, clamp: Bool) -> Double {
        let raw = parameters[4] - exp(parameters[5] * Double(rating.rawValue - 1)) + 1.0
        return clamp ? clampDifficulty(raw) : raw
    }

    private func nextDifficulty(difficulty: Double, rating: Rating) -> Double {
        let meanReversionTarget = initialDifficulty(rating: .easy, clamp: false)
        let delta = -(parameters[6] * Double(rating.rawValue - 3))
        let damped = difficulty + (10.0 - difficulty) * delta / 9.0
        let reverted = parameters[7] * meanReversionTarget + (1.0 - parameters[7]) * damped
        return clampDifficulty(reverted)
    }

    private func shortTermStability(stability: Double, rating: Rating) -> Double {
        var increase = exp(parameters[17] * (Double(rating.rawValue - 3) + parameters[18]))
            * pow(stability, -parameters[19])
        if rating != .again {
            increase = max(increase, 1.0)
        }
        return clampStability(stability * increase)
    }

    private func nextStability(
        difficulty: Double,
        stability: Double,
        retrievability: Double,
        rating: Rating
    ) -> Double {
        let raw: Double
        if rating == .again {
            raw = nextForgetStability(
                difficulty: difficulty,
                stability: stability,
                retrievability: retrievability
            )
        } else {
            raw = nextRecallStability(
                difficulty: difficulty,
                stability: stability,
                retrievability: retrievability,
                rating: rating
            )
        }
        return clampStability(raw)
    }

    private func nextForgetStability(
        difficulty: Double,
        stability: Double,
        retrievability: Double
    ) -> Double {
        let longTerm = parameters[11]
            * pow(difficulty, -parameters[12])
            * (pow(stability + 1.0, parameters[13]) - 1.0)
            * exp((1.0 - retrievability) * parameters[14])
        let shortTerm = stability / exp(parameters[17] * parameters[18])
        return min(longTerm, shortTerm)
    }

    private func nextRecallStability(
        difficulty: Double,
        stability: Double,
        retrievability: Double,
        rating: Rating
    ) -> Double {
        let hardPenalty = (rating == .hard) ? parameters[15] : 1.0
        let easyBonus = (rating == .easy) ? parameters[16] : 1.0

        return stability * (
            1.0
            + exp(parameters[8])
            * (11.0 - difficulty)
            * pow(stability, -parameters[9])
            * (exp((1.0 - retrievability) * parameters[10]) - 1.0)
            * hardPenalty
            * easyBonus
        )
    }
}
