import Foundation
import XCTest
@testable import HanziKit

final class ModelsTests: XCTestCase {
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    // MARK: - Grade mapping (PLAN.md Spec 3)

    func testAnswerVerdictGradeMappingTable() {
        let expected: [(FieldVerdict, FieldVerdict, Rating)] = [
            (.correct, .correct, .good),
            (.correct, .partial, .hard),
            (.correct, .wrong, .again),
            (.correct, .selfRated, .again),
            (.partial, .correct, .again),
            (.partial, .partial, .again),
            (.partial, .wrong, .again),
            (.partial, .selfRated, .again),
            (.wrong, .correct, .again),
            (.wrong, .partial, .again),
            (.wrong, .wrong, .again),
            (.wrong, .selfRated, .again),
            (.selfRated, .correct, .again),
            (.selfRated, .partial, .again),
            (.selfRated, .wrong, .again),
            (.selfRated, .selfRated, .again),
        ]

        XCTAssertEqual(
            expected.count,
            FieldVerdict.allCases.count * FieldVerdict.allCases.count
        )

        for (pinyin, meaning, expectedRating) in expected {
            let verdict = AnswerVerdict(pinyin: pinyin, meaning: meaning)
            XCTAssertEqual(
                verdict.rating,
                expectedRating,
                "Expected (\(pinyin), \(meaning)) -> \(expectedRating)"
            )
        }
    }

    // MARK: - Defaults and variants

    func testUserSettingsDefaultsHaveNoEnabledVariants() {
        let settings = UserSettings()

        XCTAssertEqual(settings.newCharactersPerDay, 10)
        XCTAssertEqual(settings.newWordsPerDay, 20)
        XCTAssertEqual(settings.displayLangs, [.fr, .en])
        XCTAssertTrue(settings.toneColours)
        XCTAssertTrue(settings.enabledVarieties.isEmpty)
        XCTAssertEqual(settings.desiredRetention, 0.9, accuracy: 1e-12)
        XCTAssertTrue(settings.typeAnswers)
        XCTAssertTrue(settings.showPinyin)
        XCTAssertTrue(settings.groupWords)
    }

    func testUserSettingsSavedByBuild102DecodeWithNewDefaults() throws {
        // The settings JSON build 102 writes: no typeAnswers, showPinyin or groupWords keys.
        let saved = Data("""
            {"newCharactersPerDay":7,"newWordsPerDay":12,"displayLangs":["en","es"],"toneColours":false,\
            "enabledVarieties":["erhua"],"desiredRetention":0.9}
            """.utf8)
        let settings = try JSONDecoder().decode(UserSettings.self, from: saved)

        XCTAssertEqual(settings, UserSettings(
            newCharactersPerDay: 7, newWordsPerDay: 12, displayLangs: [.en, .es], toneColours: false,
            enabledVarieties: [.erhua], desiredRetention: 0.9, typeAnswers: true, showPinyin: true, groupWords: true
        ))
    }

    func testItemStandardPronunciationsOrderingWithPolyphone() {
        // Source-backed polyphone from CC-CEDICT (`行`: xing2, hang2) and audio-cmn (`cmn-xing2`, `cmn-hang2`).
        let xing = Item(
            id: ItemID(kind: .character, key: "行"),
            text: "行",
            rank: 112,
            pronunciations: [
                Pronunciation(
                    variety: .standard,
                    position: 1,
                    pinyin: "hang2",
                    pinyinMarks: "háng",
                    audioKey: "cmn-hang2"
                ),
                Pronunciation(
                    variety: .standard,
                    position: 0,
                    pinyin: "xing2",
                    pinyinMarks: "xíng",
                    audioKey: "cmn-xing2"
                ),
            ],
            glosses: [
                Gloss(lang: .en, text: "to walk", isPrimary: true),
                Gloss(lang: .en, text: "row", isPrimary: false),
            ]
        )

        XCTAssertEqual(xing.standardPronunciations.map(\.position), [0, 1])
        XCTAssertEqual(xing.standardPronunciations.map(\.pinyin), ["xing2", "hang2"])
        XCTAssertEqual(xing.standardPronunciations.first?.audioKey, "cmn-xing2")
        XCTAssertTrue(xing.variants(Set(Variety.allCases)).isEmpty)
        XCTAssertTrue(xing.hasTranslations)

        // Source-backed polyphone with Taiwan variant from CC-CEDICT (`和`: he2, he4, Taiwan pr. [han4]).
        let he = Item(
            id: ItemID(kind: .character, key: "和"),
            text: "和",
            rank: 24,
            pronunciations: [
                Pronunciation(
                    variety: .taiwan,
                    position: 0,
                    pinyin: "han4",
                    pinyinMarks: "hàn",
                    audioKey: "cmn-han4"
                ),
                Pronunciation(
                    variety: .standard,
                    position: 1,
                    pinyin: "he4",
                    pinyinMarks: "hè",
                    audioKey: "cmn-he4"
                ),
                Pronunciation(
                    variety: .standard,
                    position: 0,
                    pinyin: "he2",
                    pinyinMarks: "hé",
                    audioKey: "cmn-he2"
                ),
            ],
            glosses: [
                Gloss(lang: .en, text: "and", isPrimary: true),
                Gloss(lang: .fr, text: "et", isPrimary: true),
                Gloss(lang: .es, text: "y", isPrimary: true),
            ]
        )

        XCTAssertEqual(he.standardPronunciations.map(\.pinyin), ["he2", "he4"])
        XCTAssertTrue(he.variants(UserSettings().enabledVarieties).isEmpty)
        XCTAssertEqual(he.variants(.taiwan).map(\.pinyin), ["han4"])
    }

