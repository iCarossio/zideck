import Foundation
import GRDB
import XCTest
@testable import HanziKit

final class LexiconTests: XCTestCase {
    private func repoLexiconURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // HanziKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // HanziKit
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("Content/lexicon.sqlite")
    }

    func testNormalizationMatchesLexiconSpec() {
        let cases: [(Lang, String, String)] = [
            (.en, "  \u{201C}To   the  CAFE\u{0301}!\u{201D}  ", "cafe"),
            (.en, "An automobile.", "automobile"),
            (.en, "A motor-car", "motorcar"),
            (.en, "in a flash", "in a flash"),
            (.en, "in the end", "in the end"),
            (.fr, "L\u{2019}\u{00C9}COLE !", "ecole"),
            (.fr, " l' \u{00E9}cole ", "ecole"),
            (.fr, "Se   r\u{00E9}veiller", "reveiller"),
            (.fr, "S\u{2019}HABILLER", "habiller"),
            (.fr, "des fois", "des fois"),
            (.fr, "Les  V\u{00C9}HICULES", "vehicules"),
            (.fr, "L\u{2019}eau-de-vie", "eaudevie"),
            (.fr, "l'", ""),
            (.fr, "se", ""),
            (.fr, "s'", ""),
            (.es, "\u{00A1}El \u{00C1}RBOL!", "arbol"),
            (.es, "Las   NI\u{00D1}AS.", "ninas"),
            (.es, "\u{00BF}Una canci\u{00F3}n?", "cancion"),
            (.es, "el", ""),
        ]
        for (lang, input, expected) in cases {
            XCTAssertEqual(
                TextNormalizer.normalizeForLexicon(input, lang: lang),
                expected,
                "\(lang.rawValue): \(input.debugDescription)"
            )
        }
    }

    func testNoLexiconAlwaysReturnsNil() {
        let lexicon = NoLexicon()
        XCTAssertNil(lexicon.relation("auto", "car", lang: "en"))
        XCTAssertNil(lexicon.relation("grignoter", "manger", lang: "fr"))
        XCTAssertNil(lexicon.relation("cachorro", "perro", lang: "es"))
        XCTAssertTrue(lexicon.languages(for: "car").isEmpty)
    }

    func testSQLiteLexiconLooksUpLanguageMembership() throws {
        let lexicon = try SQLiteLexicon(url: repoLexiconURL())
        XCTAssertEqual(lexicon.languages(for: "« Le COPAIN ! »"), [.fr])
        XCTAssertEqual(lexicon.languages(for: "fries"), [.en, .fr])
        XCTAssertTrue(lexicon.languages(for: "").isEmpty)
    }

    func testSQLiteLexiconOpensBundledDatabaseAndQueriesRelations() throws {
        let lexicon = try SQLiteLexicon(url: repoLexiconURL())

        // English: symmetric synonym & related, with input normalisation
        XCTAssertEqual(lexicon.relation("auto", "car", lang: "en"), .synonym)
        XCTAssertEqual(lexicon.relation("car", "auto", lang: "en"), .synonym)
        XCTAssertEqual(lexicon.relation("to jog", "to run", lang: "en"), .related)
        XCTAssertEqual(lexicon.relation("  THE  JOG! ", "run", lang: "en"), .related)

        // French: normalisation (articles, diacritics, reflexives) & relations
        XCTAssertEqual(lexicon.relation("grignoter", "manger", lang: "fr"), .related)
        XCTAssertEqual(lexicon.relation("L\u{2019}heureux", "content", lang: "fr"), .synonym)
        XCTAssertEqual(lexicon.relation("des fois", "parfois", lang: "fr"), .synonym)
        XCTAssertNil(lexicon.relation("fois", "parfois", lang: "fr"))
        XCTAssertEqual(lexicon.relation("fries", "pomme", lang: "fr"), .synonym)

        // Spanish: normalisation & relations
        XCTAssertEqual(lexicon.relation("\u{00A1}El cachorro!", "perro", lang: "es"), .related)
        XCTAssertEqual(lexicon.relation("cirujano", "m\u{00E9}dico", lang: "es"), .related)

        // Self-pairs, empty/bare articles, unsupported languages, unrelated words return nil
        XCTAssertNil(lexicon.relation("car", "car", lang: "en"))
        XCTAssertNil(lexicon.relation("the car", "CAR!", lang: "en"))
        XCTAssertNil(lexicon.relation("the", "car", lang: "en"))
        XCTAssertNil(lexicon.relation("el", "perro", lang: "es"))
        XCTAssertNil(lexicon.relation("auto", "car", lang: "de"))
        XCTAssertNil(lexicon.relation("dog", "train", lang: "en"))
    }

    func testSQLiteLexiconReadOnlyAndMissingFile() throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-lexicon-\(UUID().uuidString).sqlite")
        XCTAssertThrowsError(try SQLiteLexicon(url: missing))

        // Build a minimal lexicon database in a temporary directory and verify read-only access.
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-lexicon-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let writer = try DatabaseQueue(path: tempURL.path(percentEncoded: false))
        try writer.write { db in
            try db.execute(sql: """
                CREATE TABLE lemma (
                    id INTEGER PRIMARY KEY,
                    lang TEXT NOT NULL,
                    text TEXT NOT NULL,
                    UNIQUE(lang, text)
                );
                CREATE TABLE relation (
                    a INTEGER NOT NULL,
                    b INTEGER NOT NULL,
                    kind INTEGER NOT NULL,
                    PRIMARY KEY (a, b),
                    CHECK (a < b),
                    CHECK (kind IN (1, 2))
                ) WITHOUT ROWID;
                INSERT INTO lemma (id, lang, text) VALUES
                    (1, 'en', 'big'),
                    (2, 'en', 'large'),
                    (3, 'en', 'huge');
                INSERT INTO relation (a, b, kind) VALUES
                    (1, 2, 1),
                    (1, 3, 2);
                """)
        }

        let lexicon = try SQLiteLexicon(url: tempURL)
        XCTAssertEqual(lexicon.relation("BIG!", "the large", lang: "en"), .synonym)
        XCTAssertEqual(lexicon.relation("huge", "big", lang: "en"), .related)
        XCTAssertNil(lexicon.relation("large", "huge", lang: "en"))
    }
}
