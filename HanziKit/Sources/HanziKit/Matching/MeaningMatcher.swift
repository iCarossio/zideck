import Foundation
import NaturalLanguage
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Supplies a word-embedding distance when both expressions have vectors.
public protocol EmbeddingProviding: Sendable {
    func distance(from answer: String, to gloss: String, language: Lang) -> Double?
}

public struct NoEmbeddings: EmbeddingProviding {
    public init() {}

    public func distance(from answer: String, to gloss: String, language: Lang) -> Double? {
        nil
    }
}

/// Uses the system's available word embeddings. Missing resources or vocabulary are skipped.
public struct SystemEmbeddings: EmbeddingProviding {
    public init() {}

    public func distance(from answer: String, to gloss: String, language: Lang) -> Double? {
        guard let embedding = NLEmbedding.wordEmbedding(for: language.naturalLanguage),
              embedding.contains(answer), embedding.contains(gloss)
        else { return nil }
        return embedding.distance(between: answer, and: gloss)
    }
}

/// Checks a typed meaning against the card's glosses and accepted synonyms.
public struct MeaningMatcher: Sendable {
    // Measured with cosine distance on the tuning records. See docs/notes/ANT-2510.md.
    static let correctDistance = 0.70
    static let partialDistance = 0.75

    private let embeddings: any EmbeddingProviding
    private let lexicon: any LexiconProviding

    public init(
        embeddings: any EmbeddingProviding = SystemEmbeddings(),
        lexicon: any LexiconProviding = NoLexicon()
    ) {
        self.embeddings = embeddings
        self.lexicon = lexicon
    }

    public func check(answer: String, glosses: [Gloss]) -> (verdict: FieldVerdict, matched: Gloss?) {
        let input = TextNormalizer.prepare(answer)
        let answers = Dictionary(uniqueKeysWithValues: Set(glosses.map(\.lang)).map { language in
            (language, TextNormalizer.prepare(answer, language: language))
        })
        // A one-letter answer is only accepted as an exact gloss ("I" for 我); the lenient layers need more.
        let exactCandidates = glosses.compactMap { gloss -> Candidate? in
            guard let typed = answers[gloss.lang], !typed.normalized.isEmpty else { return nil }
            let rawGloss = TextNormalizer.removingParentheticals(gloss.text)
            let text = TextNormalizer.prepare(rawGloss, language: gloss.lang)
            let reflexiveMatch = gloss.lang == .es ? Self.spanishReflexiveMatch(input.surface, gloss: text.words) : nil
            guard !text.normalized.isEmpty, reflexiveMatch != .wrong else { return nil }
            return Candidate(gloss: gloss, rawGloss: rawGloss, text: text, answer: typed, reflexiveMatch: reflexiveMatch)
        }
        if let match = exactCandidates.first(where: { $0.text.normalized == $0.answer.normalized }) {
            return (.correct, match.gloss)
        }
        let candidates = exactCandidates.filter(\.answer.isMeaningful)
        // A bare article can also spell a gloss in another language (e.g. FR "thé").
        // Require an exact match for that ambiguity before trying lenient layers.
        guard !candidates.isEmpty,
              !TextNormalizer.isSingleArticleOrMarker(answer),
              input.isMeaningful
        else { return (.wrong, nil) }

        // An answer that negates an accepted gloss ("unnecessary" for "necessary") is wrong,
        // even when a lenient layer could relate it to another gloss of the card ("necessity").
        if candidates.contains(where: {
            Self.differsByNegatingPrefix($0.answer.words, $0.text.words, language: $0.gloss.lang)
        }) {
            return (.wrong, nil)
        }

        let typos = candidates.lazy.filter {
            $0.typoLimit > 0
                && !Self.differsByNegatingPrefix($0.answer.words, $0.text.words, language: $0.gloss.lang)
                && Self.editDistance($0.answer.normalized, $0.text.normalized, atMost: $0.typoLimit)
        }
        if let match = typos.first {
            if match.text.letterCount >= 4 || !Self.isRecognizedForeignWord(input.surface) {
                return (.correct, match.gloss)
            }
            if let longerMatch = typos.first(where: { $0.text.letterCount >= 4 }) {
                return (.correct, longerMatch.gloss)
            }
        }

        var taggedAnswers: [Lang: [Word]] = [:]
        let taggedCandidates = candidates.map { candidate in
            let language = candidate.gloss.lang
            if taggedAnswers[language] == nil {
                taggedAnswers[language] = Self.words(in: candidate.answer.surface, language: language)
            }
            return (candidate, Self.words(in: candidate.text.surface, language: language))
        }
        for (candidate, words) in taggedCandidates {
            let language = candidate.gloss.lang
            let typed = taggedAnswers[language, default: []]
            guard !Self.differsByNegatingPrefix(candidate.answer.words, candidate.text.words, language: language),
                  !Self.differsByNegatingPrefix(typed.map(\.surface), words.map(\.surface), language: language)
            else { continue }
            if Self.lemmasMatch(typed, words)
                || candidate.reflexiveMatch == .correct
                || Self.inflectionMatches(candidate.answer.surface, candidate: candidate)
                || Self.singularMatches(candidate) {
                return (.correct, candidate.gloss)
            }
        }
        // An accidental repeated keystroke can hide an inflection from NLTagger.
        let repairedInput = Self.reducingRepeatedLetters(input.surface)
        for (candidate, words) in taggedCandidates where candidate.typoLimit > 0 && !words.isEmpty {
            let surface = candidate.answer.surface
            let reflexiveMatch = candidate.gloss.lang == .es ? repairedInput.flatMap {
                Self.spanishReflexiveMatch($0, gloss: candidate.text.words)
            } : nil
            if let repaired = Self.reducingRepeatedLetters(surface),
               Self.editDistance(surface, repaired, atMost: candidate.typoLimit),
               reflexiveMatch != .wrong {
                let language = candidate.gloss.lang
                let repairedNormalized = TextNormalizer.folding(repaired)
                    .replacingOccurrences(of: "'", with: "")
                let repairedWords = Self.words(in: repaired, language: language)
                guard !Self.differsByNegatingPrefix(
                    repairedNormalized.split(separator: " "), candidate.text.words, language: language
                ), !Self.differsByNegatingPrefix(
                    repairedWords.map(\.surface), words.map(\.surface), language: language
                ) else { continue }
                if Self.lemmasMatch(repairedWords, words)
                    || reflexiveMatch == .correct
                    || Self.inflectionMatches(repaired, candidate: candidate) {
                    return (.correct, candidate.gloss)
                }
            }
        }

        // Containment: check all candidates so a full-credit hit takes precedence over partial.
        var firstPartialContainment: Gloss?
        for (candidate, words) in taggedCandidates {
            let typed = taggedAnswers[candidate.gloss.lang, default: []]
            if let verdict = Self.containment(candidate, typed: typed, words: words) {
                if verdict == .correct {
                    return (.correct, candidate.gloss)
                }
                if firstPartialContainment == nil {
                    firstPartialContainment = candidate.gloss
                }
            }
        }
        if let partial = firstPartialContainment {
            return (.partial, partial)
        }

        if input.letterCount >= 3,
           let answerLanguage = lexiconLanguage(
            of: answer,
            isSingleWord: input.words.count == 1,
            taggedAnswers: taggedAnswers
           ),
           let lexiconResult = lexiconMatch(
            answer: answer,
            language: answerLanguage,
            taggedCandidates: taggedCandidates,
            typed: taggedAnswers[answerLanguage, default: []]
        ) {
            return lexiconResult
        }

        var nearest: (candidate: Candidate, distance: Double)?
        for candidate in candidates {
            guard let distance = embeddings.distance(
                from: candidate.answer.surface, to: candidate.text.surface, language: candidate.gloss.lang
            ), distance >= 0, distance < (nearest?.distance ?? Self.partialDistance) else { continue }
            nearest = (candidate, distance)
        }
        if let nearest {
            let verdict: FieldVerdict = nearest.distance < Self.correctDistance ? .correct : .partial
            return (verdict, nearest.candidate.gloss)
        }
        return (.wrong, nil)
    }

