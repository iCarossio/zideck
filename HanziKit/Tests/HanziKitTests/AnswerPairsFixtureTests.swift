import Foundation
import XCTest
@testable import HanziKit

final class AnswerPairsFixtureTests: XCTestCase {
    private struct Pair: Decodable {
        let id: String
        let item: String
        let accepted: [Lang: [String]]
        let answer: String
        let lang: Lang
        let label: FieldVerdict
        let why: String

        var trimmedAnswer: String { answer.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private enum NegativeControl: String, CaseIterable {
        case articleOnly = "article-only"
        case shortNeighbor = "short-neighbor"
        case antonym
        case sameField = "same-field"
        case fourthLanguage = "fourth-language"

        var prefix: String { "[\(rawValue)] " }
    }

    private struct ReviewedControl {
        let item: String
        let lang: Lang
        let answer: String
        let gloss: String

        init(_ item: String, _ lang: Lang, _ answer: String, gloss: String) {
            self.item = item
            self.lang = lang
            self.answer = answer
            self.gloss = gloss
        }
    }

    // Each entry ties the reviewed answer to the specific sense tested by the card.
    private static let reviewedControls: [NegativeControl: [ReviewedControl]] = [
        .antonym: [
            .init("明亮", .fr, "sombre", gloss: "lumineux"),
            .init("购买", .fr, "vendre", gloss: "acheter"),
            .init("冰冷", .fr, "brûlant", gloss: "glacé"),
            .init("生气", .es, "calmarse", gloss: "enfadarse"),
            .init("安静", .en, "noisy", gloss: "quiet"),
            .init("拒绝", .en, "accept", gloss: "to refuse"),
            .init("帮助", .en, "hinder", gloss: "to help"),
            .init("快速", .es, "lento", gloss: "rápido"),
            .init("睡觉", .fr, "se réveiller", gloss: "dormir"),
            .init("便宜", .es, "caro", gloss: "barato"),
            .init("开心", .es, "triste", gloss: "estar contento"),
        ],
        .sameField: [
            .init("吃", .en, "drink", gloss: "to eat"),
            .init("医生", .fr, "infirmier", gloss: "médecin"),
            .init("奔跑", .es, "caminar", gloss: "correr"),
            .init("苹果", .es, "pera", gloss: "manzana"),
            .init("火车", .es, "autobús", gloss: "tren"),
            .init("面包", .en, "Butter", gloss: "bread"),
            .init("咖啡", .en, "tea", gloss: "coffee"),
            .init("照片", .fr, "peinture", gloss: "photographie"),
            .init("茶", .fr, "café", gloss: "thé"),
            .init("门", .es, "ventana", gloss: "puerta"),
            .init("铅笔", .es, "bolígrafo", gloss: "lápiz"),
        ],
        // The answers are German. Lang names the supported language under test.
        .fourthLanguage: [
            .init("狗", .fr, "Hund", gloss: "chien"),
            .init("大海", .es, "Meer", gloss: "mar"),
            .init("朋友", .es, "Freund", gloss: "amigo"),
            .init("帮助", .es, "Hilfe", gloss: "ayuda"),
            .init("等待", .fr, "warten", gloss: "attendre"),
            .init("门", .fr, "Tür", gloss: "porte"),
            .init("便宜", .en, "billig", gloss: "cheap"),
        ],
    ]

    private func loadPairs() throws -> [Pair] {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "answer_pairs", withExtension: "json", subdirectory: "Fixtures")
        )
        return try JSONDecoder().decode([Pair].self, from: Data(contentsOf: url))
    }

