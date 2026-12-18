import HanziKit
import SwiftUI

struct CardBackView: View {
    struct Review {
        /// The stored status before this answer is graded.
        let status: StatusKind
        let pinyin: String
        let meaning: String
        let verdict: AnswerVerdict
        let intervals: [Rating: String]
        @Binding var rating: Rating
        let flagged: Bool
        let overrideMeaning: () -> Void
        let flag: () -> Void
        let commit: () -> Void
    }

    let item: Item
    var settings: UserSettings? = nil
    var review: Review? = nil
    /// The detail pages show the character parts tree under the meaning.
    var showsParts = false

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsRubyDetails = false

    private var compactWordBack: Bool {
        item.id.kind == .word && item.hasTranslations && item.sentence != nil && typeSize <= .large
    }

    var body: some View {
        let preferences = settings ?? environment.settings ?? UserSettings()
        let keepsWholeRows = item.id.kind == .word && review != nil
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: compactWordBack ? Theme.Space.sm : Theme.Space.lg) {
                    if let review {
                        StatusChip(kind: review.status, itemKind: item.id.kind)
                            .wholeCardRow()
                    }
                    SessionPronunciation(item: item, verdict: review?.verdict)
                        .wholeCardRow()
                    VariantButtons(item: item, enabledVarieties: preferences.enabledVarieties)
                        .wholeCardRow()
                    SessionGlosses(item: item, displayLangs: preferences.displayLangs)
                    if showsParts {
                        WordPartsSection(item: item)
                    }
                    if let review {
                        verdicts(review)
                    }
                    SessionExamples(item: item, settings: preferences)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.xl)
                .padding(.vertical, compactWordBack ? Theme.Space.sm : Theme.Space.lg)
                // The answer is shown, so every word and character opens its details.
                .environment(\.showsWordDetails, true)
                .environment(\.keepsWholeCardRows, keepsWholeRows)
            }
            .defaultScrollAnchor(.top)
            if let review {
                grading(review)
            }
        }
        .background(Theme.background)
        .overlay {
            if showsRubyDetails && typeSize < .xxLarge {
                Theme.background
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onPreferenceChange(RubyDetailsPresentedKey.self) { showsRubyDetails = $0 }
        .task {
            if settings == nil {
                try? await environment.loadSettings()
            }
        }
    }

    private func verdicts(_ review: Review) -> some View {
        VStack(spacing: Theme.Space.sm) {
            VerdictBadge(
                review.verdict.pinyin, title: "Your pinyin",
                answer: review.pinyin.isEmpty ? "—" : review.pinyin, note: review.verdict.note
            )
            .accessibilityIdentifier("session-pinyin-verdict")
            .wholeCardRow()
            VerdictBadge(
                review.verdict.meaning, title: "Your meaning",
                answer: review.meaning.isEmpty ? "—" : review.meaning
            )
            .accessibilityIdentifier("session-meaning-verdict")
            .wholeCardRow()
        }
    }

    private func grading(_ review: Review) -> some View {
        let actions = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: Theme.Space.xs))
            : AnyLayout(HStackLayout(spacing: Theme.Space.md))
        return VStack(spacing: Theme.Space.sm) {
            Divider()
            HStack(spacing: Theme.Space.sm) {
                ForEach(Rating.allCases, id: \.self) { rating in
                    GradeButton(rating: rating, interval: review.intervals[rating], isSelected: review.rating == rating) {
                        review.rating = rating
                    }
                    .keyboardShortcut(KeyEquivalent(Character(String(rating.rawValue))), modifiers: [])
                }
            }
            actions {
                HStack(spacing: Theme.Space.md) {
                    if review.verdict.meaning != .correct {
                        actionLink("I was right", tint: Theme.accent, action: review.overrideMeaning)
                    }
                    Spacer(minLength: 0)
                    actionLink(review.flagged ? "Flagged" : "Flag this card", tint: Theme.secondaryText, action: review.flag)
                        .disabled(review.flagged)
                }
                .layoutPriority(1)
                PrimaryButton("Continue", action: review.commit)
                    .keyboardShortcut(.defaultAction)
                    .fixedSize(horizontal: typeSize < .xxLarge, vertical: false)
            }
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.bottom, Theme.Space.sm)
        .background(Theme.background)
    }

    private func actionLink(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.detail.weight(.medium))
                .foregroundStyle(tint)
                .frame(minHeight: Theme.Size.touchTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

extension EnvironmentValues {
    @Entry var autoplaysSessionPronunciation = true
    @Entry var keepsWholeCardRows = false
}

extension View {
    func wholeCardRow() -> some View {
        modifier(WholeCardRow())
    }
}

private struct WholeCardRow: ViewModifier {
    @Environment(\.keepsWholeCardRows) private var keepsWholeRows

    func body(content: Content) -> some View {
        content.visualEffect { effect, geometry in
            let row = geometry.frame(in: .scrollView(axis: .vertical))
            let height = geometry.bounds(of: .scrollView(axis: .vertical))?.height ?? .infinity
            // A row that is taller than the viewport must remain readable as it scrolls past.
            let crossesBottom = row.height <= height && row.minY < height && row.maxY > height
            return effect.opacity(keepsWholeRows && crossesBottom ? 0 : 1)
        }
    }
}

struct SessionPronunciation: View {
    let item: Item
    var verdict: AnswerVerdict? = nil
    var flipLayout = false

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.autoplaysSessionPronunciation) private var autoplays
    @Environment(\.rubyPreferences) private var preferences
    @State private var showsDetails = false

    var body: some View {
        let standard = item.standardPronunciations
        let mainReading = standard.first
        let mismatches = verdict?.toneMismatchSyllables ?? []
        let correctedReading = mismatches.isEmpty ? nil : verdict?.matchedPronunciation
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(alignment: .center, spacing: Theme.Space.lg) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    let others = standard.dropFirst().filter { $0 != correctedReading }
                    if flipLayout, item.id.kind == .character, let mainReading {
                        flipCharacter(mainReading, others: others)
                    } else {
                        RubyText(
                            item: item,
                            toneMismatchSyllables: correctedReading == mainReading ? mismatches : []
                        )
                        .accessibilityIdentifier("session-ruby")
                        if flipLayout, !preferences.showPinyin, let mainReading {
                            Text(marks(mainReading))
                                .font(Theme.pinyinWord)
                                .foregroundStyle(Theme.secondaryText)
                                .accessibilityIdentifier("session-reading")
                        }
                        if !others.isEmpty {
                            Text("Also \(others.map(\.pinyinMarks).joined(separator: " · "))")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !standard.isEmpty {
                    AudioButton {
                        Task { await environment.audio.play(item) }
                    }
                }
            }
            if let reading = standard.first, let playback = environment.audio.lastPlayback,
               playback.key == (reading.audioKey ?? "") {
                PlaybackMark(source: playback.source)
            }
            if let correctedReading, correctedReading != mainReading {
                Text("Tone correction")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondaryText)
                RubyText(
                    item: item, pronunciation: correctedReading, size: .row,
                    toneMismatchSyllables: mismatches
                )
                .accessibilityIdentifier("session-corrected-ruby")
            }
        }
        .task(id: item.id) {
            if autoplays { await environment.audio.play(item) }
        }
    }

    private func marks(_ reading: Pronunciation) -> String {
        reading.pinyinMarks.isEmpty ? Pinyin.marks(reading.pinyin) : reading.pinyinMarks
    }

    private func flipCharacter(_ reading: Pronunciation, others: [Pronunciation]) -> some View {
        let pinyin = marks(reading)
        let tone = Pinyin.normalize(reading.pinyin).tones.first.flatMap { $0 } ?? 5
        let ordinal = NumberFormatter.localizedString(from: NSNumber(value: tone), number: .ordinal)
        let toneLabel = tone == 5 ? "Neutral tone" : "\(ordinal) tone"
        let alternatives = others.map(\.pinyinMarks).joined(separator: " · ")
        return Button { showsDetails = true } label: {
            let glyph = Text(item.text).font(Theme.hanziTitle).fixedSize()
            let reading = VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(pinyin)
                    .font(Theme.pinyinTitle.weight(.semibold))
                    .foregroundStyle(preferences.toneColours ? Theme.tone(tone) : Theme.secondaryText)
                Text(alternatives.isEmpty ? toneLabel : "\(toneLabel) · also \(alternatives)")
                    .font(Theme.smallCaption)
                    .foregroundStyle(Theme.secondaryText)
                    // No ideal width: this line wraps, so only the glyph and the reading decide the layout.
                    .frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .multilineTextAlignment(.leading)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .lastTextBaseline, spacing: Theme.Space.lg) {
                    glyph
                    reading
                }
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    glyph
                    reading
                }
            }
            .frame(minHeight: Theme.Size.touchTarget)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.text), show details")
        .accessibilityValue(pinyin)
        .accessibilityIdentifier("session-ruby")
        .wordDetails(item: .card(item.id), isPresented: $showsDetails)
    }
}