    private func lexiconMatch(
        answer: String,
        language: Lang,
        taggedCandidates: [(Candidate, [Word])],
        typed: [Word]
    ) -> (verdict: FieldVerdict, matched: Gloss)? {
        var firstRelated: Gloss?
        for (candidate, words) in taggedCandidates where candidate.gloss.lang == language {
            guard candidate.answer.letterCount >= 3, !candidate.isShortNeighbor else { continue }
            let langCode = language.rawValue

            let direct = lexiconRelation(
                answer: answer,
                candidate: candidate,
                typed: typed,
                words: words
            )
            switch direct {
            case .synonym:
                return (.correct, candidate.gloss)
            case .related:
                if firstRelated == nil {
                    firstRelated = candidate.gloss
                }
            case nil:
                // An un-intensified synonym or related word for an intensified gloss
                // (e.g. "muy frío", "très froid", "very cold") misses the intensity: partial.
                if let core = Self.strippingIntensifier(candidate.text.normalized, language: language),
                   Self.strippingIntensifier(candidate.answer.normalized, language: language) == nil {
                    if candidate.answer.normalized == core
                        || lexicon.relation(answer, core, lang: langCode) != nil {
                        if firstRelated == nil {
                            firstRelated = candidate.gloss
                        }
                    }
                } else if firstRelated == nil,
                          Self.hasHeadWordLexiconRelation(
                              candidate: candidate,
                              typed: typed,
                              words: words,
                              lexicon: lexicon
                          ) {
                    firstRelated = candidate.gloss
                }
            }
        }
        if let firstRelated {
            return (.partial, firstRelated)
        }
        return nil
    }

    /// Checks whether the syntactic head of a multi-word answer is synonymous with or related to
    /// a single-word gloss in the lexicon, e.g. "retrato fotográfico" against "fotografía".
    private static func hasHeadWordLexiconRelation(
        candidate: Candidate,
        typed: [Word],
        words: [Word],
        lexicon: any LexiconProviding
    ) -> Bool {
        let language = candidate.gloss.lang
        let answerWords = candidate.answer.words
        guard answerWords.count > 1,
              words.count == 1,
              !hasNegation(answerWords: answerWords, typed: typed, language: language)
        else { return false }
        guard let answerHead = headWord(typed, language: language),
              answerHead.lemma.count(where: \.isLetter) >= 3,
              !lightVerbs[language, default: []].contains(answerHead.lemma),
              !copularVerbs[language, default: []].contains(answerHead.lemma)
        else { return false }

        return lexicon.relation(answerHead.lemma, candidate.rawGloss, lang: language.rawValue) != nil
    }

