import Foundation
import Synchronization

/// Whether a study item is a single character or a multi-character word card.
public enum ItemKind: String, CaseIterable, Sendable, Codable, Hashable {
    case character
    case word
}

/// Stable identifier for a study item, keyed by the character or word itself.
///
/// Database row ids never leave `ContentStore`; keying by `(kind, key)` keeps
/// learner progress attached across content rebuilds.
public struct ItemID: Sendable, Codable, Hashable {
    public var kind: ItemKind
    public var key: String

    public init(kind: ItemKind, key: String) {
        self.kind = kind
        self.key = key
    }
}

/// Spoken variety of a pronunciation entry.
///
/// Standard Putonghua (`.standard`) is always the default; all other cases are
/// optional regional or stylistic extras.
public enum Variety: String, CaseIterable, Sendable, Codable, Hashable {
    case standard
    case erhua
    case fullTone = "full_tone"
    case taiwan
    case southern
}

/// One pronunciation reading of an item, optionally linked to an audio key.
public struct Pronunciation: Sendable, Codable, Hashable {
    public var variety: Variety
    public var position: Int
    public var pinyin: String
    public var pinyinMarks: String
    public var audioKey: String?

    public init(
        variety: Variety,
        position: Int,
        pinyin: String,
        pinyinMarks: String,
        audioKey: String? = nil
    ) {
        self.variety = variety
        self.position = position
        self.pinyin = pinyin
        self.pinyinMarks = pinyinMarks
        self.audioKey = audioKey
    }
}

/// Supported gloss and translation languages.
public enum Lang: String, CaseIterable, CodingKeyRepresentable, Sendable, Codable, Hashable {
    case en
    case fr
    case es
}

/// A meaning gloss or accepted synonym in a single language.
public struct Gloss: Sendable, Codable, Hashable {
    public var lang: Lang
    public var text: String
    public var isPrimary: Bool

    public init(lang: Lang, text: String, isPrimary: Bool) {
        self.lang = lang
        self.text = text
        self.isPrimary = isPrimary
    }
}

/// An example word shown on the back of a character card.
public struct ExampleWord: Sendable, Codable, Hashable {
    public var word: String
    public var pinyinMarks: String
    public var gloss: [Lang: String]

    public init(word: String, pinyinMarks: String, gloss: [Lang: String]) {
        self.word = word
        self.pinyinMarks = pinyinMarks
        self.gloss = gloss
    }
}

/// A word, character, or punctuation mark in an example sentence.
public struct SentenceToken: Sendable, Codable, Hashable {
    public var text: String
    /// Zero-based Unicode scalar offset in the sentence.
    public var start: Int
    public var itemID: ItemID?

    public init(text: String, start: Int, itemID: ItemID? = nil) {
        self.text = text
        self.start = start
        self.itemID = itemID
    }
}

/// An example sentence shown on the back of a word card.
public struct Sentence: Sendable, Codable, Hashable {
    public var hanzi: String
    public var pinyinMarks: String
    public var translations: [Lang: String]
    public var tokens: [SentenceToken]

    public init(
        hanzi: String,
        pinyinMarks: String,
        translations: [Lang: String],
        tokens: [SentenceToken] = []
    ) {
        self.hanzi = hanzi
        self.pinyinMarks = pinyinMarks
        self.translations = translations
        self.tokens = tokens
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            hanzi: container.decode(String.self, forKey: .hanzi),
            pinyinMarks: container.decode(String.self, forKey: .pinyinMarks),
            translations: container.decode([Lang: String].self, forKey: .translations),
            tokens: container.decodeIfPresent([SentenceToken].self, forKey: .tokens) ?? []
        )
    }
}

