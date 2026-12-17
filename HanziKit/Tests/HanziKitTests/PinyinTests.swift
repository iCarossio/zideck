import XCTest
@testable import HanziKit

final class PinyinTests: XCTestCase {
    // MARK: - Source-backed CC-CEDICT / audio-cmn fixtures

    private let niPronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "ni3", pinyinMarks: "nǐ", audioKey: "cmn-ni3"),
    ]

    private let nvPronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "nu:3", pinyinMarks: "nǚ", audioKey: "cmn-nv3"),
    ]

    private let lvPronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "lv4", pinyinMarks: "lǜ", audioKey: "cmn-lv4"),
    ]

    private let lvePronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "lu:e4", pinyinMarks: "lüè", audioKey: "cmn-lve4"),
    ]

    private let quPronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "qu4", pinyinMarks: "qù", audioKey: "cmn-qu4"),
    ]

    private let yuPronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "yu3", pinyinMarks: "yǔ", audioKey: "cmn-yu3"),
    ]

    private let yuePronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "yue4", pinyinMarks: "yuè", audioKey: "cmn-yue4"),
    ]

    private let yunPronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "yun2", pinyinMarks: "yún", audioKey: "cmn-yun2"),
    ]

    private let yuanPronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "yuan2", pinyinMarks: "yuán", audioKey: "cmn-yuan2"),
    ]

    private let xingPronunciations = [
        Pronunciation(variety: .standard, position: 1, pinyin: "hang2", pinyinMarks: "háng", audioKey: "cmn-hang2"),
        Pronunciation(variety: .standard, position: 0, pinyin: "xing2", pinyinMarks: "xíng", audioKey: "cmn-xing2"),
    ]

    private let haoPronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "hao3", pinyinMarks: "hǎo", audioKey: "cmn-hao3"),
        Pronunciation(variety: .standard, position: 1, pinyin: "hao4", pinyinMarks: "hào", audioKey: "cmn-hao4"),
    ]

    private let hePronunciations = [
        Pronunciation(variety: .taiwan, position: 0, pinyin: "han4", pinyinMarks: "hàn", audioKey: "cmn-han4"),
        Pronunciation(variety: .standard, position: 1, pinyin: "he4", pinyinMarks: "hè", audioKey: "cmn-he4"),
        Pronunciation(variety: .standard, position: 0, pinyin: "he2", pinyinMarks: "hé", audioKey: "cmn-he2"),
    ]

    private let lajiPronunciations = [
        Pronunciation(variety: .taiwan, position: 0, pinyin: "le4 se4", pinyinMarks: "lèsè", audioKey: nil),
        Pronunciation(variety: .standard, position: 0, pinyin: "la1 ji1", pinyinMarks: "lājī", audioKey: "cmn-垃圾"),
    ]

    private let qiPronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "qi1", pinyinMarks: "qī", audioKey: "cmn-qi1"),
        Pronunciation(variety: .taiwan, position: 0, pinyin: "qi2", pinyinMarks: "qí", audioKey: "cmn-qi2"),
    ]

    private let shiPronunciations = [
        Pronunciation(variety: .southern, position: 0, pinyin: "si4", pinyinMarks: "sì", audioKey: "cmn-si4"),
        Pronunciation(variety: .standard, position: 0, pinyin: "shi4", pinyinMarks: "shì", audioKey: "cmn-shi4"),
    ]

    private let pengyouStandardOnly = [
        Pronunciation(variety: .standard, position: 0, pinyin: "peng2 you5", pinyinMarks: "péngyou", audioKey: "cmn-朋友"),
    ]

    private let pengyouWithFullTone = [
        Pronunciation(variety: .fullTone, position: 0, pinyin: "peng2 you3", pinyinMarks: "péngyǒu", audioKey: nil),
        Pronunciation(variety: .standard, position: 0, pinyin: "peng2 you5", pinyinMarks: "péngyou", audioKey: "cmn-朋友"),
    ]

    private let yidianWithErhua = [
        Pronunciation(variety: .standard, position: 0, pinyin: "yi1 dian3", pinyinMarks: "yīdiǎn", audioKey: nil),
        Pronunciation(variety: .erhua, position: 0, pinyin: "yi1 dianr3", pinyinMarks: "yīdiǎnr", audioKey: "cmn-一点儿"),
    ]

    private let yidianCedictErhua = [
        Pronunciation(variety: .standard, position: 0, pinyin: "yi1 dian3", pinyinMarks: "yīdiǎn", audioKey: nil),
        Pronunciation(variety: .erhua, position: 0, pinyin: "yi1 dian3 r5", pinyinMarks: "yīdiǎnr", audioKey: "cmn-一点儿"),
    ]

    private let narPronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "na3 r5", pinyinMarks: "nǎr", audioKey: "cmn-哪儿"),
    ]

    private let dongxiPronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "dong1 xi5", pinyinMarks: "dōngxi", audioKey: "cmn-东西"),
        Pronunciation(variety: .standard, position: 1, pinyin: "dong1 xi1", pinyinMarks: "dōngxī", audioKey: nil),
    ]

    private let xianPronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "xi1 an1", pinyinMarks: "xī'ān", audioKey: nil),
    ]

    private let duibuqiPronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "dui4 bu5 qi3", pinyinMarks: "duìbuqǐ", audioKey: "cmn-对不起"),
    ]

    private let dePronunciations = [
        Pronunciation(variety: .standard, position: 0, pinyin: "de5", pinyinMarks: "de", audioKey: "cmn-de5"),
    ]

    // MARK: - Table-driven comparison tests (>= 60 cases)

    private struct CheckCase {
        let label: String
        let input: String
        let accepted: [Pronunciation]
        let expectedVerdict: FieldVerdict
        let expectedNoteSubstring: String?
        let expectNilNote: Bool
        let expectedMismatches: [Int]

        init(
            _ label: String,
            input: String,
            accepted: [Pronunciation],
            verdict: FieldVerdict,
            noteContains: String? = nil,
            expectNilNote: Bool = false,
            mismatches: [Int] = []
        ) {
            self.label = label
            self.input = input
            self.accepted = accepted
            self.expectedVerdict = verdict
            self.expectedNoteSubstring = noteContains
            self.expectNilNote = expectNilNote
            self.expectedMismatches = mismatches
        }
    }

    func testPinyinCheckTable() {
        let cases: [CheckCase] = [
            // 你 (ni3)
            CheckCase("你 plain", input: "ni", accepted: niPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("你 numbered", input: "ni3", accepted: niPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("你 tone mark", input: "nǐ", accepted: niPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("你 spaced uppercase", input: " Ni 3 ", accepted: niPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("你 NFD decomposed", input: "ni\u{030C}", accepted: niPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("你 diacritic+matching digit", input: "nǐ3", accepted: niPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("你 wrong tone 1", input: "ni1", accepted: niPronunciations, verdict: .correct, noteContains: "nǐ", mismatches: [0]),
            CheckCase("你 wrong tone 2 mark", input: "ní", accepted: niPronunciations, verdict: .correct, noteContains: "nǐ", mismatches: [0]),
            CheckCase("你 wrong neutral digit 5", input: "ni5", accepted: niPronunciations, verdict: .correct, noteContains: "nǐ", mismatches: [0]),
            CheckCase("你 wrong neutral digit 0", input: "ni0", accepted: niPronunciations, verdict: .correct, noteContains: "nǐ", mismatches: [0]),
            CheckCase("你 conflicting mark+digit", input: "ní3", accepted: niPronunciations, verdict: .correct, noteContains: "nǐ", mismatches: [0]),
            CheckCase("你 wrong syllable", input: "na3", accepted: niPronunciations, verdict: .wrong, expectNilNote: true),
            CheckCase("你 invalid digit 6", input: "ni6", accepted: niPronunciations, verdict: .wrong, expectNilNote: true),
            CheckCase("你 leading digit", input: "3ni", accepted: niPronunciations, verdict: .wrong, expectNilNote: true),
            CheckCase("你 double digit", input: "ni33", accepted: niPronunciations, verdict: .wrong, expectNilNote: true),
            CheckCase("你 hanzi typed", input: "你", accepted: niPronunciations, verdict: .wrong, expectNilNote: true),

            // 女 (nu:3 / nv3) & 绿 (lv4) & 略 (lu:e4)
            CheckCase("女 nv3", input: "nv3", accepted: nvPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("女 nü3", input: "nü3", accepted: nvPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("女 nu:3", input: "nu:3", accepted: nvPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("女 n ü3", input: "n ü3", accepted: nvPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("女 nu :3", input: "nu :3", accepted: nvPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("女 wrong tone n-ǘ", input: "n-ǘ", accepted: nvPronunciations, verdict: .correct, noteContains: "nǚ", mismatches: [0]),
            CheckCase("女 nǚ", input: "nǚ", accepted: nvPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("女 NFD", input: "nu\u{0308}\u{030C}", accepted: nvPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("女 plain nv", input: "nv", accepted: nvPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("女 wrong tone nv4", input: "nv4", accepted: nvPronunciations, verdict: .correct, noteContains: "nǚ", mismatches: [0]),
            CheckCase("女 nu3 is wrong", input: "nu3", accepted: nvPronunciations, verdict: .wrong, expectNilNote: true),
            CheckCase("绿 lv4", input: "lv4", accepted: lvPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("绿 lǜ", input: "lǜ", accepted: lvPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("绿 lu:4", input: "lu:4", accepted: lvPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("绿 lu4 is wrong", input: "lu4", accepted: lvPronunciations, verdict: .wrong, expectNilNote: true),
            CheckCase("略 lve4", input: "lve4", accepted: lvePronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("略 lüè", input: "lüè", accepted: lvePronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("略 lu:e4", input: "lu:e4", accepted: lvePronunciations, verdict: .correct, expectNilNote: true),

            // j/q/x/y + ü/v/u: and yu-less forms
            CheckCase("去 qu4", input: "qu4", accepted: quPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("去 qv4", input: "qv4", accepted: quPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("去 qü4", input: "qü4", accepted: quPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("去 qu:4", input: "qu:4", accepted: quPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("雨 yu3", input: "yu3", accepted: yuPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("雨 ü3 yu-less", input: "ü3", accepted: yuPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("雨 v3 yu-less", input: "v3", accepted: yuPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("雨 u:3 yu-less", input: "u:3", accepted: yuPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("月 üe4 yu-less", input: "üe4", accepted: yuePronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("云 ün2 yu-less", input: "ün2", accepted: yunPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("元 üan2 yu-less", input: "üan2", accepted: yuanPronunciations, verdict: .correct, expectNilNote: true),

            // 行 (xing2 / hang2)
            CheckCase("行 xing", input: "xing", accepted: xingPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("行 xing2", input: "xing2", accepted: xingPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("行 xíng", input: "xíng", accepted: xingPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("行 hang", input: "hang", accepted: xingPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("行 hang2", input: "hang2", accepted: xingPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("行 háng", input: "háng", accepted: xingPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("行 wrong tone xing4", input: "xing4", accepted: xingPronunciations, verdict: .correct, noteContains: "xíng", mismatches: [0]),
            CheckCase("行 wrong tone hang1", input: "hang1", accepted: xingPronunciations, verdict: .correct, noteContains: "háng", mismatches: [0]),

            // 好 (hao3 / hao4)
            CheckCase("好 hao3", input: "hao3", accepted: haoPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("好 hao4", input: "hao4", accepted: haoPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("好 wrong tone hao1", input: "hao1", accepted: haoPronunciations, verdict: .correct, noteContains: "hǎo", mismatches: [0]),

            // 和 (he2 / he4 / taiwan han4)
            CheckCase("和 he2", input: "he2", accepted: hePronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("和 he4", input: "he4", accepted: hePronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("和 taiwan han4", input: "han4", accepted: hePronunciations, verdict: .correct, noteContains: "hé"),
            CheckCase("和 taiwan han", input: "han", accepted: hePronunciations, verdict: .correct, noteContains: "hé"),
            CheckCase("和 taiwan wrong tone han2", input: "han2", accepted: hePronunciations, verdict: .correct, noteContains: "Tone: hàn · Standard: hé", mismatches: [0]),

            // 垃圾 (la1 ji1 / taiwan le4 se4)
            CheckCase("垃圾 la1ji1", input: "la1ji1", accepted: lajiPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("垃圾 laji", input: "laji", accepted: lajiPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("垃圾 taiwan le4se4", input: "le4se4", accepted: lajiPronunciations, verdict: .correct, noteContains: "lājī"),
            CheckCase("垃圾 taiwan lese", input: "lese", accepted: lajiPronunciations, verdict: .correct, noteContains: "lājī"),
            CheckCase("垃圾 taiwan lèsè", input: "lèsè", accepted: lajiPronunciations, verdict: .correct, noteContains: "lājī"),
            CheckCase("垃圾 taiwan wrong tone le1se4", input: "le1se4", accepted: lajiPronunciations, verdict: .correct, noteContains: "Tone: lèsè · Standard: lājī", mismatches: [0]),

            // 期 (qi1 / taiwan qi2)
            CheckCase("期 standard qi1", input: "qi1", accepted: qiPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("期 taiwan qi2", input: "qi2", accepted: qiPronunciations, verdict: .correct, noteContains: "qī"),
            CheckCase("期 wrong tone qi4", input: "qi4", accepted: qiPronunciations, verdict: .correct, noteContains: "qī", mismatches: [0]),

            // 是 (shi4 / southern si4)
            CheckCase("是 shi4", input: "shi4", accepted: shiPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("是 shi", input: "shi", accepted: shiPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("是 southern si4 rejected", input: "si4", accepted: shiPronunciations, verdict: .wrong, expectNilNote: true),
            CheckCase("是 southern si rejected", input: "si", accepted: shiPronunciations, verdict: .wrong, expectNilNote: true),
            CheckCase("是 southern sì rejected", input: "sì", accepted: shiPronunciations, verdict: .wrong, expectNilNote: true),

            // 朋友 (peng2 you5 standard only)
            CheckCase("朋友 pengyou", input: "pengyou", accepted: pengyouStandardOnly, verdict: .correct, expectNilNote: true),
            CheckCase("朋友 peng2you5", input: "peng2you5", accepted: pengyouStandardOnly, verdict: .correct, expectNilNote: true),
            CheckCase("朋友 peng2you0", input: "peng2you0", accepted: pengyouStandardOnly, verdict: .correct, expectNilNote: true),
            CheckCase("朋友 péngyou", input: "péngyou", accepted: pengyouStandardOnly, verdict: .correct, expectNilNote: true),
            CheckCase("朋友 peng you", input: "peng you", accepted: pengyouStandardOnly, verdict: .correct, expectNilNote: true),
            CheckCase("朋友 peng-you", input: "peng-you", accepted: pengyouStandardOnly, verdict: .correct, expectNilNote: true),
            CheckCase("朋友 wrong syllable 1 peng2you3", input: "peng2you3", accepted: pengyouStandardOnly, verdict: .correct, noteContains: "péngyou", mismatches: [1]),
            CheckCase("朋友 wrong syllable 1 pengyou3", input: "pengyou3", accepted: pengyouStandardOnly, verdict: .correct, noteContains: "péngyou", mismatches: [1]),
            CheckCase("朋友 wrong syllable 1 péngyǒu", input: "péngyǒu", accepted: pengyouStandardOnly, verdict: .correct, noteContains: "péngyou", mismatches: [1]),
            CheckCase("朋友 wrong syllable 0 peng1you5", input: "peng1you5", accepted: pengyouStandardOnly, verdict: .correct, noteContains: "péngyou", mismatches: [0]),
            CheckCase("朋友 wrong both peng1you3", input: "peng1you3", accepted: pengyouStandardOnly, verdict: .correct, noteContains: "péngyou", mismatches: [0, 1]),

            // 朋友 with fullTone variant (peng2 you5 + peng2 you3)
            CheckCase("朋友+fullTone standard peng2you5", input: "peng2you5", accepted: pengyouWithFullTone, verdict: .correct, expectNilNote: true),
            CheckCase("朋友+fullTone untyped pengyou", input: "pengyou", accepted: pengyouWithFullTone, verdict: .correct, expectNilNote: true),
            CheckCase("朋友+fullTone fullTone peng2you3", input: "peng2you3", accepted: pengyouWithFullTone, verdict: .correct, noteContains: "péngyou"),
            CheckCase("朋友+fullTone wrong peng2you1", input: "peng2you1", accepted: pengyouWithFullTone, verdict: .correct, noteContains: "péngyou", mismatches: [1]),

            // 一点 / 一点儿 (erhua)
            CheckCase("一点 standard yidian", input: "yidian", accepted: yidianWithErhua, verdict: .correct, expectNilNote: true),
            CheckCase("一点 erhua yidianr", input: "yidianr", accepted: yidianWithErhua, verdict: .correct, noteContains: "yīdiǎn"),
            CheckCase("一点 erhua yi1dianr3", input: "yi1dianr3", accepted: yidianWithErhua, verdict: .correct, noteContains: "yīdiǎn"),
            CheckCase("一点 erhua yi1dian3r", input: "yi1dian3r", accepted: yidianWithErhua, verdict: .correct, noteContains: "yīdiǎn"),
            CheckCase("一点 erhua yi1 dian3 r5", input: "yi1 dian3 r5", accepted: yidianWithErhua, verdict: .correct, noteContains: "yīdiǎn"),
            CheckCase("一点 erhua yīdiǎnr", input: "yīdiǎnr", accepted: yidianWithErhua, verdict: .correct, noteContains: "yīdiǎn"),
            CheckCase("一点 erhua wrong tone yi1dianr2", input: "yi1dianr2", accepted: yidianWithErhua, verdict: .correct, noteContains: "yīdiǎn", mismatches: [1]),
            CheckCase("一点 CEDICT erhua yi1dianr3", input: "yi1dianr3", accepted: yidianCedictErhua, verdict: .correct, noteContains: "yīdiǎn"),
            CheckCase("一点 CEDICT erhua wrong yi1dianr5", input: "yi1dianr5", accepted: yidianCedictErhua, verdict: .correct, noteContains: "yīdiǎn", mismatches: [1]),

            // 哪儿 (standard erhua)
            CheckCase("哪儿 nar3", input: "nar3", accepted: narPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("哪儿 nǎr", input: "nǎr", accepted: narPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("哪儿 na3 r5", input: "na3 r5", accepted: narPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("哪儿 wrong tone nar2", input: "nar2", accepted: narPronunciations, verdict: .correct, noteContains: "nǎr", mismatches: [0]),
            CheckCase("哪儿 missing r is wrong", input: "na3", accepted: narPronunciations, verdict: .wrong, expectNilNote: true),

            // 东西 (multi-reading same base, fewest-mismatch selection)
            CheckCase("东西 dong1xi5", input: "dong1xi5", accepted: dongxiPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("东西 dong1xi1", input: "dong1xi1", accepted: dongxiPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("东西 dong2xi1 flags only syllable 0", input: "dong2xi1", accepted: dongxiPronunciations, verdict: .correct, noteContains: "dōngxi", mismatches: [0]),

            // 西安 (apostrophe & syllable boundaries)
            CheckCase("西安 xi'an", input: "xi'an", accepted: xianPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("西安 curly apostrophe", input: "xi’an", accepted: xianPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("西安 xīān", input: "xīān", accepted: xianPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("西安 wrong syllable 1 xīàn", input: "xīàn", accepted: xianPronunciations, verdict: .correct, noteContains: "xī'ān", mismatches: [1]),

            // 对不起 (3-syllable word)
            CheckCase("对不起 duibuqi", input: "duibuqi", accepted: duibuqiPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("对不起 dui4bu0qi3", input: "dui4bu0qi3", accepted: duibuqiPronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("对不起 mismatch [0, 2]", input: "dui1bu5qi2", accepted: duibuqiPronunciations, verdict: .correct, noteContains: "duìbuqǐ", mismatches: [0, 2]),
            CheckCase("对不起 mismatch [0, 1, 2]", input: "dui1bu4qi2", accepted: duibuqiPronunciations, verdict: .correct, noteContains: "duìbuqǐ", mismatches: [0, 1, 2]),

            // 的 (neutral tone)
            CheckCase("的 de", input: "de", accepted: dePronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("的 de5", input: "de5", accepted: dePronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("的 de0", input: "de0", accepted: dePronunciations, verdict: .correct, expectNilNote: true),
            CheckCase("的 wrong tone de2", input: "de2", accepted: dePronunciations, verdict: .correct, noteContains: "de", mismatches: [0]),

            // Empty & degenerate inputs
            CheckCase("empty string", input: "", accepted: niPronunciations, verdict: .wrong, expectNilNote: true),
            CheckCase("spaces only", input: "   \t\n ", accepted: niPronunciations, verdict: .wrong, expectNilNote: true),
            CheckCase("separators only", input: "' - ’", accepted: niPronunciations, verdict: .wrong, expectNilNote: true),
            CheckCase("empty accepted list", input: "ni3", accepted: [], verdict: .wrong, expectNilNote: true),
        ]

        XCTAssertGreaterThanOrEqual(cases.count, 60, "Table must cover at least 60 cases")

        for testCase in cases {
            let result = Pinyin.check(input: testCase.input, accepted: testCase.accepted)
            XCTAssertEqual(
                result.verdict,
                testCase.expectedVerdict,
                "[\(testCase.label)] input='\(testCase.input)' verdict mismatch"
            )
            XCTAssertEqual(
                result.toneMismatchSyllables,
                testCase.expectedMismatches,
                "[\(testCase.label)] input='\(testCase.input)' toneMismatchSyllables mismatch"
            )
            if testCase.expectNilNote {
                XCTAssertNil(
                    result.note,
                    "[\(testCase.label)] input='\(testCase.input)' expected nil note, got '\(result.note ?? "")'"
                )
            }
            if let expectedSub = testCase.expectedNoteSubstring {
                let note = result.note ?? ""
                XCTAssertTrue(
                    note.contains(expectedSub),
                    "[\(testCase.label)] input='\(testCase.input)' expected note containing '\(expectedSub)', got '\(note)'"
                )
            }
        }
    }

    // MARK: - Pinyin.normalize tests

    func testPinyinNormalize() {
        let cases: [(input: String, base: String, tones: [Int?])] = [
            ("ni", "ni", [nil]),
            ("ni3", "ni", [3]),
            ("nǐ", "ni", [3]),
            (" Ni 3 ", "ni", [3]),
            ("ni\u{030C}", "ni", [3]),
            ("de0", "de", [5]),
            ("de5", "de", [5]),
            ("nv3", "nv", [3]),
            ("nü3", "nv", [3]),
            ("nu:3", "nv", [3]),
            ("n ü3", "nv", [3]),
            ("nu :3", "nv", [3]),
            ("n’u-:3", "nv", [3]),
            ("n-v3", "nv", [3]),
            ("xian ü2", "xianyu", [nil, 2]),
            ("nǚ", "nv", [3]),
            ("nu3", "nu", [3]),
            ("lu:e4", "lve", [4]),
            ("lve4", "lve", [4]),
            ("lüè", "lve", [4]),
            ("qv4", "qu", [4]),
            ("qü4", "qu", [4]),
            ("qu:4", "qu", [4]),
            ("ü3", "yu", [3]),
            ("v3", "yu", [3]),
            ("u:3", "yu", [3]),
            ("üe4", "yue", [4]),
            ("pengyou", "pengyou", [nil, nil]),
            ("peng you", "pengyou", [nil, nil]),
            ("peng-you", "pengyou", [nil, nil]),
            ("peng2you5", "pengyou", [2, 5]),
            ("peng2you0", "pengyou", [2, 5]),
            ("péngyou", "pengyou", [2, nil]),
            ("pengyǒu", "pengyou", [nil, 3]),
            ("pengyou3", "pengyou", [nil, 3]),
            ("peng 2 you 5", "pengyou", [2, 5]),
            ("xi'an", "xian", [nil, nil]),
            ("xī'ān", "xian", [1, 1]),
            ("xīān", "xian", [1, 1]),
            ("yidianr", "yidianr", [nil, nil]),
            ("yi1dianr3", "yidianr", [1, 3]),
            ("yi1dian3r", "yidianr", [1, 3]),
            ("yīdiǎnr", "yidianr", [1, 3]),
            ("", "", []),
            ("   ", "", []),
        ]

        for testCase in cases {
            let normalized = Pinyin.normalize(testCase.input)
            XCTAssertEqual(
                normalized.base,
                testCase.base,
                "normalize('\(testCase.input)').base mismatch"
            )
            XCTAssertEqual(
                normalized.tones,
                testCase.tones,
                "normalize('\(testCase.input)').tones mismatch"
            )
        }
    }

    // MARK: - Pinyin.marks tests

    func testPinyinMarks() {
        let cases: [(numbered: String, expected: String)] = [
            // Required brief examples
            ("lv4", "lǜ"),
            ("ni3 hao3", "nǐ hǎo"),
            // Standard placement rule: a
            ("ma1", "mā"),
            ("hao3", "hǎo"),
            ("jiao4", "jiào"),
            ("zhuan1", "zhuān"),
            ("xian1", "xiān"),
            // Standard placement rule: e
            ("mei2", "méi"),
            ("xue2", "xué"),
            ("yue4", "yuè"),
            ("er2", "ér"),
            ("lve4", "lüè"),
            ("lu:e4", "lüè"),
            ("nve4", "nüè"),
            // Standard placement rule: o of ou
            ("gou3", "gǒu"),
            ("you3", "yǒu"),
            ("shou1", "shōu"),
            // Standard placement rule: last vowel (iu, ui, uo, i, u, ü)
            ("liu2", "liú"),
            ("jiu3", "jiǔ"),
            ("dui4", "duì"),
            ("shui3", "shuǐ"),
            ("duo1", "duō"),
            ("zhong1", "zhōng"),
            ("qu3", "qǔ"),
            ("yu2", "yú"),
            ("nu:3", "nǚ"),
            ("nu\u{0308}3", "nǚ"),
            ("nv3", "nǚ"),
            ("lv3", "lǚ"),
            // Neutral tones (5 and 0) & unmarked ü
            ("peng2 you5", "péng you"),
            ("peng2 you0", "péng you"),
            ("lv5", "lü"),
            ("nu:5", "nü"),
            // Erhua & multi-syllable separators
            ("yi1 dianr3", "yī diǎnr"),
            ("yi1 dian3r", "yī diǎnr"),
            ("ni3hao3", "nǐhǎo"),
            ("xi1'an1", "xī'ān"),
            ("ni3-hao3", "nǐ-hǎo"),
            // Case preservation & passthrough
            ("Bei3 jing1", "Běi jīng"),
            ("An1 hui1", "Ān huī"),
            ("nǐ hǎo", "nǐ hǎo"),
            ("", ""),
        ]

        for testCase in cases {
            XCTAssertEqual(
                Pinyin.marks(testCase.numbered),
                testCase.expected,
                "marks('\(testCase.numbered)') mismatch"
            )
        }
    }

    // MARK: - PM-15 Pronunciation matrix (switches off and on, main audio key asserted)

    func testPronunciationMatrixVariantsOnStandardItems() {
        let xing = Item(
            id: ItemID(kind: .character, key: "行"),
            text: "行",
            rank: 112,
            pronunciations: xingPronunciations,
            glosses: [Gloss(lang: .en, text: "to walk", isPrimary: true)]
        )
        let he = Item(
            id: ItemID(kind: .character, key: "和"),
            text: "和",
            rank: 24,
            pronunciations: hePronunciations,
            glosses: [Gloss(lang: .en, text: "and", isPrimary: true)]
        )
        let laji = Item(
            id: ItemID(kind: .word, key: "垃圾"),
            text: "垃圾",
            rank: 1850,
            pronunciations: lajiPronunciations,
            glosses: [Gloss(lang: .en, text: "trash", isPrimary: true)]
        )
        let shi = Item(
            id: ItemID(kind: .character, key: "是"),
            text: "是",
            rank: 4,
            pronunciations: shiPronunciations,
            glosses: [Gloss(lang: .en, text: "to be", isPrimary: true)]
        )

        let switchesOff = UserSettings()
        XCTAssertTrue(switchesOff.enabledVarieties.isEmpty)
        let switchesOn = UserSettings(enabledVarieties: Set(Variety.allCases))

        // Main audio key is always the first standard reading regardless of variant switches.
        XCTAssertEqual(xing.standardPronunciations.first?.audioKey, "cmn-xing2")
        XCTAssertEqual(he.standardPronunciations.first?.audioKey, "cmn-he2")
        XCTAssertEqual(laji.standardPronunciations.first?.audioKey, "cmn-垃圾")
        XCTAssertEqual(shi.standardPronunciations.first?.audioKey, "cmn-shi4")

        for settings in [switchesOff, switchesOn] {
            // Visible variants depend on settings, but standard pronunciations and typed-answer matrix do not.
            if settings.enabledVarieties.isEmpty {
                XCTAssertTrue(he.variants(settings.enabledVarieties).isEmpty)
                XCTAssertTrue(laji.variants(settings.enabledVarieties).isEmpty)
                XCTAssertTrue(shi.variants(settings.enabledVarieties).isEmpty)
            } else {
                XCTAssertEqual(he.variants(settings.enabledVarieties).map(\.pinyin), ["han4"])
                XCTAssertEqual(laji.variants(settings.enabledVarieties).map(\.pinyin), ["le4 se4"])
                XCTAssertEqual(shi.variants(settings.enabledVarieties).map(\.pinyin), ["si4"])
            }

            // 行: both standard readings accepted without note.
            XCTAssertEqual(Pinyin.check(input: "xing2", accepted: xing.pronunciations).verdict, .correct)
            XCTAssertNil(Pinyin.check(input: "xing2", accepted: xing.pronunciations).note)
            XCTAssertEqual(Pinyin.check(input: "hang2", accepted: xing.pronunciations).verdict, .correct)
            XCTAssertNil(Pinyin.check(input: "hang2", accepted: xing.pronunciations).note)

            // 和: standard readings accepted without note; Taiwan reading accepted with standard note.
            XCTAssertEqual(Pinyin.check(input: "he2", accepted: he.pronunciations).verdict, .correct)
            XCTAssertNil(Pinyin.check(input: "he2", accepted: he.pronunciations).note)
            let heTaiwan = Pinyin.check(input: "han4", accepted: he.pronunciations)
            XCTAssertEqual(heTaiwan.verdict, .correct)
            XCTAssertTrue(heTaiwan.note?.contains("hé") == true)
            XCTAssertTrue(heTaiwan.toneMismatchSyllables.isEmpty)

            // 垃圾: standard accepted without note; Taiwan le4se4 accepted with standard note giving lājī.
            let lajiStandard = Pinyin.check(input: "la1ji1", accepted: laji.pronunciations)
            XCTAssertEqual(lajiStandard.verdict, .correct)
            XCTAssertNil(lajiStandard.note)
            let lajiTaiwan = Pinyin.check(input: "le4se4", accepted: laji.pronunciations)
            XCTAssertEqual(lajiTaiwan.verdict, .correct)
            XCTAssertTrue(lajiTaiwan.note?.contains("lājī") == true)
            XCTAssertTrue(lajiTaiwan.toneMismatchSyllables.isEmpty)

            // 是: standard accepted; southern si4 NEVER accepted even when switches are on.
            let shiStandard = Pinyin.check(input: "shi4", accepted: shi.pronunciations)
            XCTAssertEqual(shiStandard.verdict, .correct)
            XCTAssertNil(shiStandard.note)
            let shiSouthern = Pinyin.check(input: "si4", accepted: shi.pronunciations)
            XCTAssertEqual(shiSouthern.verdict, .wrong)
            XCTAssertNil(shiSouthern.note)
            XCTAssertTrue(shiSouthern.toneMismatchSyllables.isEmpty)
        }
    }

    func testCheckFallsBackToMarksWhenPronunciationMarksEmpty() {
        let minimalAccepted = [
            Pronunciation(variety: .standard, position: 0, pinyin: "la1 ji1", pinyinMarks: "", audioKey: "cmn-垃圾"),
            Pronunciation(variety: .taiwan, position: 0, pinyin: "le4 se4", pinyinMarks: "", audioKey: nil),
        ]

        let variantResult = Pinyin.check(input: "le4se4", accepted: minimalAccepted)
        XCTAssertEqual(variantResult.verdict, .correct)
        XCTAssertEqual(variantResult.note, "Standard: lā jī")
        XCTAssertTrue(variantResult.toneMismatchSyllables.isEmpty)

        let variantMismatchResult = Pinyin.check(input: "le1se4", accepted: minimalAccepted)
        XCTAssertEqual(variantMismatchResult.verdict, .correct)
        XCTAssertEqual(variantMismatchResult.note, "Tone: lè sè · Standard: lā jī")
        XCTAssertEqual(variantMismatchResult.toneMismatchSyllables, [0])

        let toneMismatchResult = Pinyin.check(input: "la2ji1", accepted: minimalAccepted)
        XCTAssertEqual(toneMismatchResult.verdict, .correct)
        XCTAssertEqual(toneMismatchResult.note, "Tone: lā jī")
        XCTAssertEqual(toneMismatchResult.toneMismatchSyllables, [0])
    }
}