    private func lexiconRelation(
        answer: String,
        candidate: Candidate,
        typed: [Word],
        words: [Word]
    ) -> LexiconRelation? {
        let language = candidate.gloss.lang
        let langCode = language.rawValue
        if let hit = lexicon.relation(answer, candidate.rawGloss, lang: langCode) {
            return hit
        }

        let typedLemma = typed.map(\.lemma).joined(separator: " ")
        let glossLemma = words.map(\.lemma).joined(separator: " ")
        if typedLemma.count(where: \.isLetter) >= 3,
           !glossLemma.isEmpty,
           (typedLemma != candidate.answer.normalized || glossLemma != candidate.text.normalized),
           let hit = lexicon.relation(typedLemma, glossLemma, lang: langCode) {
            return hit
        }
        if typed.count == 1, let word = typed.first {
            for singular in Self.regularSingulars(word.surface, language: language) where singular != typedLemma {
                if singular == candidate.text.normalized {
                    return .synonym
                }
                if let hit = lexicon.relation(singular, candidate.rawGloss, lang: langCode) {
                    return hit
                }
            }
        }

        // Compare predicate adjectives/nouns in copular or state-verb phrases
        // (e.g. "get mad" vs "get angry", "être content" vs "être heureux").
        let answerPred = Self.predicateHead(candidate.answer.normalized, language: language)
        let glossPred = Self.predicateHead(candidate.text.normalized, language: language)
        if answerPred != nil || glossPred != nil {
            if (answerPred ?? candidate.answer.normalized).count(where: \.isLetter) >= 3 {
                return lexicon.relation(answerPred ?? answer, glossPred ?? candidate.rawGloss, lang: langCode)
            }
        }

        return nil
    }

    private struct Candidate {
        let gloss: Gloss
        let rawGloss: String
        let text: TextNormalizer.Text
        let answer: TextNormalizer.Text
        let reflexiveMatch: FieldVerdict?

        // A lexical edge is insufficient evidence for short spelling neighbors.
        var isShortNeighbor: Bool {
            answer.letterCount == 3
                && MeaningMatcher.editDistance(answer.normalized, text.normalized, atMost: 1)
        }

        var typoLimit: Int {
            switch answer.letterCount {
            case 0...3: 0
            case 4...7: 1
            default: 2
            }
        }
    }

    private static func isRecognizedForeignWord(_ answer: String) -> Bool {
        // A short typo can look foreign to the recognizer. Require a spelling
        // dictionary to corroborate the language before discarding the edit hit.
        guard answer.allSatisfy(\.isLetter) else { return false }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(answer)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= 0.95,
              !Lang.allCases.contains(where: { $0.naturalLanguage == language })
        else { return false }

        #if os(iOS)
        if Thread.isMainThread {
            return MainActor.assumeIsolated { isKnownSpelling(answer, language: language.rawValue) }
        }
        return DispatchQueue.main.sync { isKnownSpelling(answer, language: language.rawValue) }
        #elseif os(macOS)
        let checker = NSSpellChecker.shared
        guard let spellingLanguage = spellingLanguage(for: language.rawValue, in: checker.availableLanguages)
        else { return false }
        var wordCount = 0
        let misspelling = checker.checkSpelling(
            of: answer, startingAt: 0, language: spellingLanguage, wrap: false,
            inSpellDocumentWithTag: 0, wordCount: &wordCount
        )
        return wordCount == 1 && misspelling.location == NSNotFound
        #else
        return false
        #endif
    }

    #if os(iOS)
    @MainActor
    private static func isKnownSpelling(_ answer: String, language: String) -> Bool {
        guard let spellingLanguage = spellingLanguage(for: language, in: UITextChecker.availableLanguages)
        else { return false }
        return UITextChecker().rangeOfMisspelledWord(
            in: answer, range: NSRange(answer.startIndex..<answer.endIndex, in: answer),
            startingAt: 0, wrap: false, language: spellingLanguage
        ).location == NSNotFound
    }
    #endif

    private static func spellingLanguage(for code: String, in available: [String]) -> String? {
        if available.contains(code) { return code }
        return available.first { Locale.Language(identifier: $0).languageCode?.identifier == code }
    }

    private func lexiconLanguage(
        of answer: String,
        isSingleWord: Bool,
        taggedAnswers: [Lang: [Word]]
    ) -> Lang? {
        var languages = isSingleWord ? lexicon.languages(for: answer) : []
        if isSingleWord {
            // A surface entry in one language can be an inflection in another.
            for language in Lang.allCases where !languages.contains(language) {
                let surface = TextNormalizer.prepare(answer, language: language).surface
                let words = taggedAnswers[language] ?? Self.words(in: surface, language: language)
                guard words.count == 1, let word = words.first else { continue }
                let forms = [word.lemma] + Self.regularSingulars(word.surface, language: language)
                if forms.contains(where: {
                    $0 != word.surface && lexicon.languages(for: $0).contains(language)
                }) {
                    languages.insert(language)
                }
            }
        }
        if languages.count == 1 {
            return languages.first
        }

        let possibleLanguages = Lang.allCases.filter { languages.isEmpty || languages.contains($0) }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = possibleLanguages.map(\.naturalLanguage)
        recognizer.processString(answer)
        guard let language = recognizer.dominantLanguage else { return nil }
        return possibleLanguages.first { $0.naturalLanguage == language }
    }

