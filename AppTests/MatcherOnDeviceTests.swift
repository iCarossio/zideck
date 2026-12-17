import Foundation
import XCTest
import HanziKit

/// Reports the labelled answer pairs inside the app process. Accuracy is printed
/// for the notes and is not gated; K4 stays on the Mac with embeddings off.
final class MatcherOnDeviceTests: XCTestCase {
    private struct Pair: Decodable {
        let accepted: [Lang: [String]]
        let answer: String
        let lang: Lang
        let label: FieldVerdict

        var glosses: [Gloss] {
            Lang.allCases.flatMap { language in
                accepted[language, default: []].enumerated().map { index, text in
                    Gloss(lang: language, text: text, isPrimary: index == 0)
                }
            }
        }
    }

    private struct Scored {
        let pair: Pair
        let verdict: FieldVerdict
    }

    private struct Metrics {
        let results: [Scored]

        var count: Int { results.count }

        func count(labelled: FieldVerdict, judged: FieldVerdict) -> Int {
            results.filter { $0.pair.label == labelled && $0.verdict == judged }.count
        }

        func total(labelled: FieldVerdict) -> Int {
            results.filter { $0.pair.label == labelled }.count
        }

        var accuracy: Double {
            guard count > 0 else { return 0 }
            let matches = FieldVerdict.allCases.reduce(0) { $0 + count(labelled: $1, judged: $1) }
            return Double(matches) / Double(count)
        }

        var falseRejects: Int { count(labelled: .correct, judged: .wrong) }
        var falseAccepts: Int { count(labelled: .wrong, judged: .correct) }

        func report(_ name: String) {
            print("ON_DEVICE \(name) (\(count) pairs): accuracy \(percent(accuracy)), "
                + "false rejects \(rate(falseRejects, total(labelled: .correct))), "
                + "false accepts \(rate(falseAccepts, total(labelled: .wrong)))")
        }

        private func rate(_ numerator: Int, _ denominator: Int) -> String {
            guard denominator > 0 else { return "n/a (0/0)" }
            return "\(percent(Double(numerator) / Double(denominator))) (\(numerator)/\(denominator))"
        }

        private func percent(_ value: Double) -> String {
            String(format: "%.2f%%", locale: Locale(identifier: "en_US_POSIX"), value * 100)
        }
    }

    func testReportsLabelledPairsInTheAppProcess() throws {
        let pairs = try loadPairs()
        XCTAssertEqual(pairs.count, 200)
        let lexicon = try loadLexicon()

        let withoutEmbeddings = evaluate(MeaningMatcher(embeddings: NoEmbeddings(), lexicon: lexicon), pairs: pairs)
        let withEmbeddings = evaluate(MeaningMatcher(embeddings: SystemEmbeddings(), lexicon: lexicon), pairs: pairs)
        XCTAssertEqual(withoutEmbeddings.count, 200)
        XCTAssertEqual(withEmbeddings.count, 200)

        report("NoEmbeddings", withoutEmbeddings)
        report("SystemEmbeddings", withEmbeddings)
    }

    private func report(_ name: String, _ results: [Scored]) {
        Metrics(results: results).report(name)
        for language in Lang.allCases {
            Metrics(results: results.filter { $0.pair.lang == language }).report("\(name) \(language.rawValue)")
        }
    }

    private func evaluate(_ matcher: MeaningMatcher, pairs: [Pair]) -> [Scored] {
        pairs.map { pair in
            Scored(pair: pair, verdict: matcher.check(answer: pair.answer, glosses: pair.glosses).verdict)
        }
    }

    private func loadPairs() throws -> [Pair] {
        let bundle = Bundle(for: MatcherOnDeviceTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "answer_pairs", withExtension: "json"))
        return try JSONDecoder().decode([Pair].self, from: Data(contentsOf: url))
    }

    private func loadLexicon() throws -> SQLiteLexicon {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "lexicon", withExtension: "sqlite"))
        return try SQLiteLexicon(url: url)
    }
}
