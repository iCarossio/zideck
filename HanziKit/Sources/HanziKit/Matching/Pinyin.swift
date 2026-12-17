import Foundation

/// Mandarin pinyin normalisation, tone-mark formatting, and typed-answer comparison.
public enum Pinyin {
    // MARK: - Public API

    /// Normalises a typed or dictionary pinyin string into its concatenated base
    /// letters and per-syllable tones.
    ///
    /// - Lower-cases and trims the input.
    /// - Drops whitespace, apostrophes (`'`, `’`, `ʼ`), and hyphens (`-`, `‑`).
    /// - Maps tone-marked vowels (NFC or NFD) to plain vowels and records their tone (`1...4`).
    /// - Accepts tone digits `1...5` and `0` (normalised to `5`, neutral tone) after a syllable,
    ///   including with intervening spaces (e.g. `" Ni 3 "` -> `("ni", [3])`).
    /// - Maps `ü`, `v`, `u:`, and `yu`-less forms to one canonical representation:
    ///   `v` after `n`/`l` (distinct from `nu`/`lu`), `u` after `j`/`q`/`x`/`y`, and `yu` when bare.
    public static func normalize(_ input: String) -> (base: String, tones: [Int?]) {
        let parsed = parse(input)
        return (base: parsed.base, tones: parsed.syllableTones)
    }

    /// Compares a learner's typed pinyin against an item's pronunciations.
    ///
    /// Rules (per `PLAN.md` pronunciation matrix and PM-15 / PM-28):
    /// - `.southern` pronunciations are listening-only and never accepted.
    /// - `.correct` when the normalised base equals the concatenated base of any eligible pronunciation.
    /// - Standard readings matching the typed tones (or with untyped tones) return `.correct` with `note == nil`.
    /// - Readings that match only an `.erhua`, `.fullTone`, or `.taiwan` variety return `.correct`
    ///   with a note giving the primary standard reading.
    /// - When tones were typed and differ from every accepted reading with that base, the verdict is still
    ///   `.correct`, accompanied by a note with tone-marked pinyin and the zero-based `toneMismatchSyllables`
    ///   aligned to the accepted reading's syllable boundaries. If only a variant matches the base,
    ///   the note includes both its corrected tones and the primary standard reading, when available.
    /// - The matched pronunciation identifies the reading used for the tone comparison.
    /// - Otherwise `.wrong`.
    public static func check(
        input: String,
        accepted: [Pronunciation]
    ) -> (verdict: FieldVerdict, note: String?, toneMismatchSyllables: [Int], matchedPronunciation: Pronunciation?) {
        let parsed = parse(input)
        guard !parsed.base.isEmpty else {
            return (.wrong, nil, [], nil)
        }

        let eligible = accepted.filter { $0.variety != .southern }
        guard !eligible.isEmpty else {
            return (.wrong, nil, [], nil)
        }

        let standards = eligible
            .filter { $0.variety == .standard }
            .sorted { $0.position < $1.position }
        let variants = eligible
            .filter { $0.variety != .standard }
            .sorted { $0.position < $1.position }

        let standardMatches: [(pronunciation: Pronunciation, syllables: [ExpectedSyllable])] =
            standards.compactMap { pronunciation in
                let syllables = expectedSyllables(from: pronunciation)
                let base = syllables.map(\.base).joined()
                guard !base.isEmpty, base == parsed.base else { return nil }
                return (pronunciation, syllables)
            }

        let variantMatches: [(pronunciation: Pronunciation, syllables: [ExpectedSyllable])] =
            variants.compactMap { pronunciation in
                let syllables = expectedSyllables(from: pronunciation)
                let base = syllables.map(\.base).joined()
                guard !base.isEmpty, base == parsed.base else { return nil }
                return (pronunciation, syllables)
            }

        guard !standardMatches.isEmpty || !variantMatches.isEmpty else {
            return (.wrong, nil, [], nil)
        }

        let primaryStandardDisplay = standards.first.map(displayPinyin)

        // Priority 1: matches a standard reading with no tone mismatches.
        let standardResults = standardMatches.map { match in
            (
                pronunciation: match.pronunciation,
                mismatches: toneMismatches(parsed: parsed, against: match.syllables)
            )
        }
        if let match = standardResults.first(where: { $0.mismatches.isEmpty }) {
            return (.correct, nil, [], match.pronunciation)
        }

        // Priority 2: matches an accepted regional/stylistic variant with no tone mismatches.
        let variantResults = variantMatches.map { match in
            (
                pronunciation: match.pronunciation,
                mismatches: toneMismatches(parsed: parsed, against: match.syllables)
            )
        }
        if let match = variantResults.first(where: { $0.mismatches.isEmpty }) {
            let note = primaryStandardDisplay.map { "Standard: \($0)" }
            return (.correct, note, [], match.pronunciation)
        }

        // Priority 3: base matched, but typed tones differ from every matching accepted reading.
        if let bestStandard = standardResults.min(by: { lhs, rhs in
            if lhs.mismatches.count != rhs.mismatches.count {
                return lhs.mismatches.count < rhs.mismatches.count
            }
            return lhs.pronunciation.position < rhs.pronunciation.position
        }) {
            let rightReadings = standardMatches
                .map { displayPinyin($0.pronunciation) }
                .uniquedPreservingOrder()
            let note = "Tone: \(rightReadings.joined(separator: " / "))"
            return (.correct, note, bestStandard.mismatches, bestStandard.pronunciation)
        }

        // Only variant reading(s) matched the base, and typed tones also mismatched.
        if let bestVariant = variantResults.min(by: { lhs, rhs in
            if lhs.mismatches.count != rhs.mismatches.count {
                return lhs.mismatches.count < rhs.mismatches.count
            }
            return lhs.pronunciation.position < rhs.pronunciation.position
        }) {
            var note = "Tone: \(displayPinyin(bestVariant.pronunciation))"
            if let standardDisplay = primaryStandardDisplay {
                note += " · Standard: \(standardDisplay)"
            }
            return (.correct, note, bestVariant.mismatches, bestVariant.pronunciation)
        }

        return (.wrong, nil, [], nil)
    }

