import Foundation
import GRDB

extension Variety: DatabaseValueConvertible {}

/// A study item summary for ranked lists and search results.
public struct ContentRow: Identifiable, Sendable, Hashable {
    public let id: ItemID
    public let text: String
    public let rank: Int
    public let primaryPinyinMarks: String
    /// Primary glosses by display language, with English used for missing translations.
    public let primaryGloss: [Lang: String]
}

/// Read-only access to the bundled study content. Public identifiers are spelling keys.
public struct ContentStore: Sendable {
    public struct Counts: Sendable, Equatable {
        public let characters: Int
        /// Includes single-character words that are already in the character deck.
        public let words: Int
        public let wordCards: Int
    }

    let database: DatabaseQueue
    public let counts: Counts
    public let meta: [String: String]

    public init(path: String) throws {
        var configuration = Configuration()
        configuration.readonly = true
        configuration.prepareDatabase { db in
            db.add(function: DatabaseFunction("pinyin_base", argumentCount: 1, pure: true) { values in
                guard let pinyin = String.fromDatabaseValue(values[0]) else { return nil }
                // Stored pinyin uses lowercase letters, tone digits and syllable spaces.
                let letters = UInt8(ascii: "a")...UInt8(ascii: "z")
                return String(decoding: pinyin.utf8.filter(letters.contains), as: UTF8.self)
            })
            db.add(function: DatabaseFunction("gloss_contains", argumentCount: 2, pure: true) { values in
                guard let gloss = String.fromDatabaseValue(values[0]),
                      let query = String.fromDatabaseValue(values[1]) else { return false }
                return gloss.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            })
        }
        database = try DatabaseQueue(path: path, configuration: configuration)
        (counts, meta) = try database.read { db in
            let counts = try Row.fetchOne(db, sql: """
                SELECT (SELECT count(*) FROM character) AS characters,
                       (SELECT count(*) FROM word) AS words,
                       (SELECT count(*) FROM word WHERE is_card = 1) AS word_cards
                """).map { row in
                    try Counts(
                        characters: row.decode(forColumn: "characters"),
                        words: row.decode(forColumn: "words"),
                        wordCards: row.decode(forColumn: "word_cards")
                    )
                }
            let metadata = try Row.fetchAll(db, sql: "SELECT key, value FROM meta").map { row in
                try (row.decode(forColumn: "key") as String, row.decode(forColumn: "value") as String)
            }
            return (counts ?? Counts(characters: 0, words: 0, wordCards: 0),
                    Dictionary(uniqueKeysWithValues: metadata))
        }
    }

    /// Returns the card for a spelling key, or nil if it cannot be read.
    public func item(_ id: ItemID) -> Item? {
        try? database.read { db in
            let selection: SQL
            switch id.kind {
            case .character:
                selection = "SELECT id, char AS text, rank, NULL AS category FROM character WHERE char = \(id.key)"
            case .word:
                selection = "SELECT id, word AS text, rank, category FROM word WHERE word = \(id.key) AND is_card = 1"
            }
            return try SQLRequest<Row>(literal: selection).fetchOne(db).map {
                try Self.mapItem($0, kind: id.kind, in: db)
            }
        }
    }

    /// Character cards in the inclusive rank range, ordered by rank.
    public func characters(range: ClosedRange<Int>) -> [ContentRow] {
        rows(kind: .character, range: range)
    }

    /// Word cards in the inclusive rank range. Ranks include single-character words, so gaps are expected.
    public func words(range: ClosedRange<Int>) -> [ContentRow] {
        rows(kind: .word, range: range)
    }

    /// Finds up to 100 cards by spelling, toneless pinyin or a substring of any stored gloss.
    /// Exact spelling and pinyin matches take priority, with rank breaking ties.
    public func search(_ query: String, kind: ItemKind) -> [ContentRow] {
        search(query, kind: kind, eligibleIDs: nil)
    }

