import Foundation

/// The cards eligible for a session.
public enum SessionScope: Sendable, Equatable {
    case all
    case cards(Set<ItemID>)

    func includes(_ id: ItemID) -> Bool {
        switch self {
        case .all: true
        case let .cards(ids): ids.contains(id)
        }
    }
}

/// A session started on a deck, optionally restricted to a set of cards.
public struct Session: Sendable, Equatable {
    public let kind: ItemKind
    public let scope: SessionScope
    public let newCards: Bool
}

public enum Step: Sendable, Equatable {
    case introduce(Item)
    case quiz(Item)
}

public enum SessionEngineError: Error, Equatable {
    case quizNotPresented(ItemID)
    case contentUnavailable(ItemID)
    case sessionChanged
    case dailyLimitReached
}

struct SessionProgress {
    let states: [ItemID: CardState]
    /// New cards still allowed today.
    let remainingNewCards: Int
    let settings: UserSettings
    let checkpoint: Data?
}

struct SessionCardUpdate {
    let previous: CardState?
    let state: CardState
    var introducedAt: Date?
    var log: ReviewLog?
}

/// Keeps the active batch and pending work. Unseen cards can be selected again
/// from the stores.
struct SessionCheckpoint: Codable {
    struct Presentation: Codable {
        enum Kind: Codable {
            case introduction
            case quiz
            case knownQuiz
        }

        let kind: Kind
        var state: CardState
        let shownAt: Date
        /// Set when the card comes back through a follow-up added after an Again rating. Optional so
        /// checkpoints saved before the flag existed still decode.
        var isRetryAfterMistake: Bool?

        var id: ItemID { state.item }

        func step(for item: Item) -> Step {
            kind == .introduction ? .introduce(item) : .quiz(item)
        }
    }

    struct FollowUp: Codable {
        enum Timing: Codable {
            case afterSteps(Int)
            case at(Date)
        }

        let id: ItemID
        let timing: Timing
        /// Whether the repeat belongs to a miss made in this session.
        var afterMistake: Bool?

        var retryDate: Date? {
            if case let .at(due) = timing { return due }
            return nil
        }

        func isSpaced(after shown: Int) -> Bool {
            if case let .afterSteps(step) = timing { return shown >= step }
            return false
        }
    }

    var revision = UUID()
    var shown = 0
    var characterBatch: Int?
    var characterBatchScope: Set<ItemID>?
    var current: Presentation?
    var followUps: [FollowUp] = []
    var known: [ItemID] = []

    init() {}

    init(payload: Data?) throws {
        self = try payload.map { try JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }
}
