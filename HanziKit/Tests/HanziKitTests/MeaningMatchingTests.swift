import Foundation
import Synchronization
import XCTest
@testable import HanziKit

final class MeaningMatchingTests: XCTestCase {
    private struct Pair: Decodable {
        let id: String
        let item: String
        let accepted: [Lang: [String]]
        let answer: String
        let lang: Lang
        let label: FieldVerdict
        let why: String

        var glosses: [Gloss] {
            Lang.allCases.flatMap { language in
                accepted[language, default: []].enumerated().map { index, text in
                    Gloss(lang: language, text: text, isPrimary: index == 0)
                }
            }
        }
    }

    private struct Result {
        let pair: Pair
        let verdict: FieldVerdict
        let matched: Gloss?

        var missSeverity: Int {
            switch (pair.label, verdict) {
            case (.wrong, .correct), (.correct, .wrong): 2
            case let (label, verdict): label == verdict ? 0 : 1
            }
        }
    }

    private struct Metrics {
        let confusion: [FieldVerdict: [FieldVerdict: Int]]
        let count: Int

        init(_ results: [Result]) {
            confusion = Dictionary(grouping: results, by: \.pair.label).mapValues { labelled in
                Dictionary(grouping: labelled, by: \.verdict).mapValues(\.count)
            }
            count = results.count
        }

        func count(labelled: FieldVerdict, judged: FieldVerdict) -> Int {
            confusion[labelled]?[judged] ?? 0
        }

        private func total(labelled: FieldVerdict) -> Int {
            confusion[labelled]?.values.reduce(0, +) ?? 0
        }

        var accuracy: Double {
            Double(FieldVerdict.allCases.reduce(0) { $0 + self.count(labelled: $1, judged: $1) })
                / Double(count)
        }

        var falseRejectRate: Double {
            Double(count(labelled: .correct, judged: .wrong)) / Double(total(labelled: .correct))
        }

        var falseAcceptRate: Double {
            Double(count(labelled: .wrong, judged: .correct)) / Double(total(labelled: .wrong))
        }

        func report(_ name: String) {
            print("\(name) (\(count) pairs): accuracy \(percent(accuracy)), "
                + "false rejects \(percent(falseRejectRate)), false accepts \(percent(falseAcceptRate))")
            print("  labelled / judged: correct partial wrong")
            for label in FieldVerdict.allCases {
                let row = FieldVerdict.allCases.map { String(count(labelled: label, judged: $0)) }
                print("  \(label.rawValue): \(row.joined(separator: " "))")
            }
        }

        private func percent(_ value: Double) -> String {
            String(format: "%.2f%%", locale: Locale(identifier: "en_US_POSIX"), value * 100)
        }
    }