    private struct Word {
        let surface: String
        let lemma: String
        let alternates: Set<String>
        let wordClass: NLTag?

        var hasLexicalClass: Bool { wordClass != nil && wordClass != .otherWord }
    }

    private static func words(in text: String, language: Lang) -> [Word] {
        let range = text.startIndex..<text.endIndex
        let tagger = NLTagger(tagSchemes: [.lemma, .lexicalClass])
        tagger.string = text
        tagger.setLanguage(language.naturalLanguage, range: range)

        var words: [Word] = []
        tagger.enumerateTags(in: range, unit: .word, scheme: .lemma, options: [.omitPunctuation, .omitWhitespace]) {
            lemma, tokenRange in
            let token = String(text[tokenRange])
            let wordClass = tagger.tag(at: tokenRange.lowerBound, unit: .word, scheme: .lexicalClass).0
            let foldedToken = TextNormalizer.folding(token).replacingOccurrences(of: "'", with: "")
            let foldedLemma = TextNormalizer.folding(lemma?.rawValue ?? token)
            let alternates = alternateLemmas(surface: foldedToken, lemma: foldedLemma, language: language)
            words.append(Word(surface: foldedToken, lemma: foldedLemma, alternates: alternates, wordClass: wordClass))
            return true
        }

        // A leading subject pronoun does not change the meaning of its verb.
        if words.count >= 2, words[0].wordClass == .pronoun, words[1].wordClass == .verb,
           subjectPronouns[language, default: []].contains(words[0].surface) {
            words.removeFirst()
        }
        return words
    }

    private static func alternateLemmas(surface: String, lemma: String, language: Lang) -> Set<String> {
        var forms: Set<String> = [lemma]
        switch language {
        case .es:
            // Spanish -z -> -ces plurals and accentless plurals/agreement that NLTagger misses.
            if surface.count >= 5, surface.hasSuffix("ces") {
                forms.insert(String(surface.dropLast(3)) + "z")
            }
            if surface.count >= 4, surface.hasSuffix("es") {
                forms.insert(String(surface.dropLast(2)))
            }
            if surface.count >= 4, surface.hasSuffix("s") {
                forms.insert(String(surface.dropLast(1)))
            }
            if surface.count >= 4, surface.hasSuffix("a") {
                forms.insert(String(surface.dropLast(1)) + "o")
            }
            if surface.count >= 5, surface.hasSuffix("as") {
                forms.insert(String(surface.dropLast(2)) + "o")
            }
            if surface.count >= 5, surface.hasSuffix("os") {
                forms.insert(String(surface.dropLast(2)) + "o")
            }
        case .fr:
            // French -ir verbs of the ouvrir/couvrir/offrir/souffrir class conjugate like -er verbs
            // in the present/imperfect/subjunctive, which NLTagger can lemmatise to -er.
            let erEndings = ["e", "es", "ons", "ez", "ent", "ais", "ait", "aient", "ant"]
            if lemma.count >= 5, lemma.hasSuffix("er"),
               erEndings.contains(where: { surface.hasSuffix($0) }) {
                forms.insert(String(lemma.dropLast(2)) + "ir")
            }
        case .en:
            break
        }
        return forms
    }