    /// Converts numbered pinyin into tone-marked pinyin (e.g. `"lv4"` -> `"lǜ"`, `"ni3 hao3"` -> `"nǐ hǎo"`).
    ///
    /// Tone mark placement follows the standard Hanyu Pinyin rule:
    /// `a`, else `e`, else the `o` of `ou`, else the last vowel.
    public static func marks(_ numbered: String) -> String {
        guard !numbered.isEmpty else { return "" }

        var output = ""
        var currentLetters = ""
        let chars = Array(numbered)
        var i = 0

        func flushCurrent(tone: Int?) {
            guard !currentLetters.isEmpty else { return }
            output.append(applyToneMark(to: currentLetters, tone: tone))
            currentLetters.removeAll(keepingCapacity: true)
        }

        while i < chars.count {
            let ch = chars[i]

            if ch.isLetter {
                // Keep `u:` / `U:` attached inside the syllable letters.
                if (ch == "u" || ch == "U"), i + 1 < chars.count, chars[i + 1] == ":" {
                    currentLetters.append(ch)
                    currentLetters.append(":")
                    i += 2
                    continue
                }
                currentLetters.append(ch)
                i += 1
                continue
            }

            if let digitTone = parseToneDigit(ch), !currentLetters.isEmpty {
                flushCurrent(tone: digitTone)
                i += 1
                continue
            }

            flushCurrent(tone: nil)
            output.append(ch)
            i += 1
        }

        flushCurrent(tone: nil)
        return output
    }

    // MARK: - Internal Data Structures

    private struct NormalizedLetter {
        var char: Character
        var vowelTone: Int?
        var trailingDigitTone: Int?
    }

    private struct ParsedSegment {
        var letters: [NormalizedLetter]
    }

    private struct ParsedInput {
        var letters: [NormalizedLetter]
        var syllableTones: [Int?]

        var base: String {
            String(letters.map(\.char))
        }
    }

    private struct ExpectedSyllable {
        var base: String
        var tone: Int
    }

    // MARK: - Parsing & Normalisation

