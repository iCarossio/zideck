import Foundation

/// Card status counts for a single word category.
///
/// Every word card in the category falls into one bucket:
/// - `new`: unseen cards and cards with `.new` status
/// - `learning`: cards in `.learning`, `.review`, or `.lapsed` status
/// - `learned`: cards with `.learned` status
public struct CategoryProgress: Identifiable, Sendable, Hashable, Codable {
    public let categoryID: String
    public let new: Int
    public let learning: Int
    public let learned: Int

    public var id: String { categoryID }
    public var total: Int { new + learning + learned }

    public init(categoryID: String, new: Int, learning: Int, learned: Int) {
        self.categoryID = categoryID
        self.new = new
        self.learning = learning
        self.learned = learned
    }

    /// Loads progress counts for every category in `content`.
    public static func load(
        content: ContentStore,
        progress: ProgressStore
    ) async throws -> [String: CategoryProgress] {
        let states = try await progress.states(kind: .word)
        return compute(content: content, states: states)
    }

    /// Loads progress counts for one category in `content`.
    public static func load(
        categoryID: String,
        content: ContentStore,
        progress: ProgressStore
    ) async throws -> CategoryProgress {
        let states = try await progress.states(kind: .word)
        let statesByID = Dictionary(states.map { ($0.item, $0) }, uniquingKeysWith: { _, latest in latest })
        return compute(
            categoryID: categoryID,
            cards: content.wordCards(inCategory: categoryID),
            states: statesByID
        )
    }

    /// Computes progress counts for every category in `content` from persisted word card states.
    public static func compute(
        content: ContentStore,
        states: [CardState]
    ) -> [String: CategoryProgress] {
        let statesByID = Dictionary(states.map { ($0.item, $0) }, uniquingKeysWith: { _, latest in latest })
        let byCategory = content.wordCardIDsByCategory()
        return Dictionary(uniqueKeysWithValues: byCategory.map { categoryID, cards in
            (categoryID, compute(categoryID: categoryID, cards: cards, states: statesByID))
        })
    }

    /// Computes progress counts for one category from its word cards and saved states.
    public static func compute(
        categoryID: String,
        cards: [ItemID],
        states: [ItemID: CardState]
    ) -> CategoryProgress {
        var new = 0
        var learning = 0
        var learned = 0
        for id in cards {
            switch states[id]?.status {
            case nil, .new:
                new += 1
            case .learning, .review, .lapsed:
                learning += 1
            case .learned:
                learned += 1
            }
        }
        return CategoryProgress(categoryID: categoryID, new: new, learning: learning, learned: learned)
    }
}
