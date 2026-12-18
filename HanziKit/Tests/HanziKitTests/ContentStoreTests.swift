import CryptoKit
import Foundation
import GRDB
import XCTest
@testable import HanziKit

@MainActor
final class ContentStoreTests: XCTestCase {
    private let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func fixtureURL() throws -> URL {
        try XCTUnwrap(Bundle.module.url(
            forResource: "content_fixture", withExtension: "sqlite", subdirectory: "Fixtures"
        ))
    }

    private func fixture() throws -> ContentStore {
        try ContentStore(path: fixtureURL().path)
    }

    func testRankedRowsAndMetadata() throws {
        let store = try fixture()
        let characters = store.characters(range: 1...60)
        XCTAssertEqual(characters.map(\.rank), Array(1...60))
        let ni = try XCTUnwrap(characters.dropFirst(3).first)
        XCTAssertEqual(ni.id, ItemID(kind: .character, key: "你"))
        XCTAssertEqual(ni.primaryPinyinMarks, "nǐ")
        XCTAssertEqual(ni.primaryGloss[.en], "you (informal, as opposed to courteous 您[nin2])")
        XCTAssertEqual(ni.primaryGloss[.fr], ni.primaryGloss[.en])
        XCTAssertEqual(ni.primaryGloss[.es], ni.primaryGloss[.en])

        XCTAssertTrue(store.words(range: 1...9).isEmpty)
        let words = store.words(range: 10...35)
        XCTAssertEqual(words.map(\.rank), [10, 22, 31, 34, 35])
        XCTAssertEqual(words.map(\.text), ["我们", "什么", "一个", "知道", "他们"])
        XCTAssertTrue(words.allSatisfy { $0.id == ItemID(kind: .word, key: $0.text) })
        XCTAssertTrue(store.characters(range: 0...0).isEmpty)
        XCTAssertEqual(store.characters(range: 4...4), [ni])
        XCTAssertEqual(store.characters(range: 1...Int.max).count, store.counts.characters)
        XCTAssertEqual(store.words(range: 1...Int.max).count, store.counts.wordCards)
        XCTAssertGreaterThan(store.counts.words, store.counts.wordCards)
        XCTAssertEqual(store.meta["schema_version"], "1")
        XCTAssertEqual(store.meta["word_count"], String(store.counts.words))
        XCTAssertNotNil(store.meta["sources"])
    }

    func testCharacterDetailsAndExampleWords() throws {
        let store = try fixture()
        let le = try XCTUnwrap(store.item(ItemID(kind: .character, key: "了")))
        XCTAssertEqual(le.pronunciations.map(\.pinyin), ["le5", "liao3", "liao4"])
        XCTAssertEqual(le.pronunciations.map(\.position), [0, 1, 2])
        XCTAssertTrue(le.pronunciations.allSatisfy { $0.variety == .standard })
        XCTAssertEqual(le.pronunciations.first?.audioKey, "syl/le5")
        XCTAssertNil(le.sentence)
        XCTAssertNil(le.category)

        let de = try XCTUnwrap(store.item(ItemID(kind: .character, key: "的")))
        XCTAssertEqual(de.examples.map(\.word), ["是的", "真的", "他妈的"])
        let ranked = try XCTUnwrap(de.examples.first)
        let rankedCard = try XCTUnwrap(store.item(ItemID(kind: .word, key: ranked.word)))
        XCTAssertEqual(ranked.pinyinMarks, "shì de")
        let english = try XCTUnwrap(rankedCard.glosses.first { $0.lang == .en && $0.isPrimary })
        XCTAssertEqual(ranked.gloss, [.en: english.text, .fr: english.text, .es: english.text])

        let ma = try XCTUnwrap(store.item(ItemID(kind: .character, key: "吗")))
        XCTAssertEqual(ma.examples.map(\.word), ["干吗", "吗啡", "吗啉"])
        let unranked = try XCTUnwrap(ma.examples.first { $0.word == "吗啡" })
        XCTAssertEqual(unranked.gloss[.en], "morphine (loanword)")
        XCTAssertEqual(unranked.gloss[.es], unranked.gloss[.en])
        XCTAssertNil(store.item(ItemID(kind: .word, key: unranked.word)))
    }