    private static func lemmasMatch(_ lhs: [Word], _ rhs: [Word]) -> Bool {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return false }
        return zip(lhs, rhs).allSatisfy { left, right in
            !left.alternates.isDisjoint(with: right.alternates)
        }
    }

    private static func singularMatches(_ candidate: Candidate) -> Bool {
        let answerWords = candidate.answer.words
        let glossWords = candidate.text.words
        guard answerWords.count == 1, glossWords.count == 1,
              regularSingulars(String(answerWords[0]), language: candidate.gloss.lang)
                  .contains(String(glossWords[0]))
        else { return false }
        return candidate.text.letterCount >= 4 || !isRecognizedForeignWord(candidate.answer.surface)
    }

    private static let negatingPrefixes: [Lang: [String]] = [
        .en: ["un", "in", "im", "il", "ir", "dis", "non"],
        .fr: ["in", "im", "de", "des", "non"],
        .es: ["in", "im", "des", "no"],
    ]

    private static func differsByNegatingPrefix<S: StringProtocol>(
        _ lhs: [S], _ rhs: [S], language: Lang
    ) -> Bool {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return false }
        let prefixes = negatingPrefixes[language, default: []]
        return zip(lhs, rhs).contains { left, right in
            guard left != right else { return false }
            return prefixes.contains { prefix in
                (left.hasPrefix(prefix) && left.dropFirst(prefix.count) == right)
                    || (right.hasPrefix(prefix) && right.dropFirst(prefix.count) == left)
            }
        }
    }

    private static func regularSingulars(_ word: String, language: Lang) -> [String] {
        guard word.count >= 4, word.allSatisfy(\.isLetter) else { return [] }
        switch language {
        case .en:
            if word.hasSuffix("ies") {
                return [String(word.dropLast(3)) + "y", String(word.dropLast())]
            }
            if ["sses", "shes", "ches", "xes", "zzes", "oes"].contains(where: { word.hasSuffix($0) }) {
                return [String(word.dropLast(2)), String(word.dropLast())]
            }
            if word.hasSuffix("s"), !word.hasSuffix("ss") {
                return [String(word.dropLast())]
            }
        case .fr:
            if word.hasSuffix("aux") {
                return [String(word.dropLast(3)) + "al", String(word.dropLast())]
            }
            if word.hasSuffix("s"), !word.hasSuffix("ss") {
                return [String(word.dropLast())]
            }
        case .es:
            // Spanish noun and adjective agreement is handled by alternateLemmas.
            break
        }
        return []
    }

    /// Compares the answer to an accepted infinitive using rules that need no language assets.
    private static func inflectionMatches(_ surface: String, candidate: Candidate) -> Bool {
        let language = candidate.gloss.lang
        let gloss = candidate.text.words
        guard let infinitive = gloss.first, infinitive.allSatisfy(\.isLetter) else { return false }
        var answer = TextNormalizer.folding(surface)[...]
        if language == .fr, answer.hasPrefix("j'") {
            answer = answer.dropFirst(2)
        }
        var tokens = answer.split(separator: " ")[...]
        if let subject = tokens.first, subjectPronouns[language, default: []].contains(String(subject)) {
            tokens = tokens.dropFirst()
        }
        guard let verb = tokens.first, verb.allSatisfy(\.isLetter),
              tokens.dropFirst().elementsEqual(gloss.dropFirst()) else { return false }
        switch language {
        case .en:
            guard candidate.rawGloss.lowercased().hasPrefix("to ") else { return false }
            return englishInflection(verb, of: infinitive)
        case .fr:
            return frenchInflection(verb, of: infinitive)
        case .es:
            return spanishInflection(verb, of: infinitive)
        }
    }

    private static func englishInflection(_ verb: Substring, of base: Substring) -> Bool {
        if base == "be" {
            return ["am", "is", "are", "was", "were", "been", "being"].contains(verb)
        }
        if verb == base || regularSingulars(String(verb), language: .en).contains(String(base)) {
            return true
        }
        for ending in ["ing", "ed"] where verb.hasSuffix(ending) {
            let stem = verb.dropLast(ending.count)
            if stem == base || stem + "e" == base { return true }
            if let last = base.last, !"aeiou".contains(last),
               stem == base + String(last), base.dropLast().last.map({ "aeiou".contains($0) }) == true {
                return true
            }
            if ending == "ed", stem.hasSuffix("i"), stem.dropLast() + "y" == base { return true }
        }
        return false
    }

    private static func frenchInflection(_ verb: Substring, of infinitive: Substring) -> Bool {
        guard infinitive.count >= 4 else { return false }
        let stem = infinitive.dropLast(2)
        let ending = infinitive.suffix(2)
        let endings: [String]
        switch ending {
        case "er":
            endings = ["e", "es", "ons", "ez", "ent", "ais", "ait", "ions", "iez", "aient", "ant", "a", "ees", "ee", "as"]
        case "ir":
            if ["vrir", "ffrir", "eillir"].contains(where: { infinitive.hasSuffix($0) }) {
                endings = ["e", "es", "ons", "ez", "ent", "ais", "ait", "ions", "iez", "aient", "ant"]
            } else if ["courir", "dormir", "mentir", "partir", "sentir", "servir", "sortir"]
                .contains(where: { infinitive.hasSuffix($0) }) {
                let singular = infinitive.hasSuffix("courir") ? stem : stem.dropLast()
                if ["s", "t"].contains(where: { verb == singular + $0 }) { return true }
                endings = ["ons", "ez", "ent", "ais", "ait", "ions", "iez", "aient", "ant", "i", "is", "it"]
            } else {
                endings = ["is", "it", "issons", "issez", "issent", "issais", "issait", "issions",
                           "issiez", "issaient", "issant", "i", "ie", "ies"]
            }
        case "re":
            endings = ["s", "", "ons", "ez", "ent", "ais", "ait", "ions", "iez", "aient", "ant", "u", "us", "ue", "ues"]
        default:
            return false
        }
        return verb == infinitive || endings.contains { verb == stem + $0 }
    }

    private enum SpanishPerson: Int, CaseIterable {
        case firstSingular, secondSingular, thirdSingular, firstPlural, secondPlural, thirdPlural

        var clitic: Substring {
            switch self {
            case .firstSingular: "me"
            case .secondSingular: "te"
            case .thirdSingular, .thirdPlural: "se"
            case .firstPlural: "nos"
            case .secondPlural: "os"
            }
        }
    }

    /// Validate a recognised proclitic construction before lenient matching can drop its clitic.
    private static func spanishReflexiveMatch(_ surface: String, gloss: [Substring]) -> FieldVerdict? {
        guard let reflexive = gloss.first, ["arse", "erse", "irse"].contains(reflexive.suffix(4)) else { return nil }
        // Use the surface before article removal so accented and accentless subject pronouns survive.
        var tokens = surface.split(separator: " ")[...]
        let subject = tokens.first.flatMap { spanishSubjects[TextNormalizer.folding(String($0))] }
        if subject != nil { tokens = tokens.dropFirst() }
        guard let clitic = tokens.first, SpanishPerson.allCases.contains(where: { $0.clitic == clitic }),
              let verb = tokens.dropFirst().first, verb.allSatisfy(\.isLetter)
        else { return nil }

        let infinitive = reflexive.dropLast(2)
        let persons = SpanishPerson.allCases.filter { spanishInflection(verb, of: infinitive, person: $0) }
        guard !persons.isEmpty else { return nil }
        guard persons.contains(where: { $0.clitic == clitic && (subject == nil || subject == $0) }) else {
            return .wrong
        }
        return tokens.dropFirst(2).elementsEqual(gloss.dropFirst(), by: {
            TextNormalizer.folding(String($0)) == $1
        }) ? .correct : nil
    }

    private static func spanishInflection(
        _ verb: Substring, of infinitive: Substring, person: SpanishPerson? = nil
    ) -> Bool {
        if infinitive == "ser" {
            guard person == nil else { return false }
            let folded = TextNormalizer.folding(String(verb))
            return ["soy", "eres", "es", "somos", "sois", "son", "era", "eras", "eramos",
                    "erais", "eran", "fui", "fuiste", "fue", "fuimos", "fuisteis", "fueron", "siendo",
                    "sido", "sea", "seas", "seamos", "seais", "sean", "se", "sed"].contains(folded)
                || folded == infinitive
        }
        guard infinitive.count >= 4 else { return false }
        let ending = infinitive.suffix(2)
        guard ["ar", "er", "ir"].contains(ending) else { return false }
        let stem = infinitive.dropLast(2)
        // Endings follow SpanishPerson order. Explicit accents distinguish forms such as acostó.
        let present = switch ending {
        case "ar": ["o", "as", "a", "amos", "áis", "an"]
        case "er": ["o", "es", "e", "emos", "éis", "en"]
        default: ["o", "es", "e", "imos", "ís", "en"]
        }
        let subjunctive = ending == "ar" ? ["e", "es", "e", "emos", "éis", "en"] : ["a", "as", "a", "amos", "áis", "an"]
        let imperfect = ending == "ar"
            ? ["aba", "abas", "aba", "ábamos", "abais", "aban"] : ["ía", "ías", "ía", "íamos", "íais", "ían"]
        let preterite = ending == "ar"
            ? ["é", "aste", "ó", "amos", "asteis", "aron"] : ["í", "iste", "ió", "imos", "isteis", "ieron"]
        let allowsMissingAccents = verb == TextNormalizer.folding(String(verb))
        func matches(_ form: String) -> Bool {
            verb == form || (allowsMissingAccents && verb == TextNormalizer.folding(form))
        }
        let persons = person.map { [$0] } ?? SpanishPerson.allCases
        if [present, subjunctive, imperfect, preterite].contains(where: { endings in
            persons.contains { matches(stem + endings[$0.rawValue]) }
        }) {
            return true
        }
        if person == nil {
            let otherEndings = ending == "ar" ? ["ando", "ado", "ad"] : ["iendo", "ido", ending == "er" ? "ed" : "id"]
            if verb == infinitive || otherEndings.contains(where: { matches(stem + $0) }) { return true }
        }
        // The last stem vowel can change in stressed forms (e.g. mover -> mueve).
        guard let vowel = stem.lastIndex(where: { "aeiou".contains($0) }) else { return false }
        let changes: [String] = switch stem[vowel] {
        case "e": ending == "ir" ? ["ie", "i"] : ["ie"]
        case "o": ["ue"]
        case "u": ["ue"]
        default: []
        }
        return changes.contains { change in
            let changed = stem[..<vowel] + change + stem[stem.index(after: vowel)...]
            return persons.contains { person in
                person != .firstPlural && person != .secondPlural
                    && (matches(changed + present[person.rawValue]) || matches(changed + subjunctive[person.rawValue]))
            }
        }
    }

    private static let spanishSubjects: [String: SpanishPerson] = [
        "yo": .firstSingular, "tu": .secondSingular,
        "el": .thirdSingular, "ella": .thirdSingular, "usted": .thirdSingular,
        "nosotros": .firstPlural, "nosotras": .firstPlural,
        "vosotros": .secondPlural, "vosotras": .secondPlural,
        "ellos": .thirdPlural, "ellas": .thirdPlural, "ustedes": .thirdPlural,
    ]

    private static let subjectPronouns: [Lang: Set<String>] = [
        .en: ["i", "you", "he", "she", "it", "we", "they"],
        .fr: ["je", "j'", "tu", "il", "elle", "on", "nous", "vous", "ils", "elles"],
        .es: Set(spanishSubjects.keys),
    ]

    private static let grammaticalHeads: [Lang: Set<String>] = [
        .en: ["particle", "marker", "classifier", "auxiliary", "preposition", "conjunction",
              "pronoun", "interjection", "suffix", "prefix"],
        .fr: ["particule", "marqueur", "classificateur", "auxiliaire", "preposition", "conjonction",
              "pronom", "interjection", "suffixe", "prefixe"],
        .es: ["particula", "marcador", "clasificador", "auxiliar", "preposicion", "conjuncion",
              "pronombre", "interjeccion", "sufijo", "prefijo"],
    ]

    private static let lightVerbs: [Lang: Set<String>] = [
        .en: ["take", "make", "have", "do", "give", "go"],
        .fr: ["faire", "prendre", "donner", "avoir"],
        .es: ["hacer", "tomar", "dar", "tener"],
    ]

    private static let linkers: [Lang: Set<String>] = [
        .en: ["a", "an", "the", "on", "for"],
        .fr: ["un", "une", "le", "la", "les", "du", "de", "des"],
        .es: ["un", "una", "el", "la", "los", "las", "de"],
    ]

    private static let copularVerbs: [Lang: Set<String>] = [
        .en: ["be", "get", "become", "feel"],
        .fr: ["etre", "devenir", "sentir"],
        .es: ["ser", "estar", "ponerse", "volverse", "sentirse"],
    ]

    private static let intensifiers: [Lang: [String]] = [
        .en: ["very ", "really ", "extremely ", "so "],
        .fr: ["tres ", "bien ", "extremement "],
        .es: ["muy ", "sumamente ", "extremadamente "],
    ]

    private static func predicateHead(_ normalized: String, language: Lang) -> String? {
        let tokens = normalized.split(separator: " ")
        guard tokens.count == 2, copularVerbs[language, default: []].contains(String(tokens[0])) else {
            return nil
        }
        return String(tokens[1])
    }

    private static func strippingIntensifier(_ normalized: String, language: Lang) -> String? {
        for prefix in intensifiers[language, default: []] where normalized.hasPrefix(prefix) {
            let rest = String(normalized.dropFirst(prefix.count))
            if !rest.isEmpty, !rest.contains(" ") {
                return rest
            }
        }
        return nil
    }

    private static func hasNegation(answerWords: [Substring], typed: [Word], language: Lang) -> Bool {
        let negative: Set<String> = switch language {
        case .en: ["not", "no", "never", "without"]
        case .fr: ["ne", "n'", "pas", "jamais", "sans"]
        case .es: ["no", "nunca", "jamas", "sin"]
        }
        return typed.contains(where: { negative.contains($0.lemma) })
            || answerWords.contains(where: { negative.contains(String($0)) })
    }

    /// Containment rules:
    /// - Verbs followed by ordinary context earn full credit.
    /// - Light-verb constructions wrapping an accepted noun gloss (e.g. "to take a trip" for "trip") earn full credit.
    /// - Added noun modifiers or a gloss embedded later in a longer answer earn partial credit.
    /// - A single head word standing in for a longer gloss earns partial credit, except for grammatical-function
    ///   glosses (e.g. "possessive particle", "modal particle ...") where the head or its role modifier earns full credit.
    /// - A multi-word answer sharing a distinctive content lemma with a grammatical gloss earns full credit;
    ///   sharing the head word of a non-grammatical multi-word gloss earns partial credit.
    private static func containment(_ candidate: Candidate, typed: [Word], words: [Word]) -> FieldVerdict? {
        let language = candidate.gloss.lang
        let answerWords = candidate.answer.words
        let glossWords = candidate.text.words
        guard !hasNegation(answerWords: answerWords, typed: typed, language: language) else { return nil }

        if let start = phraseStart(glossWords, in: answerWords)
            ?? phraseStart(words.map(\.lemma), in: typed.map(\.lemma)) {
            let isExplicitEnglishVerb = language == .en
                && candidate.gloss.text.lowercased().hasPrefix("to ")
            let isTaggedVerb = typed.first?.wordClass == .verb && words.first?.wordClass == .verb
            let isRomanceInfinitiveVerb = language != .en
                && words.first?.wordClass == .verb
                && typed.first?.wordClass != .noun
                && (words.first?.lemma.count ?? 0) >= 4
            let hasInfinitiveWithPurpose = words.count == 1 && words.first?.hasLexicalClass == false
                && hasRomanceInfinitiveWithPurpose(answerWords, language: language)
            let isCopula = words.first.map { copularVerbs[language, default: []].contains($0.lemma) } ?? false
            if start == 0, !isCopula,
               isExplicitEnglishVerb || isTaggedVerb || isRomanceInfinitiveVerb || hasInfinitiveWithPurpose {
                return .correct
            }
            if isLightVerbWrapper(answerWords: answerWords, typed: typed, glossStart: start, glossCount: glossWords.count, language: language) {
                return .correct
            }
            return .partial
        }

        guard glossWords.count > 1, let head = headWord(words, language: language) else {
            return nil
        }

        let isGrammaticalGloss = grammaticalHeads[language, default: []].contains(head.lemma)

        if answerWords.count == 1 {
            let answerToken = String(answerWords[0])
            let answerLemma = typed.first?.lemma
            if answerToken == head.lemma || answerLemma == head.lemma {
                return isGrammaticalGloss ? .correct : .partial
            }
            if isGrammaticalGloss, answerToken.count >= 4 {
                let mainPhrase = headPhrase(words, language: language)
                if mainPhrase.contains(where: { $0.lemma == answerToken || $0.lemma == answerLemma }) {
                    return .correct
                }
                if words.contains(where: { $0.lemma == answerToken || $0.lemma == answerLemma }) {
                    return .partial
                }
            }
            return nil
        }

        // Multi-word answer against a multi-word gloss.
        if isGrammaticalGloss {
            let answerLemmas = Set(typed.flatMap(\.alternates))
            let hasDistinctiveOverlap = words.contains { word in
                word.lemma.count >= 5
                    && (word.wordClass == .noun || word.wordClass == .adjective || word.wordClass == .verb
                        || !word.hasLexicalClass)
                    && !word.alternates.isDisjoint(with: answerLemmas)
            }
            if hasDistinctiveOverlap {
                return .correct
            }
        } else if !lightVerbs[language, default: []].contains(head.lemma),
                  !copularVerbs[language, default: []].contains(head.lemma),
                  let answerHead = headWord(typed, language: language),
                  !head.alternates.isDisjoint(with: answerHead.alternates) {
            return .partial
        }

        return nil
    }

    private static func hasRomanceInfinitiveWithPurpose(_ words: [Substring], language: Lang) -> Bool {
        guard words.count >= 3, words[0].count >= 4 else { return false }
        let ending = words[0].suffix(2)
        switch language {
        case .fr: return words[1] == "pour" && ["er", "ir", "re"].contains(ending)
        case .es: return words[1] == "para" && ["ar", "er", "ir"].contains(ending)
        case .en: return false
        }
    }

    private static func isLightVerbWrapper(
        answerWords: [Substring],
        typed: [Word],
        glossStart: Int,
        glossCount: Int,
        language: Lang
    ) -> Bool {
        guard glossStart >= 1,
              glossStart + glossCount == answerWords.count,
              let firstVerb = typed.first?.lemma,
              lightVerbs[language, default: []].contains(firstVerb)
        else { return false }
        let middle = answerWords[1..<glossStart]
        let allowed = linkers[language, default: []]
        return middle.allSatisfy { allowed.contains(String($0)) }
    }

    private static func phraseStart<Token: Equatable>(_ phrase: [Token], in words: [Token]) -> Int? {
        guard !phrase.isEmpty, phrase.count < words.count else { return nil }
        return (0...(words.count - phrase.count)).first { start in
            words[start..<(start + phrase.count)].elementsEqual(phrase)
        }
    }

    private static func headPhrase(_ words: [Word], language: Lang) -> [Word] {
        var result: [Word] = []
        var sawNoun = false
        let grammarTerms = grammaticalHeads[language, default: []]
        for word in words {
            if word.wordClass == .preposition { break }
            if sawNoun && word.wordClass == .verb { break }
            if language == .en, sawNoun, !word.hasLexicalClass, word.lemma.hasSuffix("ing") { break }
            if word.wordClass == .noun || grammarTerms.contains(word.lemma) { sawNoun = true }
            result.append(word)
        }
        return result
    }

    private static func headWord(_ words: [Word], language: Lang) -> Word? {
        if let first = words.first, first.wordClass == .verb { return first }
        let mainPhrase = headPhrase(words, language: language)
        let nouns = mainPhrase.filter { $0.wordClass == .noun }
        if mainPhrase.allSatisfy({ !$0.hasLexicalClass }),
           let grammarHead = mainPhrase.first(where: { grammaticalHeads[language, default: []].contains($0.lemma) }) {
            return grammarHead
        }
        if language == .en, mainPhrase.allSatisfy({ !$0.hasLexicalClass }) {
            return mainPhrase.last // English compounds are normally right-headed.
        }
        return (language == .en ? nouns.last : nouns.first) ?? mainPhrase.first
    }

    private static func reducingRepeatedLetters(_ text: String) -> String? {
        var output = ""
        var previous: Character?
        var repeats = 0
        for character in text {
            repeats = character == previous ? repeats + 1 : 1
            if repeats <= 2 || !character.isLetter { output.append(character) }
            previous = character
        }
        return output == text ? nil : output
    }

    /// Unrestricted Damerau–Levenshtein, including adjacent transpositions.
    private static func editDistance(_ lhs: String, _ rhs: String, atMost limit: Int) -> Bool {
        let lhs = Array(lhs)
        let rhs = Array(rhs)
        guard abs(lhs.count - rhs.count) <= limit else { return false }

        let sentinel = lhs.count + rhs.count
        var distances = Array(repeating: Array(repeating: 0, count: rhs.count + 2), count: lhs.count + 2)
        distances[0][0] = sentinel
        for row in 0...lhs.count {
            distances[row + 1][0] = sentinel
            distances[row + 1][1] = row
        }
        for column in 0...rhs.count {
            distances[0][column + 1] = sentinel
            distances[1][column + 1] = column
        }

        var lastRow: [Character: Int] = [:]
        for (rowIndex, left) in lhs.enumerated() {
            let row = rowIndex + 1
            var lastColumn = 0
            for (columnIndex, right) in rhs.enumerated() {
                let column = columnIndex + 1
                let matchingRow = lastRow[right, default: 0]
                let matchingColumn = lastColumn
                let cost = left == right ? 0 : 1
                if cost == 0 { lastColumn = column }

                distances[row + 1][column + 1] = min(
                    distances[row][column] + cost,
                    distances[row + 1][column] + 1,
                    distances[row][column + 1] + 1,
                    distances[matchingRow][matchingColumn] + row - matchingRow + column - matchingColumn - 1
                )
            }
            lastRow[left] = row
        }
        return distances[lhs.count + 1][rhs.count + 1] <= limit
    }
}

private extension Lang {
    var naturalLanguage: NLLanguage {
        switch self {
        case .en: .english
        case .fr: .french
        case .es: .spanish
        }
    }
}