    func testItemVariantHelpersAndHasTranslationsDerivation() {
        // Source-backed CC-CEDICT entry: `垃圾 垃圾 [la1 ji1] /trash/refuse/garbage/(coll.) of poor quality/Taiwan pr. [le4 se4]/`
        // Word audio key follows hugolpz/audio-cmn (`cmn-垃圾`).
        let rubbish = Item(
            id: ItemID(kind: .word, key: "垃圾"),
            text: "垃圾",
            rank: 1850,
            pronunciations: [
                Pronunciation(
                    variety: .taiwan,
                    position: 0,
                    pinyin: "le4 se4",
                    pinyinMarks: "lèsè",
                    audioKey: nil
                ),
                Pronunciation(
                    variety: .standard,
                    position: 0,
                    pinyin: "la1 ji1",
                    pinyinMarks: "lājī",
                    audioKey: "cmn-垃圾"
                ),
            ],
            glosses: [
                Gloss(lang: .en, text: "trash", isPrimary: true),
                Gloss(lang: .en, text: "refuse", isPrimary: false),
                Gloss(lang: .en, text: "garbage", isPrimary: false),
            ],
            category: "home"
        )

        // English-only word initialized without `hasTranslations` derives `false`.
        XCTAssertFalse(rubbish.hasTranslations)

        // Standard reading is always returned as primary regardless of input order.
        XCTAssertEqual(rubbish.standardPronunciations.map(\.pinyin), ["la1 ji1"])
        XCTAssertEqual(rubbish.standardPronunciations.first?.audioKey, "cmn-垃圾")

        // With default settings, no variants are returned.
        let defaults = UserSettings()
        XCTAssertTrue(rubbish.variants(defaults.enabledVarieties).isEmpty)

        // Enabling standard in a set never returns standard as a variant.
        XCTAssertTrue(rubbish.variants([.standard]).isEmpty)
        XCTAssertTrue(rubbish.variants(.standard).isEmpty)

        // Enabling Taiwan returns the attested `lèsè` reading; unrelated varieties return empty.
        XCTAssertEqual(rubbish.variants([.taiwan]).map(\.pinyinMarks), ["lèsè"])
        XCTAssertEqual(rubbish.variants(.taiwan).map(\.pinyinMarks), ["lèsè"])
        XCTAssertTrue(rubbish.variants([.erhua, .southern]).isEmpty)

        // Source-backed southern accent example from PLAN.md Spec 7 (`是`: shi4 -> si4) and audio-cmn (`cmn-shi4`, `cmn-si4`).
        let shi = Item(
            id: ItemID(kind: .character, key: "是"),
            text: "是",
            rank: 4,
            pronunciations: [
                Pronunciation(
                    variety: .southern,
                    position: 0,
                    pinyin: "si4",
                    pinyinMarks: "sì",
                    audioKey: "cmn-si4"
                ),
                Pronunciation(
                    variety: .standard,
                    position: 0,
                    pinyin: "shi4",
                    pinyinMarks: "shì",
                    audioKey: "cmn-shi4"
                ),
            ],
            glosses: [
                Gloss(lang: .en, text: "to be", isPrimary: true),
                Gloss(lang: .fr, text: "être", isPrimary: true),
                Gloss(lang: .es, text: "ser", isPrimary: true),
            ]
        )

        XCTAssertEqual(shi.standardPronunciations.map(\.pinyin), ["shi4"])
        XCTAssertTrue(shi.variants(defaults.enabledVarieties).isEmpty)
        XCTAssertEqual(shi.variants(Set(Variety.allCases)).map(\.variety), [.southern])
        XCTAssertEqual(shi.variants(.southern).map(\.pinyinMarks), ["sì"])

        // English-only word initialized with a conflicting `hasTranslations: true` still derives `false`.
        var rubbishWithConflictingFlag = Item(
            id: ItemID(kind: .word, key: "垃圾"),
            text: "垃圾",
            rank: 1850,
            pronunciations: rubbish.pronunciations,
            glosses: rubbish.glosses,
            hasTranslations: true,
            category: "home"
        )
        XCTAssertFalse(rubbishWithConflictingFlag.hasTranslations)

        // Post-init mutation cannot mark an English-only word as translated.
        rubbishWithConflictingFlag.hasTranslations = true
        XCTAssertFalse(rubbishWithConflictingFlag.hasTranslations)

        // Translated word initialized without `hasTranslations` or with conflicting `false` derives `true`.
        var translatedWord = Item(
            id: ItemID(kind: .word, key: "朋友"),
            text: "朋友",
            rank: 210,
            pronunciations: [
                Pronunciation(
                    variety: .standard,
                    position: 0,
                    pinyin: "peng2 you5",
                    pinyinMarks: "péngyou",
                    audioKey: "cmn-朋友"
                ),
            ],
            glosses: [
                Gloss(lang: .en, text: "friend", isPrimary: true),
                Gloss(lang: .fr, text: "ami", isPrimary: true),
            ]
        )
        XCTAssertTrue(translatedWord.hasTranslations)

        let translatedWordConflictingFalse = Item(
            id: translatedWord.id,
            text: translatedWord.text,
            rank: translatedWord.rank,
            pronunciations: translatedWord.pronunciations,
            glosses: translatedWord.glosses,
            hasTranslations: false
        )
        XCTAssertTrue(translatedWordConflictingFalse.hasTranslations)

        // Removing non-English glosses updates `hasTranslations` to `false`.
        translatedWord.glosses = [Gloss(lang: .en, text: "friend", isPrimary: true)]
        XCTAssertFalse(translatedWord.hasTranslations)

        // Explicit `hasTranslations` overrides remain honored for character cards.
        let explicitFalse = Item(
            id: ItemID(kind: .character, key: "是"),
            text: "是",
            rank: 4,
            pronunciations: shi.pronunciations,
            glosses: shi.glosses,
            hasTranslations: false
        )
        XCTAssertFalse(explicitFalse.hasTranslations)
    }