    private static func parse(_ input: String) -> ParsedInput {
        let segments = parseSegments(input)
        guard !segments.isEmpty else {
            return ParsedInput(letters: [], syllableTones: [])
        }

        // Merge standalone erhua `r` (e.g. `yi1 dian3r`, `yi1 dian3 r5`) onto the preceding syllable segment.
        let mergedSegments = mergeErhuaSegments(segments)

        // Segment each contiguous letter chunk into Mandarin syllables for `tones`.
        var allLetters: [NormalizedLetter] = []
        var allTones: [Int?] = []

        for segment in mergedSegments {
            allLetters.append(contentsOf: segment.letters)
            let chunkTones = extractSyllableTones(from: segment.letters)
            allTones.append(contentsOf: chunkTones)
        }

        return ParsedInput(letters: allLetters, syllableTones: allTones)
    }

    private static func appendUmlaut(tone: Int?, into current: inout [NormalizedLetter]) {
        if let previous = current.last?.char {
            switch previous {
            case "n", "l":
                current.append(
                    NormalizedLetter(
                        char: "v",
                        vowelTone: tone,
                        trailingDigitTone: nil
                    )
                )
            case "j", "q", "x", "y":
                current.append(
                    NormalizedLetter(
                        char: "u",
                        vowelTone: tone,
                        trailingDigitTone: nil
                    )
                )
            default:
                // Bare `ü`/`v`/`u:` after another syllable ending (e.g. `daü`) -> `yu`.
                current.append(
                    NormalizedLetter(
                        char: "y",
                        vowelTone: nil,
                        trailingDigitTone: nil
                    )
                )
                current.append(
                    NormalizedLetter(
                        char: "u",
                        vowelTone: tone,
                        trailingDigitTone: nil
                    )
                )
            }
        } else {
            // Bare `ü`/`v`/`u:` at syllable start (`yu`-less form, e.g. `ü3` / `v3` / `u:3` / `üe4`) -> `yu`.
            current.append(
                NormalizedLetter(
                    char: "y",
                    vowelTone: nil,
                    trailingDigitTone: nil
                )
            )
            current.append(
                NormalizedLetter(
                    char: "u",
                    vowelTone: tone,
                    trailingDigitTone: nil
                )
            )
        }
    }

    private static func mergeErhuaSegments(_ segments: [ParsedSegment]) -> [ParsedSegment] {
        var result: [ParsedSegment] = []
        for segment in segments {
            if segment.letters.count == 1,
               segment.letters[0].char == "r",
               segment.letters[0].vowelTone == nil,
               let prev = result.last,
               let prevLast = prev.letters.last,
               prevLast.char != "r",
               prev.letters.contains(where: { isPinyinVowel($0.char) })
            {
                var rLetter = segment.letters[0]
                if rLetter.trailingDigitTone == 5 {
                    rLetter.trailingDigitTone = nil
                }
                result[result.count - 1].letters.append(rLetter)
            } else {
                result.append(segment)
            }
        }
        return result
    }

    private static func extractSyllableTones(from letters: [NormalizedLetter]) -> [Int?] {
        let ranges = segmentSyllableRanges(letters)
        return ranges.map { range in
            extractTone(in: letters[range])
        }
    }

    private static func extractTone(in slice: ArraySlice<NormalizedLetter>) -> Int? {
        var digitTone: Int?
        var vowelTone: Int?
        for letter in slice {
            if let t = letter.trailingDigitTone {
                digitTone = t
            }
            if let t = letter.vowelTone {
                vowelTone = t
            }
        }
        return digitTone ?? vowelTone
    }

