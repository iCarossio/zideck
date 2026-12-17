import Foundation

enum TextNormalizer {
    private static let lexiconArticles: [Lang: [String]] = [
        .en: ["the", "a", "an"],
        .fr: ["le", "la", "les", "un", "une"],
        .es: ["el", "la", "los", "las", "un", "una"],
    ]

    private static let matcherArticles: [Lang: [String]] = [
        .en: ["the", "a", "an"],
        .fr: ["le", "la", "les", "un", "une", "du", "des"],
        .es: ["el", "la", "los", "las", "un", "una", "unos", "unas"],
    ]

    private static let bareMarkers: Set<String> = [
        "to", "the", "a", "an",
        "le", "la", "les", "un", "une", "du", "des", "l'", "se", "s'",
        "el", "los", "las", "unos", "unas",
    ]

    struct Text {
        let surface: String
        let normalized: String

        var words: [Substring] { normalized.split(separator: " ") }
        var letterCount: Int { normalized.count(where: \.isLetter) }
        var isMeaningful: Bool { normalized.count(where: { $0.isLetter || $0.isNumber }) > 1 }
    }

    /// Normalises a string exactly as specified in `docs/lexicon.md`.
    static func normalizeForLexicon(_ input: String, lang: Lang) -> String {
        var text = cleanUnicode(input, stripMarks: true, keepApostrophe: true)
        text = trimLeadingSpaceAndApostrophe(text)
        if lang == .en, text.hasPrefix("to ") {
            text.removeFirst(3)
        }
        text = stripLeadingArticle(text, lang: lang, articles: lexiconArticles[lang, default: []])
        if lang == .fr {
            text = stripFrenchReflexive(text)
        }
        return collapseWhitespace(text.replacingOccurrences(of: "'", with: ""))
    }

    /// Normalises an answer or gloss for matching, keeping a diacritic-bearing surface form
    /// for `NLTagger` and `NLEmbedding` alongside the lexicon-aligned normalised form.
    static func prepare(_ input: String, language: Lang? = nil) -> Text {
        let cleanedSurface = trimLeadingSpaceAndApostrophe(
            cleanUnicode(input, stripMarks: false, keepApostrophe: true)
        )

        if let language {
            let surface = stripMatcherPrefixes(cleanedSurface, lang: language)
            let normalized = collapseWhitespace(
                folding(surface).replacingOccurrences(of: "'", with: "")
            )
            return Text(surface: collapseWhitespace(surface), normalized: normalized)
        }

        // Language-agnostic check used to reject bare articles/markers across all supported languages.
        let folded = collapseWhitespace(folding(cleanedSurface))
        if bareMarkers.contains(folded) {
            return Text(surface: "", normalized: "")
        }
        let normalized = collapseWhitespace(folded.replacingOccurrences(of: "'", with: ""))
        return Text(surface: cleanedSurface, normalized: normalized)
    }

    /// Returns `true` when the raw input consists solely of an article or leading marker
    /// (in EN, FR, or ES) once case, diacritics, and non-apostrophe punctuation are stripped.
    static func isSingleArticleOrMarker(_ input: String) -> Bool {
        let cleaned = trimLeadingSpaceAndApostrophe(
            cleanUnicode(input, stripMarks: true, keepApostrophe: true)
        )
        return bareMarkers.contains(cleaned)
    }

    static func folding(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.decomposedStringWithCanonicalMapping.unicodeScalars {
            if !isMark(scalar) {
                result.append(scalar)
            }
        }
        return String(result)
    }

    private static func stripMatcherPrefixes(_ text: String, lang: Lang) -> String {
        var result = text
        if lang == .en {
            if result == "to" {
                return ""
            }
            if result.hasPrefix("to ") {
                result.removeFirst(3)
            }
        }
        result = stripLeadingArticle(result, lang: lang, articles: matcherArticles[lang, default: []])
        if lang == .fr {
            result = stripFrenchReflexive(result)
        }
        return result
    }

    private static func stripLeadingArticle(_ text: String, lang: Lang, articles: [String]) -> String {
        if lang == .fr, text.hasPrefix("l'") {
            return String(text.dropFirst(2).drop(while: { $0 == " " }))
        }
        for article in articles {
            if text == article {
                return ""
            }
            if text.hasPrefix(article + " ") {
                return String(text.dropFirst(article.count + 1))
            }
        }
        return text
    }

    private static func stripFrenchReflexive(_ text: String) -> String {
        if text == "se" {
            return ""
        }
        if text.hasPrefix("se ") {
            return String(text.dropFirst(3))
        }
        if text.hasPrefix("s'") {
            return String(text.dropFirst(2).drop(while: { $0 == " " }))
        }
        return text
    }

    private static func cleanUnicode(_ text: String, stripMarks: Bool, keepApostrophe: Bool) -> String {
        let lowered = text.lowercased().replacingOccurrences(of: "’", with: "'")
        let source = stripMarks ? lowered.decomposedStringWithCanonicalMapping : lowered
        var scalars = String.UnicodeScalarView()
        for scalar in source.unicodeScalars {
            if keepApostrophe && scalar == "'" {
                scalars.append(scalar)
            } else if stripMarks && isMark(scalar) {
                continue
            } else if isPunctuation(scalar) {
                continue
            } else {
                scalars.append(scalar)
            }
        }
        return collapseWhitespace(String(scalars))
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func trimLeadingSpaceAndApostrophe(_ text: String) -> String {
        String(text.drop(while: { $0 == " " || $0 == "'" }))
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark:
            true
        default:
            false
        }
    }

    private static func isPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation,
             .closePunctuation, .initialPunctuation, .finalPunctuation,
             .otherPunctuation:
            true
        default:
            false
        }
    }

    static func removingParentheticals(_ text: String) -> String {
        var depth = 0
        var result = ""
        for character in text {
            switch character {
            case "(":
                if depth == 0 { result.append(" ") }
                depth += 1
            case ")" where depth > 0:
                depth -= 1
            case _ where depth == 0:
                result.append(character)
            default:
                break
            }
        }
        return result
    }
}