    func testCharacterItemCategoryInvariant() throws {
        // Source-backed CC-CEDICT character `好` (`hao3`, `hao4`) supplied with a word category.
        var character = Item(
            id: ItemID(kind: .character, key: "好"),
            text: "好",
            rank: 25,
            pronunciations: [
                Pronunciation(
                    variety: .standard,
                    position: 0,
                    pinyin: "hao3",
                    pinyinMarks: "hǎo",
                    audioKey: "cmn-hao3"
                ),
                Pronunciation(
                    variety: .standard,
                    position: 1,
                    pinyin: "hao4",
                    pinyinMarks: "hào",
                    audioKey: "cmn-hao4"
                ),
            ],
            glosses: [
                Gloss(lang: .en, text: "good", isPrimary: true),
                Gloss(lang: .fr, text: "bon", isPrimary: true),
                Gloss(lang: .es, text: "bueno", isPrimary: true),
            ],
            category: "describing"
        )

        // Initializer drops any category supplied for a character card.
        XCTAssertNil(character.category)

        // Direct mutation cannot assign a category to a character card.
        character.category = "describing"
        XCTAssertNil(character.category)

        // Decoding JSON containing a non-nil category on a character card normalises it to nil.
        let encoded = try XCTUnwrap(String(data: encoder.encode(character), encoding: .utf8))
        let tamperedJSON = encoded.replacingOccurrences(
            of: "\"examples\":[],",
            with: "\"category\":\"describing\",\"examples\":[],"
        )
        XCTAssertTrue(tamperedJSON.contains("\"category\":\"describing\""))
        let decoded = try decoder.decode(Item.self, from: Data(tamperedJSON.utf8))
        XCTAssertNil(decoded.category)
        XCTAssertEqual(decoded, character)

        // Mutating a categorised word's `id` or `id.kind` to `.character` clears `category`.
        var wordReassigned = Item(
            id: ItemID(kind: .word, key: "朋友"),
            text: "朋友",
            rank: 210,
            pronunciations: [
                Pronunciation(
                    variety: .standard,
                    position: 0,
                    pinyin: "peng2 you5",
                    pinyinMarks: "péngyou",
                    audioKey: "cmn-朋友"
                ),
            ],
            glosses: [
                Gloss(lang: .en, text: "friend", isPrimary: true),
            ],
            category: "people"
        )
        XCTAssertEqual(wordReassigned.category, "people")
        wordReassigned.category = "family"
        XCTAssertEqual(wordReassigned.category, "family")
        wordReassigned.id = ItemID(kind: .character, key: "好")
        XCTAssertNil(wordReassigned.category)

        var wordKindMutated = Item(
            id: ItemID(kind: .word, key: "朋友"),
            text: "朋友",
            rank: 210,
            pronunciations: wordReassigned.pronunciations,
            glosses: wordReassigned.glosses,
            category: "people"
        )
        XCTAssertEqual(wordKindMutated.category, "people")
        wordKindMutated.id.kind = .character
        XCTAssertNil(wordKindMutated.category)
    }