    /// Applies the optional eligibility set before ordering and limiting the matches.
    public func search(_ query: String, kind: ItemKind, eligibleIDs: Set<ItemID>?) -> [ContentRow] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let pinyin = Pinyin.normalize(query).base
        return (try? database.read { db in
            let selection = Self.rowSelection(for: kind)
            let eligibility: SQL
            if let eligibleIDs {
                let keys = eligibleIDs.compactMap { $0.kind == kind ? $0.key : nil }
                guard !keys.isEmpty else { return [] }
                // Bind the set as one value so deck-sized filters fit SQLite's parameter limit.
                let encodedKeys = String(decoding: try JSONEncoder().encode(keys), as: UTF8.self)
                eligibility = "AND card.text IN (SELECT value FROM json_each(\(encodedKeys)))"
            } else {
                eligibility = ""
            }
            let matchesPinyin: SQL = """
                EXISTS (
                    SELECT 1 FROM pronunciation AS reading
                    WHERE reading.item_kind = \(kind.rawValue) AND reading.item_id = card.id
                      AND pinyin_base(reading.pinyin) = \(pinyin)
                )
                """
            let request: SQL = """
                \(selection) \(eligibility) AND (
                    instr(card.text, \(query)) > 0
                    OR \(matchesPinyin)
                    OR EXISTS (
                        SELECT 1 FROM gloss AS g
                        WHERE g.item_kind = \(kind.rawValue) AND g.item_id = card.id
                          AND gloss_contains(g.text, \(query))
                    )
                )
                ORDER BY (card.text = \(query)) DESC, \(matchesPinyin) DESC, card.rank
                LIMIT 100
                """
            return try SQLRequest<Row>(literal: request).fetchAll(db).map { try Self.mapRow($0, kind: kind) }
        }) ?? []
    }

    /// The distinct deck characters required to unlock a word card.
    public func characterIDs(ofWord id: ItemID) -> Set<ItemID> {
        guard id.kind == .word else { return [] }
        return (try? database.read { db in
            let keys = try String.fetchAll(db, sql: """
                SELECT c.char FROM word AS w
                JOIN word_char AS wc ON wc.word_id = w.id
                JOIN character AS c ON c.id = wc.character_id
                WHERE w.word = ? AND w.is_card = 1
                """, arguments: [id.key])
            return Set(keys.map { ItemID(kind: .character, key: $0) })
        }) ?? []
    }

    private func rows(kind: ItemKind, range: ClosedRange<Int>) -> [ContentRow] {
        (try? database.read { db in
            let selection = Self.rowSelection(for: kind)
            let request: SQL = """
                \(selection) AND card.rank BETWEEN \(range.lowerBound) AND \(range.upperBound)
                ORDER BY card.rank
                """
            return try SQLRequest<Row>(literal: request).fetchAll(db).map { try Self.mapRow($0, kind: kind) }
        }) ?? []
    }

    // Shared by ranked lists, search and category queries. Additional filters use the card alias.
    static func rowSelection(for kind: ItemKind) -> SQL {
        let cards: SQL
        switch kind {
        case .character:
            cards = "SELECT id, char AS text, rank, NULL AS category FROM character"
        case .word:
            cards = "SELECT id, word AS text, rank, category FROM word WHERE is_card = 1"
        }
        let glossJoins = Lang.allCases.map { lang -> SQL in
            let alias = lang.rawValue
            return """
                LEFT JOIN gloss AS \(sql: alias)
                    ON \(sql: alias).item_kind = \(kind.rawValue) AND \(sql: alias).item_id = card.id
                    AND \(sql: alias).lang = \(alias) AND \(sql: alias).position = 0
                    AND \(sql: alias).kind = 'primary'
                """
        }.joined(separator: "\n")
        return """
            SELECT card.text, card.rank, p.pinyin_marks, en.text AS en, fr.text AS fr, es.text AS es
            FROM (\(cards)) AS card
            JOIN pronunciation AS p ON p.item_kind = \(kind.rawValue) AND p.item_id = card.id
                AND p.variety = 'standard' AND p.position = 0
            \(glossJoins)
            WHERE 1
            """
    }

    static func mapRow(_ row: Row, kind: ItemKind) throws -> ContentRow {
        let text: String = try row.decode(forColumn: "text")
        var glosses: [Lang: String] = [:]
        for lang in Lang.allCases {
            glosses[lang] = try row.decode(forColumn: lang.rawValue)
        }
        return try ContentRow(
            id: ItemID(kind: kind, key: text),
            text: text,
            rank: row.decode(forColumn: "rank"),
            primaryPinyinMarks: row.decode(forColumn: "pinyin_marks"),
            primaryGloss: withEnglishFallback(glosses)
        )
    }

    static func mapItem(_ row: Row, kind: ItemKind, in db: Database) throws -> Item {
        let rowID: Int64 = try row.decode(forColumn: "id")
        let text: String = try row.decode(forColumn: "text")
        let pronunciations = try Row.fetchAll(db, sql: """
            SELECT variety, position, pinyin, pinyin_marks, audio_key FROM pronunciation
            WHERE item_kind = ? AND item_id = ?
            ORDER BY (variety <> 'standard'), variety, position
            """, arguments: [kind.rawValue, rowID]).map { pronunciation in
                try Pronunciation(
                    variety: pronunciation.decode(forColumn: "variety"),
                    position: pronunciation.decode(forColumn: "position"),
                    pinyin: pronunciation.decode(forColumn: "pinyin"),
                    pinyinMarks: pronunciation.decode(forColumn: "pinyin_marks"),
                    audioKey: pronunciation.decode(forColumn: "audio_key")
                )
            }
        let glosses = try readGlosses(db, kind: kind, rowID: rowID)
        return try Item(
            id: ItemID(kind: kind, key: text),
            text: text,
            rank: row.decode(forColumn: "rank"),
            pronunciations: pronunciations,
            glosses: glosses,
            examples: kind == .character ? readExamples(db, rowID: rowID) : [],
            sentence: kind == .word ? readSentence(db, rowID: rowID) : nil,
            hasTranslations: glosses.contains { $0.lang != .en && !$0.text.isEmpty },
            category: row.decode(forColumn: "category")
        )
    }

    static func readGlosses(_ db: Database, kind: ItemKind, rowID: Int64) throws -> [Gloss] {
        try Row.fetchAll(db, sql: """
            SELECT lang, text, kind FROM gloss WHERE item_kind = ? AND item_id = ?
            ORDER BY lang, position
            """, arguments: [kind.rawValue, rowID]).compactMap { row in
                let language: String = try row.decode(forColumn: "lang")
                guard let lang = Lang(rawValue: language) else { return nil }
                return try Gloss(
                    lang: lang,
                    text: row.decode(forColumn: "text"),
                    isPrimary: row.decode(forColumn: "kind") == "primary"
                )
            }
    }

    static func readExamples(_ db: Database, rowID: Int64) throws -> [ExampleWord] {
        try Row.fetchAll(db, sql: """
            SELECT word, pinyin_marks, word_id, en FROM example_word
            WHERE character_id = ? ORDER BY position
            """, arguments: [rowID]).map { row in
                var glosses: [Lang: String] = [:]
                if let wordID: Int64 = try row.decode(forColumn: "word_id") {
                    for gloss in try readGlosses(db, kind: .word, rowID: wordID) where gloss.isPrimary {
                        glosses[gloss.lang] = gloss.text
                    }
                } else {
                    glosses[.en] = try row.decode(forColumn: "en")
                }
                return try ExampleWord(
                    word: row.decode(forColumn: "word"),
                    pinyinMarks: row.decode(forColumn: "pinyin_marks"),
                    gloss: withEnglishFallback(glosses)
                )
            }
    }

    static func readSentence(_ db: Database, rowID: Int64) throws -> Sentence? {
        try Row.fetchOne(db, sql: """
            SELECT hanzi, pinyin_marks, en, fr, es FROM sentence WHERE word_id = ?
            """, arguments: [rowID]).map { row in
                var translations: [Lang: String] = [:]
                for lang in Lang.allCases {
                    translations[lang] = try row.decode(forColumn: lang.rawValue)
                }
                return try Sentence(
                    hanzi: row.decode(forColumn: "hanzi"),
                    pinyinMarks: row.decode(forColumn: "pinyin_marks"),
                    translations: translations,
                    tokens: readSentenceTokens(db, rowID: rowID)
                )
            }
    }

    private static func readSentenceTokens(_ db: Database, rowID: Int64) throws -> [SentenceToken] {
        guard try db.tableExists("sentence_token") else { return [] }
        return try Row.fetchAll(db, sql: """
            SELECT t.text, t.start, t.item_kind, coalesce(w.word, c.char) AS item_key
            FROM sentence_token AS t
            LEFT JOIN word AS w ON t.item_kind = 'word' AND w.id = t.item_id AND w.is_card = 1
            LEFT JOIN character AS c ON t.item_kind = 'character' AND c.id = t.item_id
            WHERE t.word_id = ? ORDER BY t.position
            """, arguments: [rowID]).map { row in
                let kind = ItemKind(rawValue: try row.decode(forColumn: "item_kind"))
                let key: String? = try row.decode(forColumn: "item_key")
                return try SentenceToken(
                    text: row.decode(forColumn: "text"),
                    start: row.decode(forColumn: "start"),
                    itemID: kind.flatMap { kind in key.map { ItemID(kind: kind, key: $0) } }
                )
            }
    }

    private static func withEnglishFallback(_ glosses: [Lang: String]) -> [Lang: String] {
        guard let english = glosses[.en] else { return glosses }
        return Dictionary(uniqueKeysWithValues: Lang.allCases.map { ($0, glosses[$0] ?? english) })
    }
}