    private static func segmentSyllableRanges(_ letters: [NormalizedLetter]) -> [Range<Int>] {
        let n = letters.count
        guard n > 0 else { return [] }

        // Dynamic programming minimising (syllableCount, erhuaCount).
        struct State {
            var syllables: Int
            var erhua: Int
            var prev: Int
        }

        var dp = Array<State?>(repeating: nil, count: n + 1)
        dp[0] = State(syllables: 0, erhua: 0, prev: -1)

        let chars = letters.map(\.char)

        for start in 0..<n {
            guard let baseState = dp[start] else { continue }
            let maxEnd = min(n, start + 7) // longest Mandarin syllable with erhua is 7 chars (e.g. zhuangr)
            for end in (start + 1)...maxEnd {
                // At most one tone diacritic per syllable.
                var diacriticCount = 0
                for idx in start..<end where letters[idx].vowelTone != nil {
                    diacriticCount += 1
                }
                if diacriticCount > 1 { continue }

                // At most one explicit digit tone per syllable, and only at the end (or before erhua `r`).
                var validDigitPositions = true
                var digitCount = 0
                for idx in start..<end where letters[idx].trailingDigitTone != nil {
                    digitCount += 1
                    let isLast = (idx == end - 1)
                    let isBeforeErhuaR = (idx == end - 2 && chars[end - 1] == "r")
                    if !isLast && !isBeforeErhuaR {
                        validDigitPositions = false
                        break
                    }
                }
                if !validDigitPositions || digitCount > 1 { continue }

                let token = String(chars[start..<end])
                let erhuaCost: Int
                if validSyllables.contains(token) {
                    erhuaCost = 0
                } else if token.count >= 2,
                          token.last == "r",
                          token != "er",
                          validSyllables.contains(String(token.dropLast()))
                {
                    erhuaCost = 1
                } else {
                    continue
                }

                let candidate = State(
                    syllables: baseState.syllables + 1,
                    erhua: baseState.erhua + erhuaCost,
                    prev: start
                )
                if let existing = dp[end] {
                    if candidate.syllables < existing.syllables ||
                        (candidate.syllables == existing.syllables && candidate.erhua < existing.erhua)
                    {
                        dp[end] = candidate
                    }
                } else {
                    dp[end] = candidate
                }
            }
        }

        if dp[n] != nil {
            var ranges: [Range<Int>] = []
            var cursor = n
            while cursor > 0, let state = dp[cursor] {
                ranges.append(state.prev..<cursor)
                cursor = state.prev
            }
            return ranges.reversed()
        }

        // Unrecognised non-pinyin sequence: keep as a single chunk.
        return [0..<n]
    }

    // MARK: - Expected Pronunciation Syllables & Tone Comparison

    private static func expectedSyllables(from pronunciation: Pronunciation) -> [ExpectedSyllable] {
        let source = pronunciation.pinyin.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSegments = parseSegments(source.isEmpty ? pronunciation.pinyinMarks : source)
        guard !rawSegments.isEmpty else { return [] }
        let merged = mergeErhuaSegments(rawSegments)

        var result: [ExpectedSyllable] = []
        for segment in merged {
            let ranges = segmentSyllableRanges(segment.letters)
            for range in ranges {
                let slice = segment.letters[range]
                let base = String(slice.map(\.char))
                let tone = extractTone(in: slice) ?? 5
                result.append(ExpectedSyllable(base: base, tone: tone))
            }
        }
        return result
    }

    private static func parseSegments(_ input: String) -> [ParsedSegment] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let chars = Array(trimmed.lowercased())
        var segments: [ParsedSegment] = []
        var current: [NormalizedLetter] = []
        var canAttachDigitToLast = false
        var i = 0

        func commitCurrent() {
            if !current.isEmpty {
                segments.append(ParsedSegment(letters: current))
                current.removeAll(keepingCapacity: true)
            }
        }

        while i < chars.count {
            let ch = chars[i]
            if isDroppedSeparator(ch) {
                commitCurrent()
                i += 1
                continue
            }

            if let tone = parseToneDigit(ch), canAttachDigitToLast {
                if !current.isEmpty {
                    current[current.count - 1].trailingDigitTone = tone
                    commitCurrent()
                } else if !segments.isEmpty {
                    let lastSegIdx = segments.count - 1
                    let lastLetterIdx = segments[lastSegIdx].letters.count - 1
                    segments[lastSegIdx].letters[lastLetterIdx].trailingDigitTone = tone
                }
                canAttachDigitToLast = false
                i += 1
                continue
            }

            let decoded = decodeCharacter(ch)
            var umlautEnd = i
            if decoded.base == "u", !decoded.isUmlaut,
               let next = chars[(i + 1)...].firstIndex(where: { !isDroppedSeparator($0) }),
               chars[next] == ":" {
                umlautEnd = next
            }

            if decoded.isUmlaut || decoded.base == "v" || umlautEnd != i {
                if current.isEmpty, let previous = segments.last,
                   endsInUmlautInitial(previous.letters) {
                    current = segments.removeLast().letters
                }
                appendUmlaut(tone: decoded.tone, into: &current)
                canAttachDigitToLast = true
                i = umlautEnd + 1
                continue
            }

            current.append(
                NormalizedLetter(
                    char: decoded.base,
                    vowelTone: decoded.tone,
                    trailingDigitTone: nil
                )
            )
            canAttachDigitToLast = decoded.base.isLetter
            i += 1
        }

