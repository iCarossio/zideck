import Foundation

/// Builds session scopes for studying words by category.
public struct CategorySession: Sendable {
    public let content: ContentStore

    public init(content: ContentStore) {
        self.content = content
    }

    /// Returns the session scope for one category, ignoring the character unlock rule.
    public func scope(for categoryID: String) -> SessionScope {
        Self.scope(for: categoryID, in: content)
    }

    /// Returns the session scope for one category, ignoring the character unlock rule.
    public func scope(for category: WordCategory) -> SessionScope {
        Self.scope(for: category.id, in: content)
    }

    /// Returns the session scope for one category, ignoring the character unlock rule.
    public static func scope(for categoryID: String, in content: ContentStore) -> SessionScope {
        .cards(Set(content.wordCards(inCategory: categoryID)), ignoreLock: true)
    }

    /// Returns the session scope for one category, ignoring the character unlock rule.
    public static func scope(for category: WordCategory, in content: ContentStore) -> SessionScope {
        scope(for: category.id, in: content)
    }
}