struct PlaybackMark: View {
    let source: PlaybackSource

    var body: some View {
        switch source {
        case .synthesis:
            Label("Synthetic voice", systemImage: "waveform")
                .font(Theme.caption)
                .foregroundStyle(Theme.secondaryText)
        case .missing:
            Label("Audio unavailable", systemImage: "speaker.slash")
                .font(Theme.caption)
                .foregroundStyle(Theme.error)
        case .file:
            EmptyView()
        }
    }
}

struct SessionGlosses: View {
    let item: Item
    let displayLangs: [Lang]
    var flipLayout = false

    var body: some View {
        let languages = orderedLanguages(displayLangs, available: Set(item.glosses.filter(\.isPrimary).map(\.lang)))
        let glosses = languages.compactMap { language in
            let values = item.glosses.filter { $0.lang == language && $0.isPrimary }.map(\.text)
            return values.isEmpty ? nil : values.joined(separator: ", ")
        }
        let synonyms = languages.map { language in
            item.glosses.filter { $0.lang == language && !$0.isPrimary }.map(\.text)
        }.filter { !$0.isEmpty }
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if let primary = glosses.first {
                Text(primary)
                    .font(Theme.gloss)
                    .foregroundStyle(Theme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .wholeCardRow()
            }
            if flipLayout {
                if glosses.count > 1 {
                    Text(glosses.dropFirst().joined(separator: " · "))
                        .font(Theme.detail)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .wholeCardRow()
                }
            } else {
                ForEach(glosses.indices.dropFirst(), id: \.self) { index in
                    Text(glosses[index])
                        .font(index == 1 ? Theme.detail : Theme.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .wholeCardRow()
                }
            }
            if item.id.kind == .word && !item.hasTranslations {
                Text("English only")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .wholeCardRow()
            }
            if !flipLayout, !synonyms.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        ForEach(synonyms.indices, id: \.self) { index in
                            Text(synonyms[index].joined(separator: ", "))
                                .font(Theme.caption)
                                .foregroundStyle(Theme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                                .wholeCardRow()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("Accepted synonyms")
                        .font(Theme.caption.weight(.medium))
                        .frame(minHeight: Theme.Size.touchTarget)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                        .wholeCardRow()
                }
                .tint(Theme.accent)
            }
        }
    }
}

struct SessionExamples: View {
    let item: Item
    let settings: UserSettings
    var flipLayout = false

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.rubyPreferences) private var preferences
    @State private var statuses: [String: StatusKind] = [:]
    @Environment(\.showsWordDetails) private var showsWordDetails
    /// The common word whose details are open.
    @State private var openExample: String?

