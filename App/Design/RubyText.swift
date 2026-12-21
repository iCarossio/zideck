import HanziKit
import SwiftUI

struct RubyText: View {
    enum Size {
        case hero, title, word, body, row

        var hanzi: Font {
            switch self {
            case .hero: Theme.hanziHero
            case .title: Theme.hanziTitle
            case .word: Theme.hanziWord
            case .body: Theme.hanziBody
            case .row: Theme.hanziRow
            }
        }

        var pinyin: Font {
            switch self {
            case .hero, .title: Theme.pinyinTitle
            case .word: Theme.pinyinWord
            case .body: Theme.pinyin
            case .row: Theme.pinyinRow
            }
        }

        var spacing: CGFloat {
            self == .word ? Theme.Space.sm + Theme.Space.ruby : Theme.Space.xs
        }
    }

    /// A word or punctuation mark: a run of `units` laid out and wrapped together.
    private struct Token {
        let units: Range<Int>
        var isPunctuation = false
        var opensPhrase = false
        /// What its details popover shows, when the token is a word or character of the deck.
        var details: WordDetailsSubject?
    }

    private let units: [(hanzi: String, pinyin: String?)]
    private let size: Size
    private let toneColoursOverride: Bool?
    private var tokens: [Token]
    private var isSentence = false
    private var highlight: Range<Int>?
    private var toneHighlights: Set<Int> = []
    private var hidesPinyin = false

    @Environment(\.rubyPreferences) private var preferences
    @Environment(\.showsWordDetails) private var showsWordDetails
    /// The first unit of the token whose details are open, unless the caller holds it in `detailsOpen`.
    @State private var ownOpenToken: Int?
    private var detailsOpen: Binding<Bool>?

    /// `toneColours` overrides the shared ruby preferences; leave it nil to follow Settings. `details` is
    /// what tapping the text opens where word details are shown. `detailsOpen` lets the caller open them
    /// too, for example from the rest of a row; they stay anchored to the text.
    init(
        units: [(hanzi: String, pinyin: String?)], size: Size = .body, toneColours: Bool? = nil,
        details: WordDetailsSubject? = nil, detailsOpen: Binding<Bool>? = nil
    ) {
        self.units = units.map { hanzi, pinyin in
            let reading = pinyin?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasReading = hanzi.contains { !$0.isPunctuation && !$0.isWhitespace }
            return (hanzi, hasReading && reading?.isEmpty == false ? reading : nil)
        }
        self.size = size
        toneColoursOverride = toneColours
        tokens = [Token(units: 0..<units.count, details: details)]
        self.detailsOpen = detailsOpen
    }

    init(
        item: Item, pronunciation: Pronunciation? = nil, size: Size? = nil,
        toneColours: Bool? = nil, toneMismatchSyllables: [Int] = [], hidesPinyin: Bool = false
    ) {
        let reading = pronunciation ?? item.standardPronunciations.first
        let marks = reading?.pinyinMarks.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let units = Self.units(
            for: item.text,
            pinyinMarks: marks.isEmpty ? Pinyin.marks(reading?.pinyin ?? "") : marks,
            joinsErhuaSuffix: reading?.variety == .erhua
        )
        // An explicit reading, such as a tone correction to yāo, opens with the syllables it shows.
        let shown = units.compactMap(\.pinyin)
        self.init(
            units: units,
            size: size ?? (item.id.kind == .character ? .title : .word),
            toneColours: toneColours,
            details: .card(item.id, syllables: pronunciation == nil || shown.isEmpty ? nil : shown)
        )
        self.hidesPinyin = hidesPinyin
        let syllables = self.units.indices.filter { self.units[$0].pinyin != nil && self.units[$0].pinyin != "r" }
        toneHighlights = Set(toneMismatchSyllables.compactMap { syllables.indices.contains($0) ? syllables[$0] : nil })
    }

