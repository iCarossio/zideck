import Foundation

/// Short-term learning and relearning step scheduler that hands graduated cards
/// over to `FSRS`.
///
/// New cards (`.new` / `.learning`) and lapsed review cards (`.lapsed`) step
/// through `steps` (default: 1 minute, 10 minutes):
/// - `.again` returns to step 0 (`steps[0]`, 1 minute).
/// - `.hard` repeats the current step (at step 0 with >= 2 steps, the midpoint
///   of the first two steps, 5.5 minutes).
/// - `.good` advances one step, or graduates to `FSRS` after the last step.
/// - `.easy` graduates immediately to `FSRS`.
///
/// On a `.review` or `.learned` card, `.again` applies the FSRS lapse update
/// (reducing stability, updating difficulty, incrementing `lapses`) and moves
/// the card into `.lapsed` at step 0 until it graduates again.
public struct LearningSteps: Sendable, Codable, Hashable {
    /// Default learning/relearning steps: 1 minute and 10 minutes.
    public static let defaultSteps: [TimeInterval] = [60, 600]

    public var steps: [TimeInterval]
    public var fsrs: FSRS

    public init(
        steps: [TimeInterval] = LearningSteps.defaultSteps,
        fsrs: FSRS = FSRS()
    ) {
        precondition(
            steps.allSatisfy { $0 > 0 },
            "All learning steps must be positive durations."
        )
        self.steps = steps
        self.fsrs = fsrs
    }

    /// Computes the next `CardState` using the provided `Clock`.
    public func next(state: CardState, rating: Rating, clock: any Clock) -> CardState {
        next(state: state, rating: rating, now: clock.now)
    }

    /// Computes the next `CardState` at `now`, routing new/learning and lapsed
    /// cards through learning steps and review/learned cards through `FSRS`.
    public func next(state: CardState, rating: Rating, now: Date) -> CardState {
        switch state.status {
        case .new, .learning:
            return advanceInSteps(state: state, stepStatus: .learning, rating: rating, now: now)

        case .lapsed:
            return advanceInSteps(state: state, stepStatus: .lapsed, rating: rating, now: now)

        case .review, .learned:
            if rating == .again {
                var lapsed = fsrs.next(state: state, rating: .again, now: now)
                lapsed.status = .lapsed
                lapsed.step = 0
                if let firstStep = steps.first {
                    lapsed.due = now.addingTimeInterval(firstStep)
                }
                return lapsed
            }
            return fsrs.next(state: state, rating: rating, now: now)
        }
    }

    private func advanceInSteps(
        state: CardState,
        stepStatus: CardStatus,
        rating: Rating,
        now: Date
    ) -> CardState {
        guard !steps.isEmpty else {
            return fsrs.next(state: state, rating: rating, now: now)
        }

        let currentStep = max(0, state.step)

        switch rating {
        case .again:
            var updated = state
            updated.status = stepStatus
            updated.step = 0
            updated.due = now.addingTimeInterval(steps[0])
            updated.lastReview = now
            updated.reps += 1
            return updated

        case .hard:
            if currentStep >= steps.count {
                return fsrs.next(state: state, rating: .hard, now: now)
            }
            var updated = state
            updated.status = stepStatus
            updated.step = currentStep
            updated.due = now.addingTimeInterval(hardStepInterval(for: currentStep))
            updated.lastReview = now
            updated.reps += 1
            return updated

        case .good:
            let nextStep = currentStep + 1
            if nextStep >= steps.count {
                return fsrs.next(state: state, rating: .good, now: now)
            }
            var updated = state
            updated.status = stepStatus
            updated.step = nextStep
            updated.due = now.addingTimeInterval(steps[nextStep])
            updated.lastReview = now
            updated.reps += 1
            return updated

        case .easy:
            return fsrs.next(state: state, rating: .easy, now: now)
        }
    }

    private func hardStepInterval(for step: Int) -> TimeInterval {
        if step == 0 {
            if steps.count == 1 {
                return steps[0] * 1.5
            }
            return (steps[0] + steps[1]) / 2.0
        }
        return steps[min(step, steps.count - 1)]
    }
}