    func testEnumRawValuesAndConstants() {
        XCTAssertEqual(ItemKind.character.rawValue, "character")
        XCTAssertEqual(ItemKind.word.rawValue, "word")

        XCTAssertEqual(
            Variety.allCases.map(\.rawValue),
            ["standard", "erhua", "full_tone", "taiwan", "southern"]
        )

        XCTAssertEqual(Lang.allCases.map(\.rawValue), ["en", "fr", "es"])

        XCTAssertEqual(Rating.again.rawValue, 1)
        XCTAssertEqual(Rating.hard.rawValue, 2)
        XCTAssertEqual(Rating.good.rawValue, 3)
        XCTAssertEqual(Rating.easy.rawValue, 4)

        XCTAssertEqual(
            CardStatus.allCases.map(\.rawValue),
            ["new", "learning", "review", "learned", "lapsed"]
        )

        XCTAssertEqual(learnedStabilityDays, 21.0)
    }

    // MARK: - Codable round trips

    func testCodableRoundTripCharacterItem() throws {
        // Source-backed CC-CEDICT character `行` (`xing2`, `hang2`), example word `银行`, and audio-cmn syllable keys.
        let character = Item(
            id: ItemID(kind: .character, key: "行"),
            text: "行",
            rank: 112,
            pronunciations: [
                Pronunciation(
                    variety: .standard,
                    position: 0,
                    pinyin: "xing2",
                    pinyinMarks: "xíng",
                    audioKey: "cmn-xing2"
                ),
                Pronunciation(
                    variety: .standard,
                    position: 1,
                    pinyin: "hang2",
                    pinyinMarks: "háng",
                    audioKey: "cmn-hang2"
                ),
            ],
            glosses: [
                Gloss(lang: .en, text: "to walk", isPrimary: true),
                Gloss(lang: .fr, text: "marcher", isPrimary: true),
                Gloss(lang: .es, text: "caminar", isPrimary: true),
                Gloss(lang: .en, text: "row", isPrimary: false),
            ],
            examples: [
                ExampleWord(
                    word: "银行",
                    pinyinMarks: "yínháng",
                    gloss: [.en: "bank", .fr: "banque", .es: "banco"]
                ),
            ],
            sentence: nil,
            category: nil
        )

        let data = try encoder.encode(character)
        let decoded = try decoder.decode(Item.self, from: data)
        XCTAssertEqual(decoded, character)
        XCTAssertTrue(decoded.hasTranslations)
        XCTAssertNil(decoded.category)

        // Verify `[Lang: String]` encodes as a JSON object keyed by language code.
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(json.contains("\"en\":\"bank\""))
        XCTAssertTrue(json.contains("\"fr\":\"banque\""))
        XCTAssertTrue(json.contains("\"es\":\"banco\""))
    }