    private func loadPairs() throws -> [Pair] {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: MeaningMatchingTests.self)
        #endif
        let url = try XCTUnwrap(
            bundle.url(forResource: "answer_pairs", withExtension: "json", subdirectory: "Fixtures")
        )
        return try JSONDecoder().decode([Pair].self, from: Data(contentsOf: url))
    }

    private func contentURL(for resource: String) -> URL {
        #if os(iOS)
        if let bundled = Bundle.main.url(forResource: resource, withExtension: "sqlite")
            ?? Bundle(for: MeaningMatchingTests.self).url(forResource: resource, withExtension: "sqlite") {
            return bundled
        }
        #endif
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // HanziKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // HanziKit
            .deletingLastPathComponent() // repo root
        return repoRoot.appendingPathComponent("Content/\(resource).sqlite")
    }

    private func loadLexicon() throws -> SQLiteLexicon {
        try SQLiteLexicon(url: contentURL(for: "lexicon"))
    }

    private func evaluate(_ matcher: MeaningMatcher, pairs: [Pair]) -> [Result] {
        pairs.map { pair in
            let result = matcher.check(answer: pair.answer, glosses: pair.glosses)
            return Result(pair: pair, verdict: result.verdict, matched: result.matched)
        }
    }

    func testMeaningMatchingKPI() throws {
        let pairs = try loadPairs()
        let lexicon = try loadLexicon()
        XCTAssertEqual(pairs.count, 200)

        let baseline = evaluate(MeaningMatcher(embeddings: NoEmbeddings(), lexicon: lexicon), pairs: pairs)
        let noLexicon = evaluate(MeaningMatcher(embeddings: NoEmbeddings(), lexicon: NoLexicon()), pairs: pairs)
        let system = evaluate(MeaningMatcher(embeddings: SystemEmbeddings(), lexicon: lexicon), pairs: pairs)
        XCTAssertEqual(baseline.count, 200)
        XCTAssertEqual(noLexicon.count, 200)
        XCTAssertEqual(system.count, 200)
        print("KPI_COUNT matching pairs=\(baseline.count)")

        let allBaseline = Metrics(baseline)
        let heldOutBaseline = Metrics(Array(baseline.dropFirst(150)))
        let allNoLexicon = Metrics(noLexicon)
        let heldOutNoLexicon = Metrics(Array(noLexicon.dropFirst(150)))
        let allSystem = Metrics(system)
        let heldOutSystem = Metrics(Array(system.dropFirst(150)))
        XCTAssertEqual(heldOutBaseline.count, 50)
        XCTAssertEqual(heldOutNoLexicon.count, 50)
        XCTAssertEqual(heldOutSystem.count, 50)

        allBaseline.report("NoEmbeddings+SQLiteLexicon all")
        Metrics(Array(baseline.prefix(150))).report("NoEmbeddings+SQLiteLexicon tuning")
        heldOutBaseline.report("NoEmbeddings+SQLiteLexicon held-out")
        allNoLexicon.report("NoEmbeddings+NoLexicon all")
        Metrics(Array(noLexicon.prefix(150))).report("NoEmbeddings+NoLexicon tuning")
        heldOutNoLexicon.report("NoEmbeddings+NoLexicon held-out")
        allSystem.report("SystemEmbeddings+SQLiteLexicon all")
        Metrics(Array(system.prefix(150))).report("SystemEmbeddings+SQLiteLexicon tuning")
        heldOutSystem.report("SystemEmbeddings+SQLiteLexicon held-out")
        for language in Lang.allCases {
            Metrics(baseline.filter { $0.pair.lang == language })
                .report("NoEmbeddings+SQLiteLexicon all \(language.rawValue)")
            Metrics(baseline.dropFirst(150).filter { $0.pair.lang == language })
                .report("NoEmbeddings+SQLiteLexicon held-out \(language.rawValue)")
            Metrics(system.filter { $0.pair.lang == language })
                .report("SystemEmbeddings+SQLiteLexicon all \(language.rawValue)")
            Metrics(system.dropFirst(150).filter { $0.pair.lang == language })
                .report("SystemEmbeddings+SQLiteLexicon held-out \(language.rawValue)")
        }

        let worstMisses = baseline.filter { $0.missSeverity > 0 }.sorted {
            if $0.missSeverity != $1.missSeverity { return $0.missSeverity > $1.missSeverity }
            return $0.pair.id < $1.pair.id
        }.prefix(10)
        for miss in worstMisses {
            print("Miss \(miss.pair.id) \(miss.pair.item) \(miss.pair.lang.rawValue) "
                + "\(miss.pair.answer.debugDescription): \(miss.pair.label.rawValue) → \(miss.verdict.rawValue)"
                + " (\(miss.matched?.text ?? "no match"))")
        }

        // K4 acceptance thresholds enforced with NoEmbeddings and SQLiteLexicon.
        XCTAssertGreaterThanOrEqual(allBaseline.accuracy, 0.90, "All 200, no embeddings, SQLite lexicon")
        XCTAssertLessThanOrEqual(allBaseline.falseRejectRate, 0.05, "All 200, no embeddings, SQLite lexicon")
        XCTAssertLessThanOrEqual(allBaseline.falseAcceptRate, 0.10, "All 200, no embeddings, SQLite lexicon")
        XCTAssertGreaterThanOrEqual(heldOutBaseline.accuracy, 0.84, "Held-out 50, no embeddings, SQLite lexicon")
        XCTAssertLessThanOrEqual(heldOutBaseline.falseRejectRate, 0.05, "Held-out 50, no embeddings, SQLite lexicon")
        XCTAssertLessThanOrEqual(heldOutBaseline.falseAcceptRate, 0.10, "Held-out 50, no embeddings, SQLite lexicon")
        XCTAssertLessThanOrEqual(allSystem.falseAcceptRate, allBaseline.falseAcceptRate, "All 200")
        XCTAssertLessThanOrEqual(heldOutSystem.falseAcceptRate, heldOutBaseline.falseAcceptRate, "Held-out 50")

        // Negative-control invariants (PM-16):
        // Blanks, one-letter answers and lone articles are always wrong; antonyms are never accepted as correct.
        for result in baseline {
            let pair = result.pair
            let answer = pair.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            if answer.count <= 1 || ["[article-only]", "[short-neighbor]", "[fourth-language]"].contains(
                where: { pair.why.hasPrefix($0) }
            ) {
                XCTAssertEqual(result.verdict, .wrong, pair.id)
            } else if pair.why.hasPrefix("[antonym]") {
                XCTAssertNotEqual(result.verdict, .correct, pair.id)
            }
        }
        // Without the lexicon, all core negative controls are strictly wrong.
        for result in noLexicon {
            let pair = result.pair
            let answer = pair.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            if answer.count <= 1 || ["[article-only]", "[short-neighbor]", "[antonym]", "[fourth-language]"].contains(
                where: { pair.why.hasPrefix($0) }
            ) {
                XCTAssertEqual(result.verdict, .wrong, "NoLexicon \(pair.id)")
            }
        }
    }

    func testNormalizationAndLayerOrder() {
        let matcher = MeaningMatcher(embeddings: NoEmbeddings(), lexicon: NoLexicon())
        let earlierTypo = Gloss(lang: .fr, text: "hostel", isPrimary: false)
        let exact = Gloss(lang: .fr, text: "L’hôtel (bâtiment (ancien))", isPrimary: true)
        let result = matcher.check(answer: "  UN  HÔTEL !! ", glosses: [earlierTypo, exact])
        XCTAssertEqual(result.verdict, .correct)
        XCTAssertEqual(result.matched, exact)
        XCTAssertEqual(matcher.check(answer: "  l’  ", glosses: [exact]).verdict, .wrong)
        XCTAssertEqual(matcher.check(answer: " é. ", glosses: [exact]).verdict, .wrong)
        XCTAssertNil(matcher.check(answer: "hotel", glosses: []).matched)

        let tea = Gloss(lang: .fr, text: "thé", isPrimary: true)
        XCTAssertEqual(matcher.check(answer: "THE", glosses: [tea]).matched, tea)
        XCTAssertEqual(matcher.check(answer: "the", glosses: [exact]).verdict, .wrong)

        let dress = Gloss(lang: .fr, text: "s’habiller", isPrimary: true)
        XCTAssertEqual(matcher.check(answer: "habiller", glosses: [dress]).verdict, .correct)
        XCTAssertEqual(matcher.check(answer: "s'habiller", glosses: [dress]).verdict, .correct)
    }

    func testOneLetterAnswerMatchesOnlyAnExactGloss() {
        let matcher = MeaningMatcher(embeddings: NoEmbeddings(), lexicon: NoLexicon())
        let me = Gloss(lang: .en, text: "I", isPrimary: true)
        let myself = Gloss(lang: .en, text: "me", isPrimary: false)
        XCTAssertEqual(matcher.check(answer: "I", glosses: [me, myself]).matched, me)
        XCTAssertEqual(matcher.check(answer: " i ", glosses: [me, myself]).verdict, .correct)
        XCTAssertEqual(matcher.check(answer: "m", glosses: [me, myself]).verdict, .wrong)
        XCTAssertEqual(matcher.check(answer: "I", glosses: [myself]).verdict, .wrong)
    }

    func testEditDistanceAndWholeWords() {
        let matcher = MeaningMatcher(embeddings: NoEmbeddings(), lexicon: NoLexicon())
        let plan = Gloss(lang: .en, text: "plan", isPrimary: true)
        let bird = Gloss(lang: .en, text: "bluebird", isPrimary: true)
        XCTAssertEqual(matcher.check(answer: "plna", glosses: [plan]).verdict, .correct)
        XCTAssertEqual(matcher.check(answer: "blueribd", glosses: [bird]).verdict, .correct)
        XCTAssertEqual(matcher.check(answer: "pan", glosses: [plan]).verdict, .wrong)
        let planet = Gloss(lang: .en, text: "planet", isPrimary: true)
        XCTAssertEqual(matcher.check(answer: "palnets", glosses: [planet]).verdict, .wrong)
        let run = Gloss(lang: .en, text: "to run", isPrimary: true)
        XCTAssertEqual(matcher.check(answer: "runn", glosses: [run]).verdict, .correct)
        let doubledVowel = matcher.check(answer: "ruun", glosses: [run])
        XCTAssertEqual(doubledVowel.verdict, .correct)
        XCTAssertEqual(doubledVowel.matched, run)
        let eye = Gloss(lang: .en, text: "eye", isPrimary: true)
        let doubledConsonant = matcher.check(answer: "eyye", glosses: [eye])
        XCTAssertEqual(doubledConsonant.verdict, .correct)
        XCTAssertEqual(doubledConsonant.matched, eye)

        // A known foreign word blocks an edit hit on a short gloss.
        let sea = Gloss(lang: .fr, text: "mer", isPrimary: true)
        XCTAssertEqual(matcher.check(answer: "Meer", glosses: [sea]).verdict, .wrong)
        XCTAssertEqual(matcher.check(answer: "meer", glosses: [sea]).verdict, .wrong)

        let train = Gloss(lang: .en, text: "train", isPrimary: true)
        XCTAssertEqual(matcher.check(answer: "steam train", glosses: [train]).verdict, .partial)
        XCTAssertEqual(matcher.check(answer: "trainers", glosses: [train]).verdict, .wrong)
        let steamTrain = Gloss(lang: .en, text: "steam train", isPrimary: true)
        XCTAssertEqual(matcher.check(answer: "train", glosses: [steamTrain]).verdict, .partial)
        XCTAssertEqual(matcher.check(answer: "steam", glosses: [steamTrain]).verdict, .wrong)

        // Copular verb overlap must not grant credit to opposite predicates.
        let furious = Gloss(lang: .en, text: "to be furious", isPrimary: true)
        XCTAssertEqual(matcher.check(answer: "to be happy", glosses: [furious]).verdict, .wrong)
    }

    func testInflectionsAndNegation() {
        let matcher = MeaningMatcher(embeddings: NoEmbeddings(), lexicon: NoLexicon())
        let cases: [(Lang, String, String, String)] = [
            (.en, "to stop", "stopping", "it never stops"),
            (.fr, "couvrir", "elles couvrent", "elles ne couvrent pas"),
            (.es, "moverse", "se mueve", "no se mueve"),
        ]
        for (language, text, answer, negated) in cases {
            let gloss = Gloss(lang: language, text: text, isPrimary: true)
            let result = matcher.check(answer: answer, glosses: [gloss])
            XCTAssertEqual(result.verdict, .correct, answer)
            XCTAssertEqual(result.matched, gloss, answer)
            XCTAssertEqual(matcher.check(answer: negated, glosses: [gloss]).verdict, .wrong, negated)
        }
    }

    func testShortAnswerDoesNotMatchSpuriousSingular() throws {
        let content = try ContentStore(path: contentURL(for: "content").path(percentEncoded: false))
        let card = try XCTUnwrap(content.item(ItemID(kind: .word, key: "新闻")))
        let gloss = try XCTUnwrap(card.glosses.first { $0.lang == .en && $0.text == "news" })

        for lexicon: any LexiconProviding in [NoLexicon(), try loadLexicon()] {
            let matcher = MeaningMatcher(embeddings: NoEmbeddings(), lexicon: lexicon)
            XCTAssertEqual(matcher.check(answer: "news", glosses: [gloss]).matched, gloss)
            XCTAssertEqual(matcher.check(answer: "new", glosses: [gloss]).verdict, .wrong)
        }
    }

    func testNegatingPrefixBlocksTypoAndLemmaCredit() throws {
        let content = try ContentStore(path: contentURL(for: "content").path(percentEncoded: false))
        let card = try XCTUnwrap(content.item(ItemID(kind: .word, key: "必要")))
        let necessary = try XCTUnwrap(card.glosses.first { $0.lang == .en && $0.text == "necessary" })

        for lexicon: any LexiconProviding in [NoLexicon(), try loadLexicon()] {
            let matcher = MeaningMatcher(embeddings: NoEmbeddings(), lexicon: lexicon)
            XCTAssertEqual(matcher.check(answer: "necessary", glosses: card.glosses).matched, necessary)
            XCTAssertEqual(matcher.check(answer: "unnecessary", glosses: card.glosses).verdict, .wrong)
            XCTAssertEqual(matcher.check(answer: "unnnecessary", glosses: card.glosses).verdict, .wrong)
            XCTAssertEqual(matcher.check(answer: "dispensable", glosses: card.glosses).verdict, .wrong)
        }

        let matcher = MeaningMatcher(embeddings: NoEmbeddings(), lexicon: NoLexicon())
        let negatedPairs: [(Lang, String, String)] = [
            (.en, "necessary", "unnecessary"),
            (.en, "unnecessary", "necessary"),
            (.en, "direct", "indirect"),
            (.en, "possible", "impossible"),
            (.en, "legitimate", "illegitimate"),
            (.en, "regular", "irregular"),
            (.en, "agree", "disagree"),
            (.en, "essential", "non-essential"),
            (.en, "to be necessary", "to be unnecessary"),
            (.fr, "capable", "incapable"),
            (.fr, "possible", "impossible"),
            (.fr, "plaire", "déplaire"),
            (.fr, "plaire", "deplaire"),
            (.fr, "agréable", "désagréable"),
            (.fr, "essentiel", "non-essentiel"),
            (.es, "necesario", "innecesario"),
            (.es, "posible", "imposible"),
            (.es, "hacer", "deshacer"),
            (.es, "violento", "no-violento"),
        ]
        for (language, glossText, answer) in negatedPairs {
            let gloss = Gloss(lang: language, text: glossText, isPrimary: true)
            XCTAssertEqual(matcher.check(answer: answer, glosses: [gloss]).verdict, .wrong, "\(language): \(answer) vs \(glossText)")
        }
    }

    func testOfflineSingularMatchesShippedCityGloss() throws {
        let content = try ContentStore(path: contentURL(for: "content").path(percentEncoded: false))
        let card = try XCTUnwrap(content.item(ItemID(kind: .character, key: "邑")))
        let city = try XCTUnwrap(card.glosses.first { $0.lang == .en && $0.text == "city" })

        for lexicon: any LexiconProviding in [NoLexicon(), try loadLexicon()] {
            let matcher = MeaningMatcher(embeddings: NoEmbeddings(), lexicon: lexicon)
            let fromCard = matcher.check(answer: "cities", glosses: card.glosses)
            XCTAssertEqual(fromCard.verdict, .correct)
            XCTAssertEqual(fromCard.matched, city)
            let direct = matcher.check(answer: "cities", glosses: [city])
            XCTAssertEqual(direct.verdict, .correct)
            XCTAssertEqual(direct.matched, city)
        }
    }

    func testSpanishReflexiveCliticAgreesWithVerbAndSubject() throws {
        let pair = try XCTUnwrap(loadPairs().first { $0.item == "睡觉" && $0.answer == "se acuesta" })
        let gloss = try XCTUnwrap(pair.glosses.first { $0.lang == .es && $0.text == "acostarse" })
        for lexicon: any LexiconProviding in [NoLexicon(), try loadLexicon()] {
            let matcher = MeaningMatcher(embeddings: NoEmbeddings(), lexicon: lexicon)
            for answer in [pair.answer, "me acuesto", "tú te acuestas", "nos acostamos",
                           "vosotros os acostáis", "ellos se acuestan", "me acosté", "se acostó"] {
                let result = matcher.check(answer: answer, glosses: pair.glosses)
                XCTAssertEqual(result.verdict, .correct, answer)
                XCTAssertEqual(result.matched, gloss, answer)
            }
            for answer in ["me acuestas", "tú me acuestas", "yo te acuestas", "se acuestas",
                           "ellos se acuesta", "él me acuesto", "el me acuesto", "me acostó", "se acosté"] {
                XCTAssertEqual(matcher.check(answer: answer, glosses: pair.glosses).verdict, .wrong, answer)
            }
        }
    }

    private final class SpyLexicon: LexiconProviding, Sendable {
        private let table: [String: LexiconRelation]
        private let count = Mutex(0)

        init(_ entries: [(String, String, String, LexiconRelation)] = []) {
            var map: [String: LexiconRelation] = [:]
            for (lang, a, b, relation) in entries {
                map["\(lang)|\(a)|\(b)"] = relation
                map["\(lang)|\(b)|\(a)"] = relation
            }
            self.table = map
        }

        var callCount: Int { count.withLock { $0 } }

        func relation(_ a: String, _ b: String, lang: String) -> LexiconRelation? {
            count.withLock { $0 += 1 }
            return table["\(lang)|\(a)|\(b)"]
        }
    }

    func testLexiconLayerOrderPrecedenceAndShortGuards() {
        // Guard: single article or < 3 letters never reaches the lexicon.
        let spy = SpyLexicon([("en", "go", "walk", .synonym), ("en", "the", "walk", .synonym)])
        let guarded = MeaningMatcher(embeddings: NoEmbeddings(), lexicon: spy)
        let walk = Gloss(lang: .en, text: "walk", isPrimary: true)
        XCTAssertEqual(guarded.check(answer: "go", glosses: [walk]).verdict, .wrong)
        XCTAssertEqual(guarded.check(answer: "a go", glosses: [walk]).verdict, .wrong)
        XCTAssertEqual(guarded.check(answer: "the", glosses: [walk]).verdict, .wrong)
        XCTAssertEqual(guarded.check(answer: "", glosses: [walk]).verdict, .wrong)
        XCTAssertEqual(spy.callCount, 0)

        let shortNeighbor = SpyLexicon([("en", "bed", "red", .synonym)])
        let shortMatcher = MeaningMatcher(embeddings: NoEmbeddings(), lexicon: shortNeighbor)
        let red = Gloss(lang: .en, text: "red", isPrimary: true)
        XCTAssertEqual(shortMatcher.check(answer: "bed", glosses: [red]).verdict, .wrong)
        XCTAssertEqual(shortNeighbor.callCount, 0)

        // Precedence: synonym beats related across glosses of a card.
        let relatedGloss = Gloss(lang: .en, text: "stroll", isPrimary: true)
        let synonymGloss = Gloss(lang: .en, text: "stride", isPrimary: false)
        let precedenceLexicon = SpyLexicon([
            ("en", "march", "stroll", .related),
            ("en", "march", "stride", .synonym),
        ])
        let precedenceMatcher = MeaningMatcher(embeddings: NoEmbeddings(), lexicon: precedenceLexicon)
        let precedenceResult = precedenceMatcher.check(answer: "march", glosses: [relatedGloss, synonymGloss])
        XCTAssertEqual(precedenceResult.verdict, .correct)
        XCTAssertEqual(precedenceResult.matched, synonymGloss)

        // Layer order: containment runs before lexicon (so "table salt" stays partial).
        let salt = Gloss(lang: .en, text: "salt", isPrimary: true)
        let containmentFirst = MeaningMatcher(
            embeddings: NoEmbeddings(),
            lexicon: SpyLexicon([("en", "table salt", "salt", .synonym)])
        )
        XCTAssertEqual(containmentFirst.check(answer: "table salt", glosses: [salt]).verdict, .partial)

        // Layer order: lexicon runs before embeddings.
        let lexiconBeforeEmbed = MeaningMatcher(
            embeddings: Distances(french: 0.1, spanish: 0.1),
            lexicon: SpyLexicon([("fr", "marche", "promenade", .related)])
        )
        let promenade = Gloss(lang: .fr, text: "promenade", isPrimary: true)
        XCTAssertEqual(lexiconBeforeEmbed.check(answer: "marche", glosses: [promenade]).verdict, .partial)
    }

    func testSQLiteLexiconKeepsRawPhrasesInTheAnswerLanguage() throws {
        let matcher = MeaningMatcher(embeddings: NoEmbeddings(), lexicon: try loadLexicon())
        let sometimes = Gloss(lang: .fr, text: "parfois (adverbe)", isPrimary: true)
        let result = matcher.check(answer: "des fois", glosses: [sometimes])
        XCTAssertEqual(result.verdict, .correct)
        XCTAssertEqual(result.matched, sometimes)
    }

    func testSQLiteLexiconUsesSingleWordLanguageEvidence() throws {
        let lexicon = try loadLexicon()
        let matcher = MeaningMatcher(embeddings: NoEmbeddings(), lexicon: lexicon)
        let friend = Gloss(lang: .en, text: "friend", isPrimary: true)
        let ami = Gloss(lang: .fr, text: "ami", isPrimary: true)
        let amie = Gloss(lang: .fr, text: "amie", isPrimary: false)
        let amigo = Gloss(lang: .es, text: "amigo", isPrimary: true)
        let copain = matcher.check(answer: "copain", glosses: [friend, ami, amie, amigo])
        XCTAssertEqual(copain.verdict, .correct)
        XCTAssertEqual(copain.matched, ami)

        XCTAssertTrue(lexicon.languages(for: "copains").isEmpty)
        let copains = matcher.check(answer: "copains", glosses: [friend, ami, amie, amigo])
        XCTAssertEqual(copains.verdict, .correct)
        XCTAssertEqual(copains.matched, ami)
        XCTAssertEqual(matcher.check(answer: "copains", glosses: [friend, amigo]).verdict, .wrong)

        // The shipped English gloss for 照片. The surface form is only in the French lexicon.
        let photograph = Gloss(lang: .en, text: "photograph", isPrimary: true)
        XCTAssertEqual(lexicon.languages(for: "pics"), [.fr])
        let pics = matcher.check(answer: "pics", glosses: [photograph])
        XCTAssertEqual(pics.verdict, .correct)
        XCTAssertEqual(pics.matched, photograph)

        let apple = Gloss(lang: .en, text: "apple", isPrimary: true)
        let pomme = Gloss(lang: .fr, text: "pomme", isPrimary: true)
        XCTAssertEqual(matcher.check(answer: "fries", glosses: [apple, pomme]).verdict, .wrong)
        XCTAssertEqual(matcher.check(answer: "fries", glosses: [pomme]).verdict, .wrong)
    }

    private struct Distances: EmbeddingProviding {
        let french: Double
        let spanish: Double

        func distance(from answer: String, to gloss: String, language: Lang) -> Double? {
            switch language {
            case .en: nil
            case .fr: french
            case .es: spanish
            }
        }
    }

    func testNearestEmbeddingUsesGlossLanguageAndStrictThresholds() {
        let glosses = [
            Gloss(lang: .en, text: "boat", isPrimary: true),
            Gloss(lang: .fr, text: "bateau", isPrimary: true),
            Gloss(lang: .es, text: "barco", isPrimary: true),
        ]
        let correct = MeaningMatcher(
            embeddings: Distances(
                french: MeaningMatcher.correctDistance, spanish: MeaningMatcher.correctDistance.nextDown
            ),
            lexicon: NoLexicon()
        ).check(answer: "vessel", glosses: glosses)
        XCTAssertEqual(correct.verdict, .correct)
        XCTAssertEqual(correct.matched, glosses[2])

        let partial = MeaningMatcher(
            embeddings: Distances(
                french: MeaningMatcher.correctDistance, spanish: MeaningMatcher.partialDistance
            ),
            lexicon: NoLexicon()
        ).check(answer: "vessel", glosses: glosses)
        XCTAssertEqual(partial.verdict, .partial)
        XCTAssertEqual(partial.matched, glosses[1])

        let wrong = MeaningMatcher(
            embeddings: Distances(
                french: MeaningMatcher.partialDistance, spanish: .nan
            ),
            lexicon: NoLexicon()
        ).check(answer: "vessel", glosses: glosses)
        XCTAssertEqual(wrong.verdict, .wrong)
        XCTAssertNil(wrong.matched)
    }
}