    /// `highlighting` marks the first token whose text is exactly the target, so a card word is never
    /// highlighted inside a longer word.
    init(sentence: Sentence, size: Size = .body, toneColours: Bool? = nil, highlighting target: String? = nil) {
        self.init(
            units: Self.units(for: sentence.hanzi, pinyinMarks: sentence.pinyinMarks),
            size: size, toneColours: toneColours
        )
        isSentence = true
        // Map each unit to its Unicode scalar offset, the coordinates of the sentence tokens.
        var offsets: [Int] = []
        var offset = 0
        for character in sentence.hanzi {
            if !character.isWhitespace { offsets.append(offset) }
            offset += character.unicodeScalars.count
        }
        let spans = sentence.tokens.map { token -> (SentenceToken, Range<Int>) in
            let end = token.start + token.text.unicodeScalars.count
            let lower = offsets.firstIndex { $0 >= token.start } ?? offsets.count
            let upper = offsets.firstIndex { $0 >= end } ?? offsets.count
            return (token, lower..<upper)
        }
        // Use the tokens only when they cover every unit in order; otherwise keep one run.
        let covered = spans.map(\.1).reduce(0) { next, span in next == span.lowerBound ? span.upperBound : -1 }
        guard !spans.isEmpty, covered == units.count, spans.allSatisfy({ !$0.1.isEmpty }) else { return }
        tokens = spans.map { token, span in
            let scalar = token.text.unicodeScalars.first
            let category = scalar?.properties.generalCategory
            // The token's own reading, so 谁 in a sentence read shuí opens as shuí.
            let syllables = span.compactMap { units[$0].pinyin }
            return Token(
                units: span,
                isPunctuation: token.text.allSatisfy(\.isPunctuation),
                opensPhrase: category == .openPunctuation || category == .initialPunctuation,
                details: token.itemID.map { .card($0, syllables: syllables.isEmpty ? nil : syllables) }
            )
        }
        if let target, !target.isEmpty, let match = spans.first(where: { $0.0.text == target }) {
            highlight = match.1
        }
    }

    private var toneColours: Bool { toneColoursOverride ?? preferences.toneColours }

    private var openToken: Int? {
        get {
            guard let detailsOpen else { return ownOpenToken }
            return detailsOpen.wrappedValue ? tokens.first?.units.lowerBound : nil
        }
        nonmutating set {
            if let detailsOpen { detailsOpen.wrappedValue = newValue != nil } else { ownOpenToken = newValue }
        }
    }

    var body: some View {
        let showsPinyin = preferences.showPinyin
        // Group words: tight characters inside a word and a wider gap between words. Otherwise every
        // character of a sentence sits at the same pitch, wide enough for each word's touch target.
        let grouped = !isSentence || preferences.groupWords
        let wordGap = grouped && isSentence ? size.spacing * 3 : size.spacing
        let target = Theme.Size.touchTarget
        let tappable = !hidesPinyin && showsWordDetails && tokens.contains { $0.details != nil && !$0.isPunctuation }
        RubyFlow(items: tokens.indices.map { index in
            let token = tokens[index]
            let previous = index > 0 ? tokens[index - 1] : nil
            // Punctuation stays on the line of the word it closes, and an opening mark on the line of
            // the word it opens.
            let glued = token.isPunctuation && !token.opensPhrase || previous?.opensPhrase == true
            return RubyFlow.Item(
                gap: glued ? size.spacing : wordGap, breaksBefore: !glued, cells: token.units.count
            )
        }, spacing: size.spacing, evenPitch: !grouped) {
            ForEach(tokens.indices, id: \.self) { index in
                let token = tokens[index]
                let isButton = tappable && token.details != nil && !token.isPunctuation
                let flow = RubyFlow(
                    items: token.units.map { _ in RubyFlow.Item(gap: size.spacing) },
                    spacing: size.spacing, evenPitch: !grouped, fillsProposal: true
                ) {
                    ForEach(token.units, id: \.self) { unitIndex in
                        column(unitIndex, showsPinyin: showsPinyin)
                    }
                }
                // Size touch targets before wrapping or anchoring a popover.
                .frame(
                    minWidth: isButton || hidesPinyin || (isSentence && !token.isPunctuation) ? target : nil,
                    minHeight: isButton || hidesPinyin || isSentence ? target : nil
                )
                if isButton, let details = token.details {
                    detailsButton(flow, token: token, details: details)
                        .transition(.identity)
                } else {
                    flow.accessibilityHidden(tappable)
                        .transition(.identity)
                }
            }
        }
        // With tappable words, each word is its own button inside the text, which keeps its label and value.
        .accessibilityElement(children: tappable ? .contain : .ignore)
        .accessibilityLabel(Text(units.map(\.hanzi).joined()))
        .accessibilityValue(Text(showsPinyin && !hidesPinyin ? units.compactMap(\.pinyin).joined(separator: " ") : ""))
        .accessibilityHint(toneHighlights.isEmpty || !showsPinyin || hidesPinyin ? "" : "Correct tones: \(correctedTones)")
        .accessibilityAddTraits(hidesPinyin ? .isStaticText : [])
        .preference(key: RubyDetailsPresentedKey.self, value: openToken != nil)
    }

