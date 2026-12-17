import Foundation
import GRDB

/// Semantic relation between two lemmas in the offline lexicon.
public enum LexiconRelation: Int, Sendable, Equatable, Hashable {
    case synonym = 1
    case related = 2
}

/// Supplies offline lexical relations between two expressions in the same language.
public protocol LexiconProviding: Sendable {
    func relation(_ a: String, _ b: String, lang: String) -> LexiconRelation?

    /// Returns the supported languages in which the normalised input is a stored lemma.
    func languages(for text: String) -> Set<Lang>
}

public extension LexiconProviding {
    /// Providers without a vocabulary index supply no language evidence.
    func languages(for text: String) -> Set<Lang> {
        []
    }
}

/// Lexicon provider that always reports no relation.
public struct NoLexicon: LexiconProviding {
    public init() {}

    public func relation(_ a: String, _ b: String, lang: String) -> LexiconRelation? {
        nil
    }
}

/// Read-only GRDB-backed lookup into the bundled offline lexicon (`Content/lexicon.sqlite`).
public final class SQLiteLexicon: LexiconProviding, Sendable {
    private let database: DatabaseQueue

    public init(url: URL) throws {
        var configuration = Configuration()
        configuration.readonly = true
        self.database = try DatabaseQueue(path: url.path(percentEncoded: false), configuration: configuration)
    }

    public func languages(for text: String) -> Set<Lang> {
        let matches = try? database.read { db in
            try Lang.allCases.filter { language in
                let normalized = TextNormalizer.normalizeForLexicon(text, lang: language)
                return try Self.lemmaID(normalized, language: language, in: db) != nil
            }
        }
        return Set(matches ?? [])
    }

    public func relation(_ a: String, _ b: String, lang: String) -> LexiconRelation? {
        guard let language = Lang(rawValue: lang.lowercased()) else { return nil }
        let normalizedA = TextNormalizer.normalizeForLexicon(a, lang: language)
        let normalizedB = TextNormalizer.normalizeForLexicon(b, lang: language)
        guard !normalizedA.isEmpty, !normalizedB.isEmpty, normalizedA != normalizedB else { return nil }

        return try? database.read { db in
            guard let idA = try Self.lemmaID(normalizedA, language: language, in: db),
                  let idB = try Self.lemmaID(normalizedB, language: language, in: db),
                  idA != idB else {
                return nil
            }
            let low = min(idA, idB)
            let high = max(idA, idB)
            guard let kind = try Int.fetchOne(
                db,
                sql: "SELECT kind FROM relation WHERE a = ? AND b = ?",
                arguments: [low, high]
            ) else {
                return nil
            }
            return LexiconRelation(rawValue: kind)
        }
    }

    private static func lemmaID(_ text: String, language: Lang, in db: Database) throws -> Int64? {
        try Int64.fetchOne(
            db,
            sql: "SELECT id FROM lemma WHERE lang = ? AND text = ?",
            arguments: [language.rawValue, text]
        )
    }
}