    func testCodableRoundTripWordItemWithSentenceAndCategory() throws {
        // Source-backed CC-CEDICT `朋友` (`peng2 you5`, full-tone `peng2 you3`), audio-cmn `cmn-朋友`,
        // and the example sentence from `docs/design/screens/WordBack.dc.html`.
        let word = Item(
            id: ItemID(kind: .word, key: "朋友"),
            text: "朋友",
            rank: 210,
            pronunciations: [
                Pronunciation(
                    variety: .standard,
                    position: 0,
                    pinyin: "peng2 you5",
                    pinyinMarks: "péngyou",
                    audioKey: "cmn-朋友"
                ),
                Pronunciation(
                    variety: .fullTone,
                    position: 0,
                    pinyin: "peng2 you3",
                    pinyinMarks: "péngyǒu",
                    audioKey: nil
                ),
            ],
            glosses: [
                Gloss(lang: .en, text: "friend", isPrimary: true),
                Gloss(lang: .fr, text: "ami", isPrimary: true),
                Gloss(lang: .es, text: "amigo", isPrimary: true),
            ],
            examples: [],
            sentence: Sentence(
                hanzi: "他是我的朋友。",
                pinyinMarks: "tā shì wǒ de péngyou.",
                translations: [
                    .en: "He is my friend.",
                    .fr: "C'est mon ami.",
                    .es: "Él es mi amigo.",
                ]
            ),
            category: "people"
        )

        let decoded = try roundTrip(word)
        XCTAssertEqual(decoded, word)
        XCTAssertTrue(decoded.hasTranslations)
        XCTAssertEqual(decoded.category, "people")
        XCTAssertEqual(decoded.variants(.fullTone).first?.pinyinMarks, "péngyǒu")

        // Source-backed CC-CEDICT `一点` / erhua variant `一点儿` (`PLAN.md` Spec 7);
        // `hugolpz/audio-cmn` provides `cmn-一点儿` and no `cmn-一点` recording.
        let erhuaWord = Item(
            id: ItemID(kind: .word, key: "一点"),
            text: "一点",
            rank: 150,
            pronunciations: [
                Pronunciation(
                    variety: .standard,
                    position: 0,
                    pinyin: "yi1 dian3",
                    pinyinMarks: "yīdiǎn",
                    audioKey: nil
                ),
                Pronunciation(
                    variety: .erhua,
                    position: 0,
                    pinyin: "yi1 dianr3",
                    pinyinMarks: "yīdiǎnr",
                    audioKey: "cmn-一点儿"
                ),
            ],
            glosses: [
                Gloss(lang: .en, text: "a bit", isPrimary: true),
                Gloss(lang: .fr, text: "un peu", isPrimary: true),
                Gloss(lang: .es, text: "un poco", isPrimary: true),
            ],
            category: "numbers"
        )
        let decodedErhua = try roundTrip(erhuaWord)
        XCTAssertEqual(decodedErhua, erhuaWord)
        XCTAssertTrue(decodedErhua.hasTranslations)
        XCTAssertNil(decodedErhua.standardPronunciations.first?.audioKey)
        XCTAssertEqual(decodedErhua.variants(.erhua).first?.pinyinMarks, "yīdiǎnr")
        XCTAssertEqual(decodedErhua.variants(.erhua).first?.audioKey, "cmn-一点儿")

        // Source-backed CC-CEDICT English-only word (`垃圾`: la1 ji1, Taiwan pr. le4 se4), initialized
        // without supplying `hasTranslations` so the derived value (`false`) is verified through Codable.
        let englishOnlyWord = Item(
            id: ItemID(kind: .word, key: "垃圾"),
            text: "垃圾",
            rank: 1850,
            pronunciations: [
                Pronunciation(
                    variety: .standard,
                    position: 0,
                    pinyin: "la1 ji1",
                    pinyinMarks: "lājī",
                    audioKey: "cmn-垃圾"
                ),
                Pronunciation(
                    variety: .taiwan,
                    position: 0,
                    pinyin: "le4 se4",
                    pinyinMarks: "lèsè",
                    audioKey: nil
                ),
            ],
            glosses: [
                Gloss(lang: .en, text: "trash", isPrimary: true),
                Gloss(lang: .en, text: "refuse", isPrimary: false),
                Gloss(lang: .en, text: "garbage", isPrimary: false),
            ],
            category: "home"
        )
        XCTAssertFalse(englishOnlyWord.hasTranslations)
        let decodedEnglishOnly = try roundTrip(englishOnlyWord)
        XCTAssertEqual(decodedEnglishOnly, englishOnlyWord)
        XCTAssertFalse(decodedEnglishOnly.hasTranslations)

        // Decoding JSON that claims `"hasTranslations":true` for an English-only word still resolves to `false`.
        let encodedEnglishOnly = try XCTUnwrap(String(data: encoder.encode(englishOnlyWord), encoding: .utf8))
        let tamperedJSON = encodedEnglishOnly.replacingOccurrences(
            of: "\"hasTranslations\":false",
            with: "\"hasTranslations\":true"
        )
        XCTAssertTrue(tamperedJSON.contains("\"hasTranslations\":true"))
        let decodedTampered = try decoder.decode(Item.self, from: Data(tamperedJSON.utf8))
        XCTAssertFalse(decodedTampered.hasTranslations)
        XCTAssertEqual(decodedTampered, englishOnlyWord)
    }