    /// The word's button: it opens the details anchored to the word and highlights it while they are open.
    /// Tokens are keyed by their first unit, so a word that appears twice opens at each occurrence.
    private func detailsButton(
        _ label: some View, token: Token, details: WordDetailsSubject
    ) -> some View {
        let key = token.units.lowerBound
        let text = token.units.map { units[$0].hanzi }.joined()
        let isOpen = openToken == key
        return Button { openToken = key } label: {
            label
                .background(isOpen ? Theme.accentTint : .clear, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(text), show details")
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .wordDetails(item: details, isPresented: Binding(
            get: { openToken == key },
            set: { if !$0, openToken == key { openToken = nil } }
        ))
    }

    private func column(_ index: Int, showsPinyin: Bool) -> some View {
        let unit = units[index]
        let toneMismatch = toneHighlights.contains(index)
        return VStack(spacing: Theme.Space.ruby) {
            if showsPinyin {
                Text(unit.pinyin ?? "ǚ")
                    .font(toneMismatch ? size.pinyin.bold() : size.pinyin)
                    .foregroundStyle(toneMismatch ? Theme.error : pinyinColour(unit.pinyin))
                    .underline(toneMismatch)
                    .fixedSize()
                    // Conceal the reading without changing the column width or the glyph's baseline.
                    .opacity(unit.pinyin == nil || hidesPinyin ? 0 : 1)
                    .accessibilityHidden(hidesPinyin || unit.pinyin == nil)
            }
            Text(unit.hanzi)
                .font(size.hanzi)
                .foregroundStyle(highlight?.contains(index) == true ? Theme.accent : Theme.primaryText)
                .fixedSize()
        }
    }

    private var correctedTones: String {
        toneHighlights.sorted().compactMap { units[$0].pinyin }.joined(separator: ", ")
    }

    private func pinyinColour(_ syllable: String?) -> Color {
        guard toneColours, let syllable else { return Theme.secondaryText }
        let tones = Pinyin.normalize(syllable).tones
        return Theme.tone(tones.first.flatMap { $0 } ?? 5)
    }

    static func units(
        for text: String, pinyinMarks: String, joinsErhuaSuffix: Bool = false
    ) -> [(hanzi: String, pinyin: String?)] {
        var syllables = pinyinMarks.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
        if joinsErhuaSuffix {
            // These readings add an r sound to the preceding character's syllable.
            for index in syllables.indices.dropFirst().reversed() where syllables[index] == "r" {
                let suffix = syllables.remove(at: index)
                syllables[index - 1] += suffix
            }
        }
        var readings = syllables.makeIterator()
        return text.filter { !$0.isWhitespace }.map { character in
            (String(character), character.isPunctuation ? nil : readings.next())
        }
    }
}

/// The ruby display preferences from Settings. Every `RubyText` and the Characters grid read them, so
/// a change in Settings applies everywhere at once.
struct RubyPreferences: Equatable {
    var showPinyin: Bool
    var groupWords: Bool
    var toneColours: Bool

    init(_ settings: UserSettings = UserSettings()) {
        showPinyin = settings.showPinyin
        groupWords = settings.groupWords
        toneColours = settings.toneColours
    }
}

extension EnvironmentValues {
    @Entry var rubyPreferences = RubyPreferences()
    /// Whether words with details open them when tapped: on where the answer is already shown, so never
    /// on a card front.
    @Entry var showsWordDetails = false
}

extension View {
    /// Sets the ruby preferences from the saved settings, or the defaults before they load.
    /// Sheets and full-screen covers call it again so their content follows the saved settings.
    func rubyPreferences(from settings: UserSettings?) -> some View {
        environment(\.rubyPreferences, RubyPreferences(settings ?? UserSettings()))
    }
}

struct RubyDetailsPresentedKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// The pinyin tone colour key shown under examples while tone colours are on.
struct ToneColourKey: View {
    var body: some View {
        let samples = ["1", "2", "3", "4", "neutral"]
        samples.enumerated().reduce(Text("Pinyin colours = tones:")) { key, sample in
            key + Text(verbatim: "  ") + Text(verbatim: sample.element).fontWeight(.semibold)
                .foregroundStyle(Theme.tone(sample.offset + 1))
        }
        .font(Theme.smallCaption)
        .foregroundStyle(Theme.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("tone-colour-key")
    }
}

/// Lays out its subviews in lines. Each subview keeps its own `Item` spacing; a line break only falls
/// before an item that allows it, unless the run of items that cannot be separated is wider than the
/// line. A subview wider than the line gets the line width and wraps inside, on lines of its own.
private struct RubyFlow: Layout {
    struct Item {
        var gap: CGFloat
        var breaksBefore = true
        /// The character cells the item spans, for `evenPitch`.
        var cells = 1
    }

    let items: [Item]
    let spacing: CGFloat
    /// Every cell takes the width of the widest one, so the cells of all items sit at the same pitch
    /// (cells inside an item are `spacing` apart).
    var evenPitch = false
    /// With `evenPitch`, a proposal wider than the cells widens them evenly to fill it.
    var fillsProposal = false

    private struct Arrangement {
        let frames: [CGRect]
        let size: CGSize
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, maxWidth: proposal.width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(subviews, maxWidth: bounds.width)
        for (index, frame) in layout.frames.enumerated() {
            // A cell wider than its content centres it.
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.midX, y: bounds.minY + frame.minY),
                anchor: .top, proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func item(_ index: Int) -> Item {
        items.indices.contains(index) ? items[index] : Item(gap: spacing)
    }

    /// The size of each subview, at an even pitch when asked.
    private func sizes(_ subviews: Subviews, maxWidth: CGFloat?) -> [CGSize] {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        guard evenPitch, !ideal.isEmpty else { return ideal }
        let cells = ideal.indices.map { CGFloat(max(1, item($0).cells)) }
        var pitch = ideal.indices.map { (ideal[$0].width - (cells[$0] - 1) * spacing) / cells[$0] }.max() ?? 0
        if fillsProposal, let maxWidth, maxWidth.isFinite {
            let gaps = ideal.indices.reduce(0) { total, index in
                total + (cells[index] - 1) * spacing + (index > 0 ? item(index).gap : 0)
            }
            let count = cells.reduce(0, +)
            if maxWidth >= count * pitch + gaps { pitch = (maxWidth - gaps) / count }
        }
        return ideal.indices.map { index in
            let width = cells[index] * pitch + (cells[index] - 1) * spacing
            let fitted = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            return CGSize(width: max(width, fitted.width), height: fitted.height)
        }
    }

    private func arrange(_ subviews: Subviews, maxWidth: CGFloat?) -> Arrangement {
        let ideal = sizes(subviews, maxWidth: maxWidth)
        let widest = ideal.map(\.width).max() ?? 0
        // A little tolerance keeps a proposal of exactly the ideal width on one line.
        let limit = (maxWidth.map { $0 > 0 ? $0 : widest } ?? .infinity) + 0.5
        // The width of the item and the items that must stay on its line.
        func runWidth(from index: Int) -> CGFloat {
            var width = ideal[index].width
            var next = index + 1
            while next < ideal.count, !item(next).breaksBefore {
                width += item(next).gap + ideal[next].width
                next += 1
            }
            return width
        }

        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var width: CGFloat = 0
        var forceBreak = false
        func newLine() {
            y += lineHeight + Theme.Space.sm
            x = 0
            lineHeight = 0
        }

        for index in ideal.indices {
            var size = ideal[index]
            let oversized = size.width > limit
            if oversized {
                size = subviews[index].sizeThatFits(ProposedViewSize(width: limit - 0.5, height: nil))
            }
            if index > 0 {
                let separation = item(index).gap
                let canBreak = item(index).breaksBefore || x + separation + size.width > limit
                if forceBreak || oversized || canBreak && x + separation + runWidth(from: index) > limit {
                    newLine()
                } else {
                    x += separation
                }
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width
            lineHeight = max(lineHeight, size.height)
            width = max(width, x)
            forceBreak = oversized
        }

        return Arrangement(
            frames: frames,
            size: CGSize(width: width, height: frames.isEmpty ? 0 : y + lineHeight)
        )
    }
}