    func testFixtureSchemaAndCounts() throws {
        let pairs = try loadPairs()
        XCTAssertEqual(pairs.count, 200)
        XCTAssertEqual(Set(pairs.map(\.id)).count, pairs.count)

        for pair in pairs {
            XCTAssertFalse(pair.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(pair.item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, pair.id)
            XCTAssertFalse(pair.why.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, pair.id)
            XCTAssertEqual(Set(pair.accepted.keys), Set(Lang.allCases), pair.id)
            for glosses in pair.accepted.values {
                XCTAssertFalse(glosses.isEmpty, pair.id)
                XCTAssertTrue(glosses.allSatisfy {
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }, pair.id)
            }
        }

        for records in Dictionary(grouping: pairs, by: \.item).values {
            let first = try XCTUnwrap(records.first)
            for record in records.dropFirst() {
                XCTAssertEqual(record.accepted, first.accepted, record.id)
            }
        }

        for lang in Lang.allCases {
            XCTAssertGreaterThanOrEqual(pairs.filter { $0.lang == lang }.count, 60, lang.rawValue)
        }

        let counts = Dictionary(grouping: pairs, by: \.label).mapValues(\.count)
        XCTAssertEqual(counts, [.correct: 100, .partial: 40, .wrong: 60])
    }

    func testFixtureSplitIsStratifiedAndCardDisjoint() throws {
        let pairs = try loadPairs()
        let tuning = pairs.prefix(150)
        let heldOut = pairs.dropFirst(150)
        XCTAssertEqual(tuning.count, 150)
        XCTAssertEqual(heldOut.count, 50)
        XCTAssertTrue(Set(tuning.map(\.item)).isDisjoint(with: Set(heldOut.map(\.item))))

        for lang in Lang.allCases {
            for label in FieldVerdict.allCases where label != .selfRated {
                let tuningCount = tuning.filter { $0.lang == lang && $0.label == label }.count
                let heldOutCount = heldOut.filter { $0.lang == lang && $0.label == label }.count
                XCTAssertGreaterThan(heldOutCount, 0, "\(lang.rawValue)/\(label.rawValue)")
                XCTAssertEqual(tuningCount, 3 * heldOutCount, "\(lang.rawValue)/\(label.rawValue)")
            }
        }
    }

    func testFixtureLeadingArticles() throws {
        let correct = try loadPairs().filter { $0.label == .correct }
        let prefixes: [Lang: [String]] = [
            .en: ["the ", "a "],
            .fr: ["le ", "la ", "l'", "un ", "une "],
            .es: ["el ", "la "],
        ]

        for (lang, articles) in prefixes {
            for article in articles {
                XCTAssertTrue(correct.contains { pair in
                    let answer = pair.trimmedAnswer.lowercased()
                    guard pair.lang == lang, answer.hasPrefix(article) else { return false }
                    let noun = String(answer.dropFirst(article.count))
                    return pair.accepted[lang]?.contains {
                        $0.compare(noun, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                    } == true
                }, "\(lang.rawValue)/\(article)")
            }
        }
    }

    func testFixtureNegativeControls() throws {
        let pairs = try loadPairs()
        let articlesAndInfinitiveMarker: Set<String> = [
            "a", "an", "the", "to", "le", "la", "l'", "les", "un", "une", "des",
            "el", "los", "las", "una", "unos", "unas",
        ]

        for control in NegativeControl.allCases {
            let controls = pairs.filter { $0.why.hasPrefix(control.prefix) }
            XCTAssertGreaterThanOrEqual(controls.count, 5, control.rawValue)
            XCTAssertTrue(pairs.prefix(150).contains { $0.why.hasPrefix(control.prefix) }, control.rawValue)
            XCTAssertTrue(pairs.dropFirst(150).contains { $0.why.hasPrefix(control.prefix) }, control.rawValue)

            for pair in controls {
                XCTAssertEqual(pair.label, .wrong, pair.id)
                XCTAssertFalse(pair.why.dropFirst(control.prefix.count).isEmpty, pair.id)
                let answer = pair.trimmedAnswer.lowercased()
                XCTAssertFalse(answer.isEmpty, pair.id)
                XCTAssertFalse(pair.accepted.values.joined().contains { $0.lowercased() == answer }, pair.id)

                switch control {
                case .articleOnly:
                    XCTAssertTrue(articlesAndInfinitiveMarker.contains(answer), pair.id)
                case .shortNeighbor:
                    XCTAssertTrue((2...3).contains(answer.count) && answer.allSatisfy(\.isLetter), pair.id)
                    let glosses = try XCTUnwrap(pair.accepted[pair.lang], pair.id)
                    XCTAssertTrue(glosses.contains { gloss in
                        let lowercased = gloss.lowercased()
                        let word = lowercased.hasPrefix("to ") ? String(lowercased.dropFirst(3)) : lowercased
                        return word.count == answer.count
                            && word.allSatisfy(\.isLetter)
                            && zip(answer, word).filter { $0.0 != $0.1 }.count == 1
                    }, pair.id)
                case .antonym, .sameField, .fourthLanguage:
                    let references = try XCTUnwrap(Self.reviewedControls[control], control.rawValue)
                    XCTAssertTrue(references.contains { reference in
                        reference.item == pair.item
                            && reference.lang == pair.lang
                            && reference.answer == pair.trimmedAnswer
                            && pair.accepted[pair.lang]?.contains(reference.gloss) == true
                    }, "\(pair.id): unreviewed \(control.rawValue) control")
                }
            }
        }

        let blanks = pairs.filter { $0.trimmedAnswer.isEmpty }
        XCTAssertGreaterThanOrEqual(blanks.count, 5)
        for split in [pairs.prefix(150), pairs.dropFirst(150)] {
            XCTAssertTrue(split.contains { $0.trimmedAnswer.isEmpty })
            XCTAssertTrue(split.contains { $0.trimmedAnswer.count == 1 && $0.trimmedAnswer.allSatisfy(\.isLetter) })
            for pair in split where pair.trimmedAnswer.count <= 1 {
                XCTAssertEqual(pair.label, .wrong, pair.id)
            }
        }
    }
}