    func testWordDetailsVariantsAndUnlockKeys() throws {
        let store = try fixture()
        for (text, variety, numbered, characters): (String, Variety, String, Set<String>) in [
            ("垃圾", .taiwan, "le4 se4", ["垃", "圾"]),
            ("朋友", .fullTone, "peng2 you3", ["朋", "友"]),
            ("一点", .erhua, "yi1 dian3 r5", ["一", "点"]),
        ] {
            let id = ItemID(kind: .word, key: text)
            let item = try XCTUnwrap(store.item(id))
            XCTAssertEqual(item.id, id)
            XCTAssertEqual(item.pronunciations.map(\.variety), [.standard, variety])
            XCTAssertEqual(item.pronunciations.first?.audioKey, "word/\(text)")
            XCTAssertEqual(item.pronunciations.last?.pinyin, numbered)
            XCTAssertEqual(item.pronunciations.last?.audioKey, "var/\(variety.rawValue)/\(text)")
            XCTAssertEqual(Set(item.glosses.map(\.lang)), [.en])
            XCTAssertFalse(item.hasTranslations)
            XCTAssertTrue(item.examples.isEmpty)
            XCTAssertNil(item.sentence)
            XCTAssertNil(item.category)
            let ids = store.characterIDs(ofWord: id)
            XCTAssertEqual(ids, Set(characters.map { ItemID(kind: .character, key: $0) }))
            XCTAssertTrue(ids.allSatisfy { store.item($0) != nil })
        }

        let character = ItemID(kind: .character, key: "是")
        let shi = try XCTUnwrap(store.item(character))
        XCTAssertEqual(shi.pronunciations.map(\.variety), [.standard, .southern])
        XCTAssertEqual(shi.pronunciations.map(\.audioKey), ["syl/shi4", "syl/si4"])
        XCTAssertTrue(store.characterIDs(ofWord: character).isEmpty)
        XCTAssertNil(store.item(ItemID(kind: .word, key: "我")))
        XCTAssertNil(store.item(ItemID(kind: .character, key: "我们")))
        XCTAssertNil(store.item(ItemID(kind: .word, key: "' OR 1 = 1 --")))
    }

    func testSearchUsesSpellingPinyinAndAllGlosses() throws {
        let store = try fixture()
        let wo = ItemID(kind: .word, key: "我们")
        XCTAssertEqual(store.search(" 我们 ", kind: .word).first?.id, wo)
        XCTAssertTrue(store.search("我们", kind: .character).isEmpty)
        XCTAssertTrue(store.search("朋友", kind: .word).contains { $0.text == "朋友" })
        for query in ["ni", "NǏ", "ni3"] {
            XCTAssertTrue(store.search(query, kind: .character).contains { $0.text == "你" })
        }
        for query in ["nv", "nǚ", "nu:3"] {
            XCTAssertTrue(store.search(query, kind: .character).contains { $0.text == "女" })
        }
        for query in ["PENG YOU", "péngyou", "peng2 you5"] {
            XCTAssertTrue(store.search(query, kind: .word).contains { $0.text == "朋友" })
        }
        XCTAssertTrue(store.search("le se", kind: .word).contains { $0.text == "垃圾" })
        let garbage = try XCTUnwrap(store.search("ARBAG", kind: .word).first { $0.text == "垃圾" })
        XCTAssertEqual(garbage.primaryGloss, [.en: "trash", .fr: "trash", .es: "trash"])
        XCTAssertTrue(store.search("\n ", kind: .word).isEmpty)
        XCTAssertTrue(store.search("%_", kind: .word).isEmpty)
        let common = store.search("a", kind: .word)
        XCTAssertEqual(common.count, 100)
        XCTAssertEqual(Set(common.map(\.id)).count, 100)
        XCTAssertEqual(common.map(\.rank), common.map(\.rank).sorted())
    }

    func testReadsLeaveTheDatabaseHashUnchanged() throws {
        let url = try fixtureURL()
        let before = try SHA256.hash(data: Data(contentsOf: url))
        let store = try ContentStore(path: url.path)
        XCTAssertTrue(store.database.configuration.readonly)
        XCTAssertNotNil(store.item(ItemID(kind: .word, key: "垃圾")))
        XCTAssertEqual(store.characters(range: 1...60).count, 60)
        XCTAssertFalse(store.words(range: 1...80).isEmpty)
        XCTAssertFalse(store.search("trash", kind: .word).isEmpty)
        XCTAssertFalse(store.characterIDs(ofWord: ItemID(kind: .word, key: "朋友")).isEmpty)
        XCTAssertEqual(try SHA256.hash(data: Data(contentsOf: url)), before)
    }

    func testRealContentCountsTranslationBoundaryAndStableKeys() async throws {
        let url = repo.appendingPathComponent("Content/content.sqlite")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "Content/content.sqlite is absent")
        let store = try ContentStore(path: url.path)
        XCTAssertEqual(store.counts.characters, 3_800)
        XCTAssertEqual(store.counts.words, 9_500)