        commitCurrent()
        return segments
    }

    private static func endsInUmlautInitial(_ letters: [NormalizedLetter]) -> Bool {
        guard let last = letters.last, last.trailingDigitTone == nil, last.vowelTone == nil else {
            return false
        }

        switch last.char {
        case "l", "j", "q", "x", "y":
            return true
        case "n":
            // A separator after a complete syllable ending in -n can introduce bare ü.
            guard let range = segmentSyllableRanges(letters).last, range.count > 1 else { return true }
            return !validSyllables.contains(String(letters[range].map(\.char)))
        default:
            return false
        }
    }

    private static func toneMismatches(
        parsed: ParsedInput,
        against expected: [ExpectedSyllable]
    ) -> [Int] {
        var mismatches: [Int] = []
        var offset = 0

        for (index, syllable) in expected.enumerated() {
            let length = syllable.base.count
            let end = offset + length
            guard end <= parsed.letters.count else { break }

            let slice = parsed.letters[offset..<end]
            var typedTones: [Int] = []
            for letter in slice {
                if let t = letter.vowelTone {
                    typedTones.append(t)
                }
                if let t = letter.trailingDigitTone {
                    typedTones.append(t)
                }
            }

            if !typedTones.isEmpty {
                // Every tone marker typed inside this syllable must match the expected tone.
                if typedTones.contains(where: { $0 != syllable.tone }) {
                    mismatches.append(index)
                }
            }

            offset = end
        }

        return mismatches
    }

    private static func displayPinyin(_ pronunciation: Pronunciation) -> String {
        let marked = pronunciation.pinyinMarks.trimmingCharacters(in: .whitespacesAndNewlines)
        if !marked.isEmpty {
            return marked
        }
        return marks(pronunciation.pinyin)
    }

    // MARK: - Tone Mark Formatting Helpers

    private static func applyToneMark(to rawSyllable: String, tone: Int?) -> String {
        // Convert `v` and `u:` to `ü` (or `u` after `j`/`q`/`x`/`y`), preserving case.
        let chars = Array(rawSyllable)
        var converted: [Character] = []
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            let prevLower = converted.last.map { String($0).lowercased() }
            let afterJQXY = (prevLower == "j" || prevLower == "q" || prevLower == "x" || prevLower == "y")

            if (ch == "u" || ch == "U"), i + 1 < chars.count, chars[i + 1] == ":" {
                if afterJQXY {
                    converted.append(ch)
                } else {
                    converted.append(ch == "U" ? "Ü" : "ü")
                }
                i += 2
                continue
            }

            if ch == "v" || ch == "V" {
                if afterJQXY {
                    converted.append(ch == "V" ? "U" : "u")
                } else {
                    converted.append(ch == "V" ? "Ü" : "ü")
                }
                i += 1
                continue
            }

            converted.append(ch)
            i += 1
        }

        guard let tone, (1...4).contains(tone) else {
            return String(converted)
        }

        guard let targetIndex = toneMarkTargetIndex(in: converted) else {
            return String(converted)
        }

        if let marked = markedCharacter(converted[targetIndex], tone: tone) {
            converted[targetIndex] = marked
        }
        return String(converted)
    }

    private static func toneMarkTargetIndex(in chars: [Character]) -> Int? {
        let lowered = chars.map { Character(String($0).lowercased()) }

        // 1. `a`
        if let idx = lowered.firstIndex(of: "a") {
            return idx
        }
        // 2. `e`
        if let idx = lowered.firstIndex(of: "e") {
            return idx
        }
        // 3. `o` of `ou`
        if lowered.count >= 2 {
            for idx in 0..<(lowered.count - 1) where lowered[idx] == "o" && lowered[idx + 1] == "u" {
                return idx
            }
        }
        // 4. Last vowel (`a`, `e`, `i`, `o`, `u`, `ü`)
        if let idx = lowered.lastIndex(where: { isPinyinVowel($0) }) {
            return idx
        }
        // 5. Fallback for syllabic nasals (`n`, `m`, e.g. `ng2`, `m2`)
        if let idx = lowered.firstIndex(where: { $0 == "n" || $0 == "m" }) {
            return idx
        }
        return nil
    }

    private static func markedCharacter(_ char: Character, tone: Int) -> Character? {
        guard (1...4).contains(tone), let variants = toneMarkTable[char] else {
            return nil
        }
        return variants[tone - 1]
    }

    // MARK: - Character Decoding Helpers

    private static func decodeCharacter(_ ch: Character) -> (base: Character, isUmlaut: Bool, tone: Int?) {
        let decomposed = String(ch).decomposedStringWithCanonicalMapping
        var baseScalar: Unicode.Scalar?
        var isUmlaut = false
        var tone: Int?

        for scalar in decomposed.unicodeScalars {
            switch scalar.value {
            case 0x0308: // COMBINING DIAERESIS
                isUmlaut = true
            case 0x0304: // COMBINING MACRON -> tone 1
                tone = 1
            case 0x0301: // COMBINING ACUTE ACCENT -> tone 2
                tone = 2
            case 0x030C, 0x0306: // COMBINING CARON (or BREVE) -> tone 3
                tone = 3
            case 0x0300: // COMBINING GRAVE ACCENT -> tone 4
                tone = 4
            case 0x0302: // COMBINING CIRCUMFLEX (e.g. `ê`) -> drop modifier, keep base `e`
                break
            default:
                if baseScalar == nil {
                    baseScalar = scalar
                }
            }
        }

        let base = baseScalar.map { Character($0) } ?? ch
        return (base: base, isUmlaut: isUmlaut && base == "u", tone: tone)
    }

    private static func isDroppedSeparator(_ ch: Character) -> Bool {
        ch.isWhitespace || ch == "'" || ch == "\u{2019}" || ch == "\u{02BC}" || ch == "-" || ch == "\u{2011}"
    }

    private static func parseToneDigit(_ ch: Character) -> Int? {
        switch ch {
        case "1": return 1
        case "2": return 2
        case "3": return 3
        case "4": return 4
        case "5", "0": return 5
        default: return nil
        }
    }

    private static func isPinyinVowel(_ ch: Character) -> Bool {
        switch ch {
        case "a", "e", "i", "o", "u", "ü", "v":
            return true
        default:
            return false
        }
    }

    // MARK: - Static Tables

    private static let toneMarkTable: [Character: [Character]] = [
        "a": ["ā", "á", "ǎ", "à"],
        "e": ["ē", "é", "ě", "è"],
        "i": ["ī", "í", "ǐ", "ì"],
        "o": ["ō", "ó", "ǒ", "ò"],
        "u": ["ū", "ú", "ǔ", "ù"],
        "ü": ["ǖ", "ǘ", "ǚ", "ǜ"],
        "A": ["Ā", "Á", "Ǎ", "À"],
        "E": ["Ē", "É", "Ě", "È"],
        "I": ["Ī", "Í", "Ǐ", "Ì"],
        "O": ["Ō", "Ó", "Ǒ", "Ò"],
        "U": ["Ū", "Ú", "Ǔ", "Ù"],
        "Ü": ["Ǖ", "Ǘ", "Ǚ", "Ǜ"],
        "n": ["n", "ń", "ň", "ǹ"],
        "N": ["N", "Ń", "Ň", "Ǹ"],
        "m": ["m", "ḿ", "m", "m\u{0300}"],
        "M": ["M", "Ḿ", "M", "M\u{0300}"],
    ]

    /// Complete standard Mandarin syllable inventory using canonical `v` for `nü`/`lü`.
    private static let validSyllables: Set<String> = [
        // Zero initial & interjections
        "a", "ai", "an", "ang", "ao",
        "e", "ei", "en", "eng", "er",
        "o", "ou",
        "m", "n", "ng", "hm", "hng",
        // b
        "ba", "bai", "ban", "bang", "bao", "bei", "ben", "beng",
        "bi", "bian", "biao", "bie", "bin", "bing", "bo", "bu",
        // p
        "pa", "pai", "pan", "pang", "pao", "pei", "pen", "peng",
        "pi", "pian", "piao", "pie", "pin", "ping", "po", "pou", "pu",
        // m
        "ma", "mai", "man", "mang", "mao", "me", "mei", "men", "meng",
        "mi", "mian", "miao", "mie", "min", "ming", "miu", "mo", "mou", "mu",
        // f
        "fa", "fan", "fang", "fei", "fen", "feng", "fiao", "fo", "fou", "fu",
        // d
        "da", "dai", "dan", "dang", "dao", "de", "dei", "den", "deng",
        "di", "dia", "dian", "diao", "die", "ding", "diu",
        "dong", "dou", "du", "duan", "dui", "dun", "duo",
        // t
        "ta", "tai", "tan", "tang", "tao", "te", "tei", "teng",
        "ti", "tian", "tiao", "tie", "ting",
        "tong", "tou", "tu", "tuan", "tui", "tun", "tuo",
        // n
        "na", "nai", "nan", "nang", "nao", "ne", "nei", "nen", "neng",
        "ni", "nian", "niang", "niao", "nie", "nin", "ning", "niu",
        "nong", "nou", "nu", "nuan", "nun", "nuo", "nv", "nve",
        // l
        "la", "lai", "lan", "lang", "lao", "le", "lei", "leng",
        "li", "lia", "lian", "liang", "liao", "lie", "lin", "ling", "liu",
        "lo", "long", "lou", "lu", "luan", "lun", "luo", "lv", "lve",
        // g
        "ga", "gai", "gan", "gang", "gao", "ge", "gei", "gen", "geng",
        "gong", "gou", "gu", "gua", "guai", "guan", "guang", "gui", "gun", "guo",
        // k
        "ka", "kai", "kan", "kang", "kao", "ke", "kei", "ken", "keng",
        "kong", "kou", "ku", "kua", "kuai", "kuan", "kuang", "kui", "kun", "kuo",
        // h
        "ha", "hai", "han", "hang", "hao", "he", "hei", "hen", "heng",
        "hong", "hou", "hu", "hua", "huai", "huan", "huang", "hui", "hun", "huo",
        // j
        "ji", "jia", "jian", "jiang", "jiao", "jie", "jin", "jing", "jiong", "jiu",
        "ju", "juan", "jue", "jun",
        // q
        "qi", "qia", "qian", "qiang", "qiao", "qie", "qin", "qing", "qiong", "qiu",
        "qu", "quan", "que", "qun",
        // x
        "xi", "xia", "xian", "xiang", "xiao", "xie", "xin", "xing", "xiong", "xiu",
        "xu", "xuan", "xue", "xun",
        // zh
        "zha", "zhai", "zhan", "zhang", "zhao", "zhe", "zhei", "zhen", "zheng", "zhi",
        "zhong", "zhou", "zhu", "zhua", "zhuai", "zhuan", "zhuang", "zhui", "zhun", "zhuo",
        // ch
        "cha", "chai", "chan", "chang", "chao", "che", "chen", "cheng", "chi",
        "chong", "chou", "chu", "chua", "chuai", "chuan", "chuang", "chui", "chun", "chuo",
        // sh
        "sha", "shai", "shan", "shang", "shao", "she", "shei", "shen", "sheng", "shi",
        "shou", "shu", "shua", "shuai", "shuan", "shuang", "shui", "shun", "shuo",
        // r
        "ran", "rang", "rao", "re", "ren", "reng", "ri",
        "rong", "rou", "ru", "rua", "ruan", "rui", "run", "ruo",
        // z
        "za", "zai", "zan", "zang", "zao", "ze", "zei", "zen", "zeng", "zi",
        "zong", "zou", "zu", "zuan", "zui", "zun", "zuo",
        // c
        "ca", "cai", "can", "cang", "cao", "ce", "cei", "cen", "ceng", "ci",
        "cong", "cou", "cu", "cuan", "cui", "cun", "cuo",
        // s
        "sa", "sai", "san", "sang", "sao", "se", "sei", "sen", "seng", "si",
        "song", "sou", "su", "suan", "sui", "sun", "suo",
        // y
        "ya", "yan", "yang", "yao", "ye", "yi", "yin", "ying", "yo", "yong", "you",
        "yu", "yuan", "yue", "yun",
        // w
        "wa", "wai", "wan", "wang", "wei", "wen", "weng", "wo", "wu",
    ]
}

private extension Array where Element: Hashable {
    func uniquedPreservingOrder() -> [Element] {
        var seen: Set<Element> = []
        var result: [Element] = []
        for element in self where seen.insert(element).inserted {
            result.append(element)
        }
        return result
    }
}