    func testCodableRoundTripCardStateAnswerVerdictAndUserSettings() throws {
        let due = Date(timeIntervalSince1970: 1_765_800_000)
        let lastReview = Date(timeIntervalSince1970: 1_765_713_600)
        let state = CardState(
            item: ItemID(kind: .character, key: "你"),
            status: .learned,
            stability: 24.5,
            difficulty: 4.2,
            due: due,
            lastReview: lastReview,
            reps: 5,
            lapses: 1,
            step: 0
        )
        XCTAssertEqual(try roundTrip(state), state)

        let newState = CardState(item: ItemID(kind: .word, key: "我们"), due: due)
        XCTAssertEqual(newState.status, .new)
        XCTAssertNil(newState.lastReview)
        XCTAssertEqual(try roundTrip(newState), newState)

        let verdict = AnswerVerdict(
            pinyin: .correct,
            meaning: .partial,
            note: "Standard reading is lājī",
            toneMismatchSyllables: [1]
        )
        let decodedVerdict = try roundTrip(verdict)
        XCTAssertEqual(decodedVerdict, verdict)
        XCTAssertEqual(decodedVerdict.rating, .hard)

        let defaultSettings = UserSettings()
        XCTAssertEqual(try roundTrip(defaultSettings), defaultSettings)

        let customSettings = UserSettings(
            newCharactersPerDay: 15,
            newWordsPerDay: 25,
            displayLangs: [.fr, .en, .es],
            toneColours: false,
            enabledVarieties: [.erhua, .taiwan],
            desiredRetention: 0.85,
            typeAnswers: false,
            showPinyin: false,
            groupWords: false
        )
        XCTAssertEqual(try roundTrip(customSettings), customSettings)
    }

    // MARK: - Clock

    func testSystemClockAndTestClock() {
        let before = Date()
        let systemNow = SystemClock().now
        let after = Date()
        XCTAssertGreaterThanOrEqual(systemNow, before)
        XCTAssertLessThanOrEqual(systemNow, after)

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let testClock = TestClock(now: t0)
        let clock: any Clock = testClock
        XCTAssertEqual(clock.now, t0)

        testClock.advance(by: 600)
        XCTAssertEqual(clock.now, t0.addingTimeInterval(600))

        let t1 = Date(timeIntervalSince1970: 1_700_100_000)
        testClock.now = t1
        XCTAssertEqual(clock.now, t1)
    }

    // MARK: - Fixtures resource bundle

    func testFixturesDirectoryBundled() {
        let fixturesURL = Bundle.module.url(forResource: "Fixtures", withExtension: nil)
        XCTAssertNotNil(fixturesURL)
    }

    // MARK: - Contract conformances

    func testAllModelTypesConformToSendableCodableHashable() {
        func verify<T: Sendable & Codable & Hashable>(_: T.Type) {}

        verify(ItemKind.self)
        verify(ItemID.self)
        verify(Variety.self)
        verify(Pronunciation.self)
        verify(Lang.self)
        verify(Gloss.self)
        verify(ExampleWord.self)
        verify(Sentence.self)
        verify(Item.self)
        verify(Rating.self)
        verify(CardStatus.self)
        verify(CardState.self)
        verify(FieldVerdict.self)
        verify(AnswerVerdict.self)
        verify(UserSettings.self)

        // Verify ItemID equality/hashing uses (kind, key).
        let charID = ItemID(kind: .character, key: "好")
        let wordID = ItemID(kind: .word, key: "好")
        XCTAssertNotEqual(charID, wordID)
        XCTAssertEqual(Set([charID, charID, wordID]).count, 2)
    }

    // MARK: - Helpers

    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        let data = try encoder.encode(value)
        return try decoder.decode(T.self, from: data)
    }
}
