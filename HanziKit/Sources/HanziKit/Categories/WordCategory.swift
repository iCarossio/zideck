import Foundation
import GRDB

/// A topical category grouping multi-character word cards.
public struct WordCategory: Identifiable, Sendable, Hashable, Codable {
    public let id: String
    public let position: Int
    public let names: [Lang: String]
    public let symbol: String

    public init(id: String, position: Int, names: [Lang: String], symbol: String) {
        self.id = id
        self.position = position
        self.names = names
        self.symbol = symbol
    }

    /// Display name for the requested language, falling back to English and then the category id.
    public func name(for lang: Lang) -> String {
        names[lang] ?? names[.en] ?? id
    }
}

extension ContentStore {
    /// All word categories in display order.
    public func categories() -> [WordCategory] {
        (try? database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, position, en, fr, es, symbol
                FROM category
                ORDER BY position, id
                """).map { row in
                    var names: [Lang: String] = [:]
                    for lang in Lang.allCases {
                        names[lang] = try row.decode(forColumn: lang.rawValue)
                    }
                    return try WordCategory(
                        id: row.decode(forColumn: "id"),
                        position: row.decode(forColumn: "position"),
                        names: names,
                        symbol: row.decode(forColumn: "symbol")
                    )
                }
        }) ?? []
    }

    /// Word card identifiers in a category, ordered by word rank.
    public func wordCards(inCategory categoryID: String) -> [ItemID] {
        (try? database.read { db in
            let keys = try String.fetchAll(db, sql: """
                SELECT word FROM word
                WHERE is_card = 1 AND category = ?
                ORDER BY rank
                """, arguments: [categoryID])
            return keys.map { ItemID(kind: .word, key: $0) }
        }) ?? []
    }

    /// Word card summaries in a category, ordered by word rank.
    public func wordRows(inCategory categoryID: String) -> [ContentRow] {
        (try? database.read { db in
            let selection = Self.rowSelection(for: .word)
            let request: SQL = """
                \(selection) AND card.category = \(categoryID)
                ORDER BY card.rank
                """
            return try SQLRequest<Row>(literal: request).fetchAll(db).map { try Self.mapRow($0, kind: .word) }
        }) ?? []
    }

    /// Number of word cards in each category, including zero for empty categories.
    public func categoryCounts() -> [String: Int] {
        (try? database.read { db in
            let pairs = try Row.fetchAll(db, sql: """
                SELECT c.id, COUNT(w.id) AS count
                FROM category AS c
                LEFT JOIN word AS w ON w.category = c.id AND w.is_card = 1
                GROUP BY c.id
                """).map { row in
                    try (row.decode(forColumn: "id") as String, row.decode(forColumn: "count") as Int)
                }
            return Dictionary(uniqueKeysWithValues: pairs)
        }) ?? [:]
    }

    /// Every category id mapped to its word card identifiers in word-rank order.
    func wordCardIDsByCategory() -> [String: [ItemID]] {
        (try? database.read { db in
            let rows = try Row.fetchCursor(db, sql: """
                SELECT c.id, w.word
                FROM category AS c
                LEFT JOIN word AS w ON w.category = c.id AND w.is_card = 1
                ORDER BY c.position, w.rank
                """)
            var grouped: [String: [ItemID]] = [:]
            while let row = try rows.next() {
                let category: String = try row.decode(forColumn: "id")
                if let word: String = try row.decode(forColumn: "word") {
                    grouped[category, default: []].append(ItemID(kind: .word, key: word))
                } else {
                    grouped[category] = []
                }
            }
            return grouped
        }) ?? [:]
    }
}
