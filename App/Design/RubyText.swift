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

    private let units: [(hanzi: String, pinyin: String?)]
    private let size: Size
    private let toneColours: Bool
    private var highlight: Range<Int>?
    private var toneHighlights: Set<Int> = []

    init(units: [(hanzi: String, pinyin: String?)], size: Size = .body, toneColours: Bool = false) {
        self.units = units.map { hanzi, pinyin in
            let reading = pinyin?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasReading = hanzi.contains { !$0.isPunctuation && !$0.isWhitespace }
            return (hanzi, hasReading && reading?.isEmpty == false ? reading : nil)
        }
        self.size = size
        self.toneColours = toneColours
    }

    init(
        item: Item, pronunciation: Pronunciation? = nil, size: Size? = nil,
        toneColours: Bool = false, toneMismatchSyllables: [Int] = []
    ) {
        let reading = pronunciation ?? item.standardPronunciations.first
        let marks = reading?.pinyinMarks.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.init(
            units: Self.units(
                for: item.text,
                pinyinMarks: marks.isEmpty ? Pinyin.marks(reading?.pinyin ?? "") : marks,
                joinsErhuaSuffix: reading?.variety == .erhua
            ),
            size: size ?? (item.id.kind == .character ? .title : .word),
            toneColours: toneColours
        )
        let syllables = units.indices.filter { units[$0].pinyin != nil && units[$0].pinyin != "r" }
        toneHighlights = Set(toneMismatchSyllables.compactMap { syllables.indices.contains($0) ? syllables[$0] : nil })
    }

    init(sentence: Sentence, size: Size = .body, toneColours: Bool = false, highlighting target: String? = nil) {
        self.init(
            units: Self.units(for: sentence.hanzi, pinyinMarks: sentence.pinyinMarks),
            size: size, toneColours: toneColours
        )
        let text = units.map(\.hanzi).joined()
        if let target, !target.isEmpty, let range = text.range(of: target) {
            highlight = text.distance(from: text.startIndex, to: range.lowerBound)
                ..< text.distance(from: text.startIndex, to: range.upperBound)
        }
    }

    var body: some View {
        RubyFlow(spacing: size.spacing) {
            ForEach(units.indices, id: \.self) { index in
                let unit = units[index]
                let toneMismatch = toneHighlights.contains(index)
                Text(unit.pinyin ?? "ǚ")
                    .font(toneMismatch ? size.pinyin.bold() : size.pinyin)
                    .foregroundStyle(toneMismatch ? Theme.error : pinyinColour(unit.pinyin))
                    .underline(toneMismatch)
                    .fixedSize()
                    .opacity(unit.pinyin == nil ? 0 : 1)
                Text(unit.hanzi)
                    .font(size.hanzi)
                    .foregroundStyle(highlight?.contains(index) == true ? Theme.accent : Theme.primaryText)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(units.map(\.hanzi).joined()))
        .accessibilityValue(Text(units.compactMap(\.pinyin).joined(separator: " ")))
        .accessibilityHint(toneHighlights.isEmpty ? "" : "Correct tones: \(correctedTones)")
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

/// Each pair of subviews is a pinyin label and its Hanzi. The tallest label
/// and glyph establish the shared vertical metrics for all rows.
private struct RubyFlow: Layout {
    let spacing: CGFloat

    private struct Column {
        let pinyin: CGSize
        let hanzi: CGSize

        var width: CGFloat { max(pinyin.width, hanzi.width) }
    }

    private struct Arrangement {
        let columns: [Column]
        let origins: [CGPoint]
        let pinyinHeight: CGFloat
        let size: CGSize
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, maxWidth: proposal.width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(subviews, maxWidth: bounds.width)
        for (index, column) in layout.columns.enumerated() {
            let origin = layout.origins[index]
            let centerX = bounds.minX + origin.x + column.width / 2
            let pinyinBottom = bounds.minY + origin.y + layout.pinyinHeight
            subviews[index * 2].place(
                at: CGPoint(x: centerX, y: pinyinBottom), anchor: .bottom, proposal: .unspecified
            )
            subviews[index * 2 + 1].place(
                at: CGPoint(x: centerX, y: pinyinBottom + Theme.Space.ruby), anchor: .top, proposal: .unspecified
            )
        }
    }

    private func arrange(_ subviews: Subviews, maxWidth: CGFloat?) -> Arrangement {
        let columns = stride(from: 0, to: subviews.count, by: 2).map { index in
            Column(pinyin: subviews[index].sizeThatFits(.unspecified),
                   hanzi: subviews[index + 1].sizeThatFits(.unspecified))
        }
        let pinyinHeight = columns.map(\.pinyin.height).max() ?? 0
        let hanziHeight = columns.map(\.hanzi.height).max() ?? 0
        let rowHeight = pinyinHeight + Theme.Space.ruby + hanziHeight
        let limit = max(maxWidth ?? .infinity, columns.map(\.width).max() ?? 0)
        var origins: [CGPoint] = []
        var rowWidth: CGFloat = 0
        var width: CGFloat = 0
        var y: CGFloat = 0

        for column in columns {
            if rowWidth > 0, rowWidth + spacing + column.width > limit {
                rowWidth = 0
                y += rowHeight + Theme.Space.sm
            }
            let x = rowWidth > 0 ? rowWidth + spacing : 0
            origins.append(CGPoint(x: x, y: y))
            rowWidth = x + column.width
            width = max(width, rowWidth)
        }

        return Arrangement(
            columns: columns, origins: origins, pinyinHeight: pinyinHeight,
            size: CGSize(width: width, height: columns.isEmpty ? 0 : y + rowHeight)
        )
    }
}