        // Gloss substrings for this query would fill the cap before any pinyin match by rank.
        let ou = store.search("ou", kind: .character)
        XCTAssertEqual(ou.count, 100)
        XCTAssertEqual(ou.prefix(6).map(\.text), ["噢", "欧", "偶", "呕", "殴", "鸥"])

        // The base database is English-only. This also checks translated cards after content-merge.
        let lastEarly = try XCTUnwrap(store.words(range: 1...3_000).last)
        let firstLate = try XCTUnwrap(store.words(range: 3_001...9_500).first)
        let early = try XCTUnwrap(store.item(lastEarly.id))
        let late = try XCTUnwrap(store.item(firstLate.id))
        let expected = try await store.database.read { db in
            let row = try XCTUnwrap(Row.fetchOne(db, sql: """
                SELECT w.has_translations, w.category, s.hanzi, s.pinyin_marks, s.en, s.fr, s.es,
                       fr.text AS french_gloss, es.text AS spanish_gloss
                FROM word AS w LEFT JOIN sentence AS s ON s.word_id = w.id
                LEFT JOIN gloss AS fr ON fr.item_kind = 'word' AND fr.item_id = w.id
                    AND fr.lang = 'fr' AND fr.position = 0
                LEFT JOIN gloss AS es ON es.item_kind = 'word' AND es.item_id = w.id
                    AND es.lang = 'es' AND es.position = 0
                WHERE w.word = ?
                """, arguments: [lastEarly.text]))
            let sentence = (row["hanzi"] as String?).map { hanzi in
                Sentence(hanzi: hanzi, pinyinMarks: row["pinyin_marks"], translations: [
                    .en: row["en"], .fr: row["fr"], .es: row["es"],
                ])
            }
            return (row["has_translations"] as Bool, row["category"] as String?,
                    [.fr: row["french_gloss"], .es: row["spanish_gloss"]] as [Lang: String?], sentence)
        }
        let (hasTranslations, category, primaryGlosses, sentence) = expected
        XCTAssertLessThanOrEqual(early.rank, 3_000)
        XCTAssertGreaterThan(late.rank, 3_000)
        XCTAssertEqual(early.hasTranslations, hasTranslations)
        XCTAssertEqual(early.category, category)
        for (lang, gloss) in primaryGlosses {
            XCTAssertEqual(lastEarly.primaryGloss[lang], gloss ?? lastEarly.primaryGloss[.en])
            if let gloss {
                XCTAssertTrue(early.glosses.contains(Gloss(lang: lang, text: gloss, isPrimary: true)))
                XCTAssertFalse(store.search(gloss, kind: .word).isEmpty)
            }
        }
        XCTAssertEqual(early.sentence?.hanzi, sentence?.hanzi)
        XCTAssertEqual(early.sentence?.pinyinMarks, sentence?.pinyinMarks)
        XCTAssertEqual(early.sentence?.translations, sentence?.translations)
        XCTAssertEqual(Set(late.glosses.map(\.lang)), [.en])
        XCTAssertFalse(late.hasTranslations)
        XCTAssertNil(late.sentence)
        XCTAssertEqual(firstLate.primaryGloss[.fr], firstLate.primaryGloss[.en])
        XCTAssertEqual(firstLate.primaryGloss[.es], firstLate.primaryGloss[.en])
        XCTAssertEqual(store.characterIDs(ofWord: ItemID(kind: .word, key: "人人")), [
            ItemID(kind: .character, key: "人"),
        ])

        // Progress saved against the sampled database resolves against the shipped database by key.
        let sampled = try fixture()
        let keys = sampled.characters(range: 1...10).map(\.id) + sampled.words(range: 1...60).map(\.id)
        XCTAssertEqual(keys.count, 20)
        let progress = try ProgressStore()
        for key in keys {
            let item = try XCTUnwrap(sampled.item(key))
            try await progress.save(state: CardState(item: item.id))
            let saved = try await progress.state(for: key)
            let savedKey = try XCTUnwrap(saved?.item)
            XCTAssertEqual(store.item(savedKey)?.id, key)
        }
    }

    func testSentenceLoadsTokensInOrderWithStableItemIDs() throws {
        let url = repo.appendingPathComponent("Content/content.sqlite")
        let store = try ContentStore(path: url.path)
        let word = ItemID(kind: .word, key: "我们")
        let sentence = try XCTUnwrap(store.item(word)?.sentence)
        XCTAssertEqual(sentence.tokens, [
            SentenceToken(text: "我们", start: 0, itemID: word),
            SentenceToken(text: "走", start: 2, itemID: ItemID(kind: .character, key: "走")),
            SentenceToken(text: "吧", start: 3, itemID: ItemID(kind: .character, key: "吧")),
            SentenceToken(text: "。", start: 4),
        ])
    }
}