/// A single character or word study item from the content database.
public struct Item: Identifiable, Sendable, Codable, Hashable {
    public var id: ItemID {
        didSet {
            switch id.kind {
            case .character:
                if category != nil {
                    category = nil
                }
            case .word:
                hasTranslations = Self.wordHasTranslations(glosses)
            }
        }
    }
    public var text: String
    public var rank: Int
    public var pronunciations: [Pronunciation]
    public var glosses: [Gloss] {
        didSet {
            if id.kind == .word {
                hasTranslations = Self.wordHasTranslations(glosses)
            }
        }
    }
    public var examples: [ExampleWord]
    public var sentence: Sentence?
    /// `false` for word cards that only ship with English glosses.
    ///
    /// For word cards this value is always derived from `glosses` (whether any
    /// non-English gloss is present), even when a conflicting flag is supplied.
    public var hasTranslations: Bool {
        didSet {
            if id.kind == .word {
                let derived = Self.wordHasTranslations(glosses)
                if hasTranslations != derived {
                    hasTranslations = derived
                }
            }
        }
    }
    /// Category id for a word card; `nil` for characters and uncategorised words.
    ///
    /// Character cards always normalise `category` to `nil` during initialisation,
    /// decoding, and mutation.
    public var category: String? {
        didSet {
            if id.kind == .character, category != nil {
                category = nil
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case text
        case rank
        case pronunciations
        case glosses
        case examples
        case sentence
        case hasTranslations
        case category
    }

    public init(
        id: ItemID,
        text: String,
        rank: Int,
        pronunciations: [Pronunciation],
        glosses: [Gloss],
        examples: [ExampleWord] = [],
        sentence: Sentence? = nil,
        hasTranslations: Bool? = nil,
        category: String? = nil
    ) {
        self.id = id
        self.text = text
        self.rank = rank
        self.pronunciations = pronunciations
        self.glosses = glosses
        self.examples = examples
        self.sentence = sentence
        self.hasTranslations = Self.resolvedHasTranslations(
            kind: id.kind,
            glosses: glosses,
            explicit: hasTranslations
        )
        self.category = Self.resolvedCategory(kind: id.kind, category: category)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(ItemID.self, forKey: .id)
        let text = try container.decode(String.self, forKey: .text)
        let rank = try container.decode(Int.self, forKey: .rank)
        let pronunciations = try container.decode([Pronunciation].self, forKey: .pronunciations)
        let glosses = try container.decode([Gloss].self, forKey: .glosses)
        let examples = try container.decode([ExampleWord].self, forKey: .examples)
        let sentence = try container.decodeIfPresent(Sentence.self, forKey: .sentence)
        let explicitHasTranslations = try container.decodeIfPresent(Bool.self, forKey: .hasTranslations)
        let category = try container.decodeIfPresent(String.self, forKey: .category)

        self.init(
            id: id,
            text: text,
            rank: rank,
            pronunciations: pronunciations,
            glosses: glosses,
            examples: examples,
            sentence: sentence,
            hasTranslations: explicitHasTranslations,
            category: category
        )
    }

    private static func resolvedHasTranslations(
        kind: ItemKind,
        glosses: [Gloss],
        explicit: Bool?
    ) -> Bool {
        switch kind {
        case .character:
            return explicit ?? true
        case .word:
            return wordHasTranslations(glosses)
        }
    }

    private static func resolvedCategory(kind: ItemKind, category: String?) -> String? {
        switch kind {
        case .character:
            return nil
        case .word:
            return category
        }
    }

    private static func wordHasTranslations(_ glosses: [Gloss]) -> Bool {
        glosses.contains {
            $0.lang != .en && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Standard Putonghua pronunciations ordered by `position`.
    public var standardPronunciations: [Pronunciation] {
        pronunciations
            .filter { $0.variety == .standard }
            .sorted { $0.position < $1.position }
    }

    /// Non-standard pronunciations matching the enabled varieties, ordered by `position`.
    public func variants(_ enabled: Set<Variety>) -> [Pronunciation] {
        pronunciations
            .filter { $0.variety != .standard && enabled.contains($0.variety) }
            .sorted { $0.position < $1.position }
    }

    /// Non-standard pronunciations for a single variety, ordered by `position`.
    public func variants(_ variety: Variety) -> [Pronunciation] {
        variants([variety])
    }
}

/// Spaced-repetition review grade.
public enum Rating: Int, CaseIterable, Sendable, Codable, Hashable {
    case again = 1
    case hard = 2
    case good = 3
    case easy = 4
}

/// Lifecycle state of a card in the learner's progress store.
public enum CardStatus: String, CaseIterable, Sendable, Codable, Hashable {
    case new
    case learning
    case review
    case learned
    case lapsed
}

/// Persisted scheduling state for one study item.
public struct CardState: Sendable, Codable, Hashable {
    public var item: ItemID
    public var status: CardStatus
    public var stability: Double
    public var difficulty: Double
    public var due: Date
    public var lastReview: Date?
    public var reps: Int
    public var lapses: Int
    public var step: Int

    public init(
        item: ItemID,
        status: CardStatus = .new,
        stability: Double = 0,
        difficulty: Double = 0,
        due: Date = .distantPast,
        lastReview: Date? = nil,
        reps: Int = 0,
        lapses: Int = 0,
        step: Int = 0
    ) {
        self.item = item
        self.status = status
        self.stability = stability
        self.difficulty = difficulty
        self.due = due
        self.lastReview = lastReview
        self.reps = reps
        self.lapses = lapses
        self.step = step
    }
}

/// Evaluation outcome for one answer field (pinyin or meaning).
public enum FieldVerdict: String, CaseIterable, Sendable, Codable, Hashable {
    case correct
    case partial
    case wrong
    case selfRated
}

/// Combined verdict for a learner's pinyin and meaning fields.
public struct AnswerVerdict: Sendable, Codable, Hashable {
    public var pinyin: FieldVerdict
    public var meaning: FieldVerdict
    public var note: String?
    /// Zero-based indexes of syllables whose typed tone did not match `matchedPronunciation`.
    public var toneMismatchSyllables: [Int]
    public var matchedPronunciation: Pronunciation?

    public init(
        pinyin: FieldVerdict,
        meaning: FieldVerdict,
        note: String? = nil,
        toneMismatchSyllables: [Int] = [],
        matchedPronunciation: Pronunciation? = nil
    ) {
        self.pinyin = pinyin
        self.meaning = meaning
        self.note = note
        self.toneMismatchSyllables = toneMismatchSyllables
        self.matchedPronunciation = matchedPronunciation
    }

    /// Preselected grade for typed answers per PLAN.md Spec 3:
    /// correct + correct = good, correct + partial = hard, anything else = again.
    public var rating: Rating {
        switch (pinyin, meaning) {
        case (.correct, .correct):
            return .good
        case (.correct, .partial):
            return .hard
        default:
            return .again
        }
    }
}

/// User-configurable study preferences.
public struct UserSettings: Sendable, Codable, Hashable {
    public var newCharactersPerDay: Int
    public var newWordsPerDay: Int
    /// Meaning languages in display order. Grading accepts every language whatever the order.
    public var displayLangs: [Lang]
    public var toneColours: Bool
    public var enabledVarieties: Set<Variety>
    public var desiredRetention: Double
    /// Off: the card has no answer fields; the learner flips it and grades themselves.
    public var typeAnswers: Bool
    public var showPinyin: Bool
    public var groupWords: Bool

    public init(
        newCharactersPerDay: Int = 10,
        newWordsPerDay: Int = 20,
        displayLangs: [Lang] = [.fr, .en],
        toneColours: Bool = true,
        enabledVarieties: Set<Variety> = [],
        desiredRetention: Double = 0.9,
        typeAnswers: Bool = true,
        showPinyin: Bool = true,
        groupWords: Bool = true
    ) {
        self.newCharactersPerDay = newCharactersPerDay
        self.newWordsPerDay = newWordsPerDay
        self.displayLangs = displayLangs
        self.toneColours = toneColours
        self.enabledVarieties = enabledVarieties
        self.desiredRetention = desiredRetention
        self.typeAnswers = typeAnswers
        self.showPinyin = showPinyin
        self.groupWords = groupWords
    }

    /// The daily number of new cards in one deck.
    public func newCardsPerDay(_ kind: ItemKind) -> Int {
        kind == .character ? newCharactersPerDay : newWordsPerDay
    }

    private enum CodingKeys: String, CodingKey {
        case newCharactersPerDay, newWordsPerDay, displayLangs, toneColours, enabledVarieties, desiredRetention
        case typeAnswers, showPinyin, groupWords
    }

    /// Settings saved by build 102 and earlier have no `typeAnswers`, `showPinyin` or `groupWords`;
    /// they take the defaults. Keys added later must be decoded the same way.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = UserSettings()
        self.init(
            newCharactersPerDay: try container.decode(Int.self, forKey: .newCharactersPerDay),
            newWordsPerDay: try container.decode(Int.self, forKey: .newWordsPerDay),
            displayLangs: try container.decode([Lang].self, forKey: .displayLangs),
            toneColours: try container.decodeIfPresent(Bool.self, forKey: .toneColours) ?? defaults.toneColours,
            enabledVarieties: try container.decode(Set<Variety>.self, forKey: .enabledVarieties),
            desiredRetention: try container.decode(Double.self, forKey: .desiredRetention),
            typeAnswers: try container.decodeIfPresent(Bool.self, forKey: .typeAnswers) ?? defaults.typeAnswers,
            showPinyin: try container.decodeIfPresent(Bool.self, forKey: .showPinyin) ?? defaults.showPinyin,
            groupWords: try container.decodeIfPresent(Bool.self, forKey: .groupWords) ?? defaults.groupWords
        )
    }
}

/// Stability threshold (in days) at or above which a card is considered learned.
public let learnedStabilityDays: Double = 21.0

/// Injectable wall clock for deterministic scheduling and session tests.
public protocol Clock: Sendable {
    var now: Date { get }
}

/// Production clock backed by the system wall clock.
public struct SystemClock: Clock {
    public init() {}

    public var now: Date {
        Date()
    }
}

/// Thread-safe settable clock for unit tests.
public final class TestClock: Clock, Sendable {
    private let storage: Mutex<Date>

    public init(now: Date = Date(timeIntervalSince1970: 0)) {
        self.storage = Mutex(now)
    }

    public var now: Date {
        get { storage.withLock { $0 } }
        set { storage.withLock { $0 = newValue } }
    }

    public func advance(by interval: TimeInterval) {
        storage.withLock { $0 = $0.addingTimeInterval(interval) }
    }
}