    var body: some View {
        let sentence = item.id.kind == .word && item.hasTranslations ? item.sentence : nil
        let examples = item.id.kind == .word ? [] : item.examples
        if sentence != nil || !examples.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                if let sentence {
                    SentenceSection(word: item.id, sentence: sentence, settings: settings)
                } else {
                    VStack(alignment: .leading, spacing: Theme.Space.ruby) {
                        heading("Common words")
                        ForEach(examples, id: \.word) { example in
                            exampleRow(example)
                            Divider()
                        }
                    }
                }
                if !flipLayout && preferences.showPinyin && preferences.toneColours {
                    ToneColourKey()
                        .wholeCardRow()
                }
            }
            .task(id: item.id) { await loadStatuses(examples) }
        }
    }

    /// The status of each common word that is a card of the deck.
    private func loadStatuses(_ examples: [ExampleWord]) async {
        var loaded: [String: StatusKind] = [:]
        for example in examples {
            let id = ItemID(kind: .word, key: example.word)
            guard environment.content.item(id) != nil else { continue }
            do {
                loaded[example.word] = try await StatusKind(environment.progress.state(for: id)?.status)
            } catch {
                continue
            }
        }
        statuses = loaded
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(Theme.caption.weight(.semibold))
            .textCase(.uppercase)
            .tracking(0.6)
            .foregroundStyle(Theme.secondaryText)
            .accessibilityAddTraits(.isHeader)
    }

    private func exampleRow(_ example: ExampleWord) -> some View {
        let units = RubyText.units(for: example.word, pinyinMarks: example.pinyinMarks)
        let isOpen = Binding(
            get: { openExample == example.word },
            set: { open in
                if open { openExample = example.word } else if openExample == example.word { openExample = nil }
            }
        )
        return HStack(spacing: Theme.Space.md) {
            // The whole row outside the audio control opens the word's details, anchored to its ruby.
            HStack(spacing: Theme.Space.md) {
                ExampleRowLayout(spacing: Theme.Space.lg, stackedSpacing: Theme.Space.xs) {
                    RubyText(units: units, size: .row, details: .example(example), detailsOpen: isOpen)
                        .accessibilityIdentifier("session-example-word")
                    SessionExampleTranslations(values: example.gloss, displayLangs: settings.displayLangs)
                }
                Spacer(minLength: 0)
                if let status = statuses[example.word] {
                    StatusMark(kind: status)
                        .accessibilityIdentifier("session-example-status-\(example.word)")
                }
            }
            .frame(minHeight: Theme.Size.touchTarget)
            .contentShape(.rect)
            .onTapGesture { if showsWordDetails { openExample = example.word } }
            if !flipLayout {
                AudioButton(style: .inline, accessibilityTitle: "Play \(example.word)") {
                    Task {
                        let word = environment.content.item(ItemID(kind: .word, key: example.word))
                        if let word {
                            await environment.audio.play(word)
                        } else {
                            let reading = Pronunciation(
                                variety: .standard, position: 0, pinyin: example.pinyinMarks,
                                pinyinMarks: example.pinyinMarks
                            )
                            await environment.audio.play(reading, text: example.word)
                        }
                    }
                }
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

/// A common word beside its meanings when both fit on one line at their ideal widths, otherwise the
/// meanings under the word. The word is one view in both arrangements, so its details stay anchored to it.
private struct ExampleRowLayout: Layout {
    let spacing: CGFloat
    let stackedSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(proposal.width, subviews).reduce(CGRect.null) { $0.union($1) }.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(bounds.width, subviews)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(_ width: CGFloat?, _ subviews: Subviews) -> [CGRect] {
        guard subviews.count == 2 else {
            return subviews.map { CGRect(origin: .zero, size: $0.sizeThatFits(.unspecified)) }
        }
        let word = subviews[0].sizeThatFits(.unspecified)
        let meaning = subviews[1].sizeThatFits(.unspecified)
        if word.width + spacing + meaning.width <= (width ?? .infinity) + 0.5 {
            let height = max(word.height, meaning.height)
            return [
                CGRect(x: 0, y: (height - word.height) / 2, width: word.width, height: word.height),
                CGRect(x: word.width + spacing, y: (height - meaning.height) / 2,
                       width: meaning.width, height: meaning.height),
            ]
        }
        let available = width ?? word.width
        let fittedWord = subviews[0].sizeThatFits(ProposedViewSize(width: available, height: nil))
        let fittedMeaning = subviews[1].sizeThatFits(ProposedViewSize(width: available, height: nil))
        return [
            CGRect(origin: .zero, size: fittedWord),
            CGRect(x: 0, y: fittedWord.height + stackedSpacing,
                   width: min(fittedMeaning.width, available), height: fittedMeaning.height),
        ]
    }
}

func orderedLanguages(_ preferred: [Lang], available: Set<Lang>) -> [Lang] {
    var seen: Set<Lang> = []
    let selected = preferred.filter { available.contains($0) && seen.insert($0).inserted }
    if !selected.isEmpty { return selected }
    // Keep an item readable when none of its translations are in the selected languages.
    return Lang.allCases.first(where: { available.contains($0) }).map { [$0] } ?? []
}
